# Puts every number of the run next to the expected one from expected.psd1, in the page of the run and in summary.md.
# Fails if one differs or is missing.
param([Parameter(Mandatory)][string]$Job, [string]$Results = 'results/1.1.1')
$want = Import-PowerShellDataFile "$PSScriptRoot/expected.psd1"
$got = @{ Jobs = $Job }
if (!(Test-Path "$Results/package/sdk.txt")) { $got.Jobs += '; no results' }

$every = @(); $bodyless = @(); $tokens = @()
foreach ($run in 'netstandard', 'netframework') {
    $dir = "$Results/own/logs-$run"
    if (!(Test-Path "$dir/results.csv" -PathType Leaf)) { continue }
    foreach ($group in Import-Csv "$dir/results.csv" | Group-Object Sdk, Edition) {
        $rows = $group.Group
        $sdk = $rows[0].Sdk; $edition = $rows[0].Edition
        $right = { param($kind) $k = @($rows | Where-Object Kind -eq $kind); "$(@($k | Where-Object Right -eq 'True').Count) of $($k.Count)" }
        $lengths = { param($kind) ($rows | Where-Object Kind -eq $kind | ForEach-Object { "$($_.Sent)/$($_.Signed)" } | Select-Object -Unique) -join ', ' }
        $key = "Our test, $sdk, PowerShell $edition"
        $got[$key] = "DELETE $(& $right 'DELETE') ($(& $lengths 'DELETE')), POST $(& $right 'POST') ($(& $lengths 'POST')), conditions $(& $right 'conditions'), every header $(& $right 'headers'), 503+retry $(& $right 'retry')"
        # Equal totals can hide a failing DELETE and a passing POST, or two successful calls instead of a retry.
        foreach ($row in $rows) {
            $isDelete = $row.Request -clike 'DELETE *'
            $expectedRight = if ($row.Kind -in 'token', 'control') { $true }
                elseif ($sdk -like 'fixed*') { $true } # Also with every header: .NET only sends the headers of a body if there is one.
                elseif ($row.Kind -eq 'headers') { $false }
                elseif ($isDelete) { $sdk -ne 'old' -or $edition -ne '5.1' } # Only HttpClient on .NET Framework sends a length.
                else { $true }
            if ($row.Right -cne [string]$expectedRight) { $got[$key] += "; unexpected $($row.Kind) $($row.Operation)" }
            if ($row.Kind -eq 'retry' -and (!$row.Date -or "$($row.Attempt):$($row.Answer)" -notin '1:503', '2:200')) { $got[$key] += '; bad retry' }
        }
        if (!(Test-Path "$dir/wire-$sdk-ps$edition-sdk.txt" -PathType Leaf)) { $got[$key] += '; missing wire log' }
        $dates = ($rows | Where-Object Kind -eq 'retry' | Group-Object Operation | ForEach-Object { @($_.Group.Date | Select-Object -Unique).Count } | Select-Object -Unique) -join ' or '
        $every += "$($rows.Count) requests, controls $(& $right 'control'), $dates dates for each retry, token left alone $(& $right 'token')"
        if ($sdk -like 'fixed*') {
            $bodyless += $rows | Where-Object Kind -in 'DELETE', 'POST' | ForEach-Object { "length $($_.Sent), body $($_.Body), $(if ($_.ContentType) { $_.ContentType } else { 'no type' }), $(if ($_.TransferEncoding) { $_.TransferEncoding } else { 'no encoding' })" }
        }
    }
    $tokens += @(Get-Content "$dir/token.txt" -ErrorAction SilentlyContinue | Where-Object { $_ })
    $used = @(foreach ($text in Get-Content "$dir/summary.txt" -ErrorAction SilentlyContinue) { if ($text -match '^\S+, PowerShell \S+, sdk : (.+)$') { $Matches[1].Trim() } })
    $got["Our test, really used, $run"] = "$($used.Count) runs: $(($used | Select-Object -Unique) -join ' / ')"
    $text = Get-Content "$dir/recheck.txt" -Raw -ErrorAction SilentlyContinue
    $numbers = foreach ($what in 'as the driver', 'right', 'wrong', 'control\)') { if ($text -match "${what}: (\d+)") { $Matches[1] } else { 'missing' } }
    $got["Our test, checked again in Python, $run"] = '{0} signatures: {1} right, {2} wrong, {3} with a wrong key' -f $numbers
}
if ($every) {
    $got['Our test, every run'] = "$($every.Count) runs: $(($every | Select-Object -Unique) -join ' / ')"
    $got['Our test, DELETEs and POSTs without a body, fixed SDK'] = "$($bodyless.Count) requests: $(($bodyless | Select-Object -Unique) -join ' / ')"
    $got['Our test, DELETE with a token is the same with and without the fix'] = "$(@($tokens -like '*: True').Count) of $($tokens.Count)"
}

$note = 'Fixed: our test package of azure-sdk-for-net 98a5e795, the head of [pull request 65930](https://github.com/Azure/azure-sdk-for-net/pull/65930). Never released. Old: the released 1.1.0.'
if (Test-Path "$Results/package/package.json") {
    $package = Get-Content "$Results/package/package.json" -Raw | ConvertFrom-Json
    $got['Package, file'] = $package.File -creplace '(?<=-alpha\.)20\d{6}(?=\.1\.nupkg$)', '(yyyymmdd)'
    $got['Package, made from commit'] = $package.Commit
    $got['Package, needs'] = $package.Needs
    $tested = Get-Content "$Results/own/tested-dll.txt" -ErrorAction Ignore
    $got['Package, same DLL as in our test'] = if ($package.Dll -and $tested -ceq $package.Dll) { 'yes' } else { 'no' }
    $note += " **$($package.File)**, SHA-256 $($package.Sha256), $($package.Assembly)"
}
$got["The SDK's own API check against 1.1.0"] = [string](Get-Content "$Results/package/api-check.txt" -ErrorAction Ignore | Select-Object -First 1)

$different = 0
$table = foreach ($row in $want.Rows) {
    $value = if ($got[$row[0]]) { $got[$row[0]] } else { 'no result' }
    $mark = if ($value -ceq $row[1]) { 'OK' } else { $different++; '**DIFFERENT**' }
    "| $mark | $($row[0]) | $($row[1]) | $value |"
}
$files = @(Get-ChildItem $Results -Recurse -File -ErrorAction Ignore)
$versions = @($files | Where-Object Name -in 'sdk.txt', 'runner.txt' | Get-Content) + @($files | Where-Object Name -like 'wire-*.txt' | Select-String '^PowerShell \d' | ForEach-Object Line) | Sort-Object -Unique
$title = if ($different) { "$different of $($want.Rows.Count) checks are different" } else { "All $($want.Rows.Count) checks came out as expected" }
$page = @("## $title", '', $note, '', "$($versions -join '; ')", '', '| | Check | Expected | Got |', '|---|---|---|---|') + $table
$page | Tee-Object summary.md
if ($env:GITHUB_STEP_SUMMARY) { $page | Add-Content $env:GITHUB_STEP_SUMMARY }
if ($different) { throw $title }
