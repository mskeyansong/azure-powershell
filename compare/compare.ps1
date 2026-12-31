# Builds and runs Program.cs with each pair of versions, compares what they wrote with the first pair, and shows every difference.
# Fails if a run fails or finds nothing. Which differences are right is for a person to decide. With -Same, any difference fails.
# A version is Azure.Compute.Batch/Azure.Core.
param([string[]]$Versions = @('1.0.0/1.64.0', '1.0.0/1.65.1', '1.1.0/1.65.1', '1.1.1-alpha.20261231.1/1.65.1'), [switch]$Same)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Set-Location $PSScriptRoot
$results = (New-Item -ItemType Directory -Force ../results).FullName
# What customers would have today, the same SDK with the new Azure.Core, the SDK that the other chat's branch uses, and ours.
$pairs = @($Versions | ForEach-Object { , ($_ -split '/') })
Copy-Item Compare.xml Compare.csproj # It's called .xml in the branch, so that no editor restores it by itself.
$first = $true
foreach ($pair in $pairs) {
    $batch, $core = $pair
    $name = "$batch-core-$core"
    dotnet build Compare.csproj -c Release --nologo -p:Batch=$batch -p:Core=$core 2>&1 | Tee-Object "$results/build-$name.log" | Out-Host
    dotnet "bin/$batch-$core/Compare.dll" "$results/$name" "$results/shared" $(if ($first) { 'first' } else { 'next' }) 2>&1 | Tee-Object "$results/run-$name.log" | Out-Host
    $first = $false
}

# A block starts with "### ". The surface has one line for each member.
function Read-Blocks([string]$File) {
    $blocks = [ordered]@{}
    if (!(Test-Path $File)) { throw "No $File" }
    if ($File -like '*surface.txt') { foreach ($line in [IO.File]::ReadLines($File)) { $blocks["$line$(if ($blocks.Contains($line)) { " #$($blocks.Count)" })"] = '' }; return $blocks }
    $name = $null; $text = [Text.StringBuilder]::new()
    foreach ($line in [IO.File]::ReadLines($File)) {
        if ($line.StartsWith('### ')) { if ($name) { $blocks[$name] = $text.ToString() }; $name = $line.Substring(4); $null = $text.Clear() } else { $null = $text.AppendLine($line) }
    }
    if ($name) { $blocks[$name] = $text.ToString() }
    return $blocks
}
$base = "$($pairs[0][0])-core-$($pairs[0][1])"
$found = 0
$page = @("## Compared with $($pairs[0][0]) and Azure.Core $($pairs[0][1])", '', '| Version | File | Blocks | Same | Different | Missing | New |', '|---|---|---:|---:|---:|---:|---:|')
foreach ($pair in $pairs | Select-Object -Skip 1) {
    $name = "$($pair[0])-core-$($pair[1])"
    foreach ($file in 'surface.txt', 'write.txt', 'read.txt', 'calls.txt', 'lists.txt') {
        $old = Read-Blocks "$results/$base/$file"
        $now = Read-Blocks "$results/$name/$file"
        if (!$old.Count -or !$now.Count) { throw "Nothing in $file of $name" }
        $missing = @($old.Keys | Where-Object { !$now.Contains($_) })
        $added = @($now.Keys | Where-Object { !$old.Contains($_) })
        $different = @($old.Keys | Where-Object { $now.Contains($_) -and $now[$_] -cne $old[$_] })
        $found += $different.Count + $missing.Count + $added.Count
        $page += "| $name | $file | $($old.Count) | $($old.Count - $missing.Count - $different.Count) | $($different.Count) | $($missing.Count) | $($added.Count) |"
        $lines = @(foreach ($key in $missing) { "MISSING $key" }) + @(foreach ($key in $added) { "NEW $key" }) + @(foreach ($key in $different) {
            "DIFFERENT $key"
            Compare-Object ($old[$key] -split '\r?\n') ($now[$key] -split '\r?\n') -SyncWindow 8 | ForEach-Object { "    $(if ($_.SideIndicator -eq '<=') { '-' } else { '+' }) $($_.InputObject)" }
        })
        [IO.File]::WriteAllLines("$results/diff-$name-$file", [string[]]$lines)
        # The kinds of differences: blocks with the same changed lines, with one example each
        $blocks = [ordered]@{}
        $key = $null
        foreach ($line in $lines) {
            if ($line -like 'DIFFERENT *') { $key = $line; $blocks[$key] = [Collections.Generic.List[string]]::new() }
            elseif ($line -match '^    [-+] ') { $blocks[$key].Add(($line.Trim() -replace '\d{3,}', 'N')) }
        }
        $kinds = $blocks.GetEnumerator() | Group-Object { $_.Value -join "`n    " } | Sort-Object Count -Descending
        [IO.File]::WriteAllLines("$results/kinds-$name-$file", [string[]]@($kinds | ForEach-Object { "=== $($_.Count) times, for example $($_.Group[0].Key.Substring(10))"; "    $($_.Name)" }))
        $made = @([IO.File]::ReadLines("$results/$base/$file") -match '^ERROR NotSupportedException').Count
        if ($made) { throw "$made models of $base couldn't be made. See $file." }
    }
}
$page | Set-Content "$results/summary.md"
$page | Out-Host
if ($env:GITHUB_STEP_SUMMARY) { $page | Add-Content $env:GITHUB_STEP_SUMMARY }
if ($Same -and $found) { throw "$found differences. See the diff-* and kinds-* files." }
