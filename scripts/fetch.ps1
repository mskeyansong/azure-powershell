#Requires -Version 7.4
param([string]$To = "$PSScriptRoot\..\vm\day", [string]$Fork = 'mskeyansong/azure-powershell')
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'; $PSNativeCommandUseErrorActionPreference = $true
$To = [IO.Path]::GetFullPath($To); $in = "$To\in"; $null = New-Item -ItemType Directory -Force $in, "$To\scripts"; $files = @{}; $states = [ordered]@{}; $missing = @()
Remove-Item "$in\in.json", "$in\*.zip" -ErrorAction Ignore        # nothing of an older download gets into this one

# GitHub's API often drops the connection on this PC, so each call gets a few tries.
function Get-GitHub([string]$Path, [string]$File) {
    foreach ($try in 1..5) {
        try { if ($File) { gh api "repos/$Fork/$Path" > $File; return } else { $answer = gh api "repos/$Fork/$Path"; return $answer | ConvertFrom-Json } }
        catch { if ($try -eq 5) { throw }; Start-Sleep 3 }
    }
}
# The Az.Batch in a zip, as hashes: one file in the package, two in the test project
function Get-BatchDll([string]$Zip) {
    $z = [IO.Compression.ZipFile]::OpenRead($Zip)
    try { foreach ($e in $z.Entries | Where-Object Name -eq 'Microsoft.Azure.PowerShell.Cmdlets.Batch.dll') { $s = $e.Open(); try { (Get-FileHash -InputStream $s).Hash } finally { $s.Dispose() } } } finally { $z.Dispose() }
}

foreach ($one in @('first31', '31', '1.0.0', ''), @('all50', 'pr8-deletes', '1.0.1-alpha.<date>.<number>', ', SDK (1\.0\.1-alpha\.20\d{6}\.\d+)')) {
    $state, $name, $sdk, $own = $one
    if ($state -eq 'first31') { $id = 52852152211; $head = '5053a69608917902094c385f3bce8cec3f4fe873'; $ci = '8adb60ffd7f400be4f9feb4604d2487ea5b6e482' }
    else { $id = 52852237632; $head = '420ed618de760c365648be027c1b9f932de511c4'; $ci = '0ae615f20ec15b502ed5da8fb974ab3b4ecf81e0' }
    $short = $head.Substring(0, 11); $green = @(Get-GitHub "actions/runs/$id")
    if ($green[0].conclusion -ne 'success' -or $green[0].head_sha -ne $ci -or $green[0].run_attempt -ne 1) { throw "Unexpected build $id" }
    $r = $green | Where-Object { ($_.head_commit.message -split '\n')[0] -cmatch "^CI: $name at $short$own$" } | Select-Object -First 1
    if (-not $r) {
        $missing += "${state}: no green run of ci/$name for $short with SDK $sdk. " + $(if ($green) { "The newest green one is '$(($green[0].head_commit.message -split '\n')[0])', $($green[0].html_url)" } else { 'There is no green one at all' }); continue
    }
    if ($own) { $sdk = [regex]::Match($r.head_commit.message, $own).Groups[1].Value }
    # The run's own commit has only the workflow (and for all 50 the SDK package), and right under it is the branch.
    $c = Get-GitHub "commits/$($r.head_sha)"; if (@($c.parents).Count -ne 1 -or $c.parents[0].sha -ne $head) { throw "$($r.html_url) isn't right on top of ci/$name at $short" }
    $allowed = '^\.github/'; if ($own) { $allowed += '|^tools/LocalFeed/Azure\.Compute\.Batch\.[\w.-]+\.nupkg$|^src/Batch/(Batch/Batch|Batch\.Test/Batch\.Test)\.csproj$' }
    $odd = @($c.files.filename) -notmatch $allowed; if ($odd) { throw "The commit of $($r.html_url) also changes $($odd -join ', ')" }

    # The number at the end of both names is the attempt. In one attempt, the Windows job makes the test project and also the DLLs of the package.
    $saved = @((Get-GitHub "actions/runs/$($r.id)/artifacts?per_page=100").artifacts | Where-Object { -not $_.expired })
    $attempt = $saved.name -match '^batch-package-\d+$' -replace '\D' | Where-Object { "batch-recordings-$_" -in $saved.name } | Sort-Object { [int]$_ } | Select-Object -Last 1
    if (-not $attempt) { $missing += "${state}: $($r.html_url) has no package and test project of the same attempt, or they're older than 30 days. Start all its jobs again"; continue }
    $dll = foreach ($kind in 'package', 'recordings') {
        $a = $saved | Where-Object name -eq "batch-$kind-$attempt"; $file = "$state-$kind.zip"; Write-Host "$file, $([Math]::Round($a.size_in_bytes / 1MB)) MB"
        Get-GitHub "actions/artifacts/$($a.id)/zip" "$in\$file"
        $files[$file] = (Get-FileHash "$in\$file").Hash; if ($a.digest -ne "sha256:$($files[$file])") { throw "The download of $file is broken. Try again" }
        Get-BatchDll "$in\$file"
    }
    if ($dll.Count -ne 3 -or @($dll | Select-Object -Unique).Count -ne 1) { throw "The package and the test project of $($r.html_url) don't have the same Az.Batch" }
    $states[$state] = [ordered]@{ branch = "ci/$name"; commit = $head; sdk = $sdk; run = "$($r.html_url)/attempts/$attempt"; dll = $dll[0] }
}

