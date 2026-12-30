function Note([string]$What, $Problem) {
    $text = "- $(Get-Date -Format 'h:mm tt'), ${What}: $($Problem.Exception.Message ?? $Problem) $($Problem.ErrorDetails)" -replace '\s+', ' '
    if (Find-Secret $text) { $text = "- $(Get-Date -Format 'h:mm tt'), ${What}: failed. The message has a key or a link, so it isn't shown" }
    Write-Warning $text; Add-Content "$out\problems.txt" $text
}

function Start-Windows([string]$Part, [string]$Account, [string[]]$More = @()) {
    $running = @(); $no = 0; $stop = (Get-Date).AddMinutes(30); if ($stop -gt $Until) { $stop = $Until }
    $all = foreach ($auth in 'entra', 'key') { foreach ($m in @('released') + $live) { foreach ($e in '7', '5.1') { if ("$m$e$auth" -ne 'released5.1key') { [pscustomobject]@{ Name = "$Part-$m-$e-$auth"; Module = $m; Edition = $e; Auth = $auth } } } } }
    Add-Content "$out\windows.txt" $all.Name
    foreach ($w in $all) {
        while (@($running | Where-Object { -not $_.HasExited }).Count -ge 6 -and (Get-Date) -lt $stop) { Start-Sleep 2 }
        if ((Get-Date) -ge $stop) { break }
        $no++; Write-Host "  $($w.Name) is win$no"
        $a = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned', '-File', "$PSScriptRoot\calls.ps1", '-Module', "$root\modules\$($w.Module)", '-Part', $Part, '-Auth', $w.Auth, '-Prefix', "win$no") +
            @('-Group', $group, '-Account', $Account, '-Later', $later, '-Out', "$out\$($w.Name).json") + $More
        $p = Start-Process ($w.Edition -eq '7' ? "$PSHOME\pwsh.exe" : 'powershell.exe') -ArgumentList $a -NoNewWindow -PassThru; $null = $p.Handle; $running += $p; $Children.Add($p)
        Start-Sleep 3        # they all read the same file with the sign-in
    }
    for ($i = 0; $i -lt $running.Count; $i++) {
        $p = $running[$i]
        if (-not $p.WaitForExit([Math]::Max(1, [int]($stop - (Get-Date)).TotalMilliseconds))) { $p.Kill($true) }
        if (-not $p.HasExited -or $p.ExitCode -ne 0) { Add-Content "$out\windows.txt" "$($all[$i].Name)-FAILED" }
    }
    foreach ($w in $all) { if (-not (Test-Path "$out\$($w.Name).json")) { $last = Get-Content "$out\$($w.Name).json.partial" -Tail 1 -ErrorAction Ignore | ConvertFrom-Json; Note $w.Name "no result. Its last call: $($last.Name ?? 'none')" } }
}

# The launcher above is from the day script. Don't stop at the live gate: diagnose both parts even on failure.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib.ps1"
$root = 'C:\day'; $out = "$root\results"; $group = 'offline'; $live = @('first31', 'all50')
$Until = (Get-Date).AddMinutes(16); $later = (Get-Date).ToUniversalTime().Date.AddDays(7).ToString('yyyy-MM-ddTHH:mm:ssZ')
$env:DAY_LOGS = 'https://example.invalid/logs'
Copy-Item "$root\prepared.json" "$out\states.json"
try {
    Start-Windows zero madeupbatch
    $gate = & "$PSScriptRoot\compare.ps1" -Folder $out
    Copy-Item "$out\report.md" "$out\zero.md"
    Start-Windows nodes madeupbatch @('-Pool', 'shared_1', '-Shared', 'nodeA', '-Second', 'nodeB', '-Dir', 'workitems/shared', '-Sha', $env:FILE_HASH)
    $null = & "$PSScriptRoot\compare.ps1" -Folder $out
    $report = Get-Content "$out\report.md"
    $report | Select-String 'signatures accepted|^-\s+\*\*(zero|nodes)-' | Select-Object -First 24 | ForEach-Object { Write-Host $_.Line }
    foreach ($s in $live) { if ($gate[$s].Lost -or $gate[$s].Worst) { throw "Initial comparison failed for $s" } }
    if (@(Get-ChildItem $out -Filter '*-*-*-*.json').Count -ne 22 -or
        $report[2] -notlike '*Missing or wrong: 35 recordings; the communication mode; the deletion.*' -or
        $report[3] -notlike '*Missing or wrong: 22 recordings; the communication mode; the deletion.*') { throw 'See offline comparison: report.md' }
} finally {
    foreach ($p in $Children) { if (!$p.HasExited) { $p.Kill($true) } }
}