# What customers have today. The hashes are those of the PowerShell Gallery. Two releases, because only these have the same files as the Gallery.
foreach ($p in @(
        @('Az.Accounts.5.5.5.nupkg', 'v17.0.0-November2026', 'Az-Cmdlets-17.0.0.41393.tar.gz', 'AD7F88EE80E3D3C774F7F172AE1160F1EDADB6BC92245C9DC51110FB46FD4C465248C734488E3AF446CCE0E3D924EE6A96FF115A20B031576DEAC844F835E78F'),
        @('Az.Batch.4.1.3.nupkg', 'v17.1.0-December2026', 'Az-Cmdlets-17.1.0.41426.tar.gz', '2A47CE1A15202AAE79ACC8A49112947754535E254AEB96058492A6CD2DEF75B3EB3B7B9260FC42EDA24DCB3D51430871545C44ADF8DE8E3381CB00F379DCBF06'))) {
    $name, $tag, $archive, $sha = $p; $file = "$in\$name"
    if (-not (Test-Path $file) -or (Get-FileHash $file -Algorithm SHA512).Hash -ne $sha) {
        Write-Host "$name, from $archive (140 MB)"; gh release download $tag -R Azure/azure-powershell -p $archive -D $in --clobber
        $tar = [Formats.Tar.TarReader]::new([IO.Compression.GZipStream]::new([IO.File]::OpenRead("$in\$archive"), [IO.Compression.CompressionMode]::Decompress))
        try { while ($e = $tar.GetNextEntry()) { if ((Split-Path $e.Name -Leaf) -eq $name) { $e.ExtractToFile($file, $true); break } } } finally { $tar.Dispose() }
        Remove-Item "$in\$archive"; if ((Get-FileHash $file -Algorithm SHA512).Hash -ne $sha) { throw "Not the released package: $name" }
    }
    $files[$name] = (Get-FileHash $file).Hash
}
foreach ($s in $states.Keys) { Write-Host "Has ${s}: $($states[$s].branch) at $($states[$s].commit.Substring(0, 11)), SDK $($states[$s].sdk), $($states[$s].run)" }
foreach ($m in $missing) { Write-Host "MISSING $m" -ForegroundColor Yellow }
if (-not $states.Count) { throw "Neither state is ready, so there's nothing to copy yet" }
[IO.File]::WriteAllText("$in\in.json", (ConvertTo-Json @{ files = $files; states = $states } -Depth 5))
foreach ($f in 'lib.ps1', 'calls.ps1', 'compare.ps1', 'offline.ps1', 'cases.ps1', 'windows.ps1', 'prepare.ps1', 'tests.csv') { Copy-Item "$PSScriptRoot\$f" "$To\scripts" -Force }
if ($states.Count -ne 2) { throw 'Missing a build' }
