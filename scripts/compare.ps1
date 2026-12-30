# Offline. Compares old and new, and checks every request and answer against what calls.ps1 expects. The first lines of report.md are the end result, one per state: GREEN, or what's missing.
# If an expectation of ours was wrong, run it again with -Corrected @{ 'name of the call' = 'the right expectation, with win\d+ for the window, and without a query' }. That needs no Azure.
#Requires -Version 7.4
param([string]$Folder, [hashtable]$Corrected = @{}, [switch]$SelfTest)
$ErrorActionPreference = 'Stop'
# What moved to the new SDK: in first31 the first list, in all50 every command
$First31 = 'Get-AzBatchPool New-AzBatchPool Set-AzBatchPool Start-AzBatchPoolResize Enable-AzBatchAutoScale Test-AzBatchAutoScale Get-AzBatchPoolNodeCount Get-AzBatchSupportedImage Get-AzBatchJob New-AzBatchJob Set-AzBatchJob Disable-AzBatchJob Get-AzBatchJobPreparationAndReleaseTaskStatus Get-AzBatchJobSchedule New-AzBatchJobSchedule Set-AzBatchJobSchedule Get-AzBatchTask New-AzBatchTask Set-AzBatchTask Get-AzBatchSubtask Get-AzBatchTaskCount Get-AzBatchTaskSlotCount Get-AzBatchComputeNode Remove-AzBatchComputeNode Get-AzBatchComputeNodeExtension Get-AzBatchRemoteLoginSetting Start-AzBatchComputeNodeServiceLogUpload New-AzBatchComputeNodeUser Set-AzBatchComputeNodeUser Get-AzBatchNodeFile Get-AzBatchNodeFileContent' -split ' '
$Last19 = 'Disable-AzBatchAutoScale Stop-AzBatchPoolResize Enable-AzBatchJob Stop-AzBatchJob Enable-AzBatchJobSchedule Disable-AzBatchJobSchedule Stop-AzBatchJobSchedule Enable-AzBatchTask Stop-AzBatchTask Enable-AzBatchComputeNodeScheduling Disable-AzBatchComputeNodeScheduling Restart-AzBatchComputeNode Reset-AzBatchComputeNode Remove-AzBatchPool Remove-AzBatchJob Remove-AzBatchJobSchedule Remove-AzBatchTask Remove-AzBatchComputeNodeUser Remove-AzBatchNodeFile' -split ' '
$All = $First31 + $Last19
$Label = @{ first31 = 'The 31 commands'; all50 = 'All 50 commands' }
# The requests that still go through the old SDK. Only the last 19 commands send to these addresses.
$OldSdk = @{
    released = '.'
    first31  = '^(DELETE .+|POST /(pools/[^/]+/(disableautoscale|stopresize|nodes/[^/]+/(enablescheduling|disablescheduling|reboot|reimage))|jobs/[^/]+/(enable|terminate|tasks/[^/]+/(terminate|reactivate))|jobschedules/[^/]+/(enable|disable|terminate)))$'
    all50    = '(?!)'
}
# On the new SDK, these reads and saves keep today's API version. All other requests use the new one.
$KeepsVersion = '^(GET /(pools|jobs|jobschedules)(/[^/]+)?|GET /jobschedules/[^/]+/jobs|GET /jobs/[^/]+/tasks(/[^/]+)?|PUT /(jobs|jobschedules)/[^/]+|POST /pools/[^/]+/updateproperties)$'
# Both SDKs send a request again after one of these answers, or after none. Batch was busy (503) once in the recordings of December.
$TryAgain = '^(nothing|RequestTimeout|TooManyRequests|429|InternalServerError|BadGateway|ServiceUnavailable|GatewayTimeout)$'

# The requests of a call, without a try that was repeated. The report names those.
function Get-Sent($Call) {
    $all = @(foreach ($s in $Call.Sent) {
            if ($s -match '^(old|new) SDK, (\S+) ([^?]+?)(\?.*)? -> (\S+)$') {
                $m = $Matches; $query = [uri]::UnescapeDataString("$($m[4])").TrimStart('?'); $version = [regex]::Matches("&$query", '(?i)(?<=&api-version=)[^&\s]+').Value -join '+'
                [pscustomobject]@{ Line = $s -replace ' -> \S+$'; Sdk = $m[1]; What = "$($m[2]) $([uri]::UnescapeDataString($m[3]))"; Query = $query; Version = $version; Status = $m[5] }
            } else { [pscustomobject]@{ Line = $s; Sdk = '?'; What = "something that can't be read: $s"; Query = ''; Version = '?'; Status = '?' } }
        })
    for ($i = 0; $i -lt $all.Count; $i++) { if ($i + 1 -ge $all.Count -or $all[$i].Status -notmatch $TryAgain -or $all[$i].Line -cne $all[$i + 1].Line) { $all[$i] } }
}
function Get-Kind($Call) {
    if ($Call.Errors -match 'Error code: (\w+)') { return $Matches[1] }
    if ($Call.Errors) { return $Call.Errors -match 'BatchClient that is in the closed state' ? 'closed' : 'error' }
    if (-not $Call.Output) { return 'nothing' }
    $types = @([regex]::Matches($Call.Output, '(?m)^\[\d+\] is \S+\.(\w+)$') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    $types ? $types -join '+' : 'text'
}
# The first thing that isn't as calls.ps1 expects it: the number of requests, then of each its method, address, SDK, API version, query and status, then the answer. Nothing if all of it is right.
# -UntilOld checks only the requests before the first one that goes through the old SDK.
function Get-Wrong($Call, [string]$Module, [switch]$UntilOld) {
    $left, $text = $Call.Expect -split ' with ', 2; $kind = ''; $sent = @(Get-Sent $Call)
    $want = @(foreach ($part in $left -split ', ') {
            $times = 1; $more = $false
            if ($part -match '^(\d+)(\+?)x (.+)$') { $times = [int]$Matches[1]; $part = $Matches[3]; $more = [bool]$Matches[2]; if ($more) { $times = [Math]::Max($times, $sent.Count) } }        # "2+x": as many pages as Batch makes, but two at least
            $method, $path, $status, $kind = $part -split ' ', 4; $path, $query = $path -split '\?', 2
            foreach ($i in 1..$times) { [pscustomobject]@{ What = "$method $path"; Query = $more -and $i -gt 1 ? '' : [uri]::UnescapeDataString("$query"); Status = $status } }        # Batch itself writes the address of a next page
        })
    if ($UntilOld) { $n = 0; while ($n -lt $want.Count -and $want[$n].What -notmatch $OldSdk[$Module]) { $n++ }; $want = @($want | Select-Object -First $n) }
    for ($i = 0; $i -lt [Math]::Max($want.Count, $sent.Count); $i++) {
        $no = "request $($i + 1) of $($want.Count)"
        if ($i -ge $sent.Count) { return "$no is missing, $($want[$i].What). $(Get-Kind $Call)" }
        $r = $sent[$i]; if ($i -ge $want.Count) { return "one request too many, $($r.What) -> $($r.Status)" }
        if ($r.What -notmatch "^$($want[$i].What)$") { return "$no is $($r.What)" }
        $sdk = $r.What -match $OldSdk[$Module] ? 'old' : 'new'
        if ($r.Sdk -ne $sdk) { return "$no, $($r.What), went through the $($r.Sdk) SDK" }
        $version = $sdk -eq 'new' -and $r.What -notmatch $KeepsVersion ? '2025-06-01' : '2024-07-01.20.0'
        if ($r.Version -ne $version) { return "$no, $($r.What), has API version '$($r.Version)'" }
        foreach ($q in $want[$i].Query -split '&') { if ($q -and -not "&$($r.Query)&".Contains("&$q&")) { return "$no, $($r.What), was sent without '$q'" } }
        if ($r.Status -notmatch "^($($want[$i].Status))$") { return "$no, $($r.What): status $($r.Status), $(Get-Kind $Call)" }
    }
    if ($UntilOld) { return }
    if ((Get-Kind $Call) -notmatch "^($kind)$") { return "answer $(Get-Kind $Call)" }
    if ($text -and $Call.Output -notmatch $text) { "answer without '$text'" }
}
function Get-Masked([string]$Text, [bool]$Shared) {
    $t = $Text -replace "`r", '' -replace '\bwin\d+_[0-9A-Fa-f-]{36}', '<own pool>' -replace "\bwin\d+(?=[-_\\'])", 'WIN' -replace '(?m)^RequestId: ?(?:[0-9a-f-]{36})?$', 'RequestId: <id>' -replace '(?m)^Time:\d{4}-\S+$', 'Time:<time>'
    $t = $t -replace '(?m)^V: \d{1,2}:\d\d:\d\d(\s[AP]M)? - ', 'V: '
    if ($Shared) { return $t }
    $t = $t -replace '(?m)(\.(?:CreationTime|LastModified|Timestamp|\w*TransitionTime|AllocationTime|StartTime|EndTime) = )\d{4}-\d\d-\d\dT\S+$', '$1<time>'
    $t -replace '0x8[0-9A-Fa-f]{14}', '<etag>' -replace 'tvmps_[0-9a-f]+_[dp]', '<node>'
}
# $AsToday: with a key on 5.1, the old SDK fails before it sends anything. That's right for the commands that didn't move.
function Get-Verdict($Old, $New, [string]$Module, [bool]$AsToday) {
    if (-not $New) { return 'NO ANSWER, the new one' }
    if (-not $Old) { return 'NO ANSWER, the released one' }
    if ($wrong = Get-Wrong $Old released) { return "NOT AS EXPECTED, the released one: $wrong" }
    if ($AsToday) {
        if ($New.Errors -notmatch 'Microsoft\.Extensions\.Primitives') { return 'NOT AS EXPECTED, missing the known 5.1 key failure' }
        $wrong = Get-Wrong $New $Module -UntilOld; return $wrong ? "NOT AS EXPECTED, before it fails as today: $wrong" : 'fails as today'
    }
    $last = @(Get-Sent $New)[-1]
    if ($last.Sdk -eq 'new' -and ($New.Ids -or $New.Errors -match 'BatchException')) {
        if (-not $New.ReplyId) { return 'NO ANSWER, no request ID in the last one' }
        if (@($New.Ids).Count -ne 1 -or @($New.Ids)[0] -ne "client '', service '$($New.ReplyId)'") { return "WRONG IDS: $($New.Ids -join ' and ')" }
    }
    if ($wrong = Get-Wrong $New $Module) { return "NOT AS EXPECTED, the new one: $wrong" }
    if ($last.Status -ne @(Get-Sent $Old)[-1].Status) { return 'DIFFERENT, status' }
    $shared = $New.Name -like 'shared*'
    foreach ($part in 'Output', 'Errors', 'Texts') {
        $a = (Get-Masked $Old.$part $shared) -split "`n"; $b = (Get-Masked $New.$part $shared) -split "`n"
        for ($i = 0; $i -lt [Math]::Max($a.Count, $b.Count); $i++) { if ($a[$i] -cne $b[$i]) { return "DIFFERENT, $part, line $($i + 1): $($a[$i])  <>  $($b[$i])" } }
    }
    'same'
}

# What a window wrote about itself has to fit the name of its file, and what's missing doesn't fit. The hash tells our Az.Batch from the released one: both are 4.1.3.
function Get-Misfit($W, $Run) {
    $d = $W.Data; $is = $Run[$W.Module]
    if (-not $d) { return 'its file is broken' }
    if ("$($d.Part) $($d.PowerShell) $($d.Auth)" -notlike "$($W.Part) $($W.Edition).* $($W.Auth)") { return "it ran '$($d.Part)' on PowerShell '$($d.PowerShell)' with the sign-in '$($d.Auth)'" }
    foreach ($name in 'Microsoft.Azure.PowerShell.Cmdlets.Batch', 'Microsoft.Azure.PowerShell.Cmdlets.Accounts', 'Microsoft.Azure.Batch', 'Azure.Compute.Batch', 'Azure.Core') {
        $line = @(@($d.Dlls) -like "$name *"); if (-not $line -and $name -eq 'Azure.Core' -and $W.Module -eq 'released') { continue }
        if ($line.Count -ne 1 -or $line[0] -notmatch "^\S+ (\S+) ([0-9A-F]{64}) from .*\\modules\\$($W.Module)\\") { return "$name isn't there or comes from another folder. $(@($d.Dlls) -like 'WRONG*')" }
        if ($name -eq 'Microsoft.Azure.PowerShell.Cmdlets.Batch' -and $Matches[2] -ne $is.dll) { return "its Az.Batch isn't the one of $($W.Module)" }
        if ($name -eq 'Azure.Compute.Batch' -and ($Matches[1] -split '\+')[0] -ne $is.sdk) { return "it has SDK $($Matches[1]), not $($is.sdk)" }
    }
}

# ---- the rules check themselves first: a call with two requests, a list with a filter and then a delete
$id = [guid]::NewGuid().ToString()
$list = "GET /pools?api-version=2024-07-01.20.0&`$filter=id eq 'a'"; $delete = 'DELETE /pools/win2-a?api-version='; $asks = "GET /pools?`$filter=id%20eq%20'a' OK"
function New-Answer($Change = @{}) {
    $a = [ordered]@{ Name = 'x'; Expect = "$asks, DELETE /pools/win\d-a NotFound PoolNotFound"; Command = 'Remove-AzBatchPool'; Uses = 'Get-AzBatchPool', 'Remove-AzBatchPool'; Ids = @("client '', service '$id'"); ReplyId = $id
        Sent = "old SDK, $list -> OK", "old SDK, $($delete.Replace('win2', 'win1'))2024-07-01.20.0 -> NotFound"; Output = "[0].Id = 'win1-a'"; Errors = "E`nClientRequestId: `nRequestId: `nError code: PoolNotFound"; Texts = 'V: 1:02:03 PM - a' }
    foreach ($k in $Change.Keys) { $a[$k] = $Change[$k] }; [pscustomobject]$a
}
$new50 = "new SDK, $list -> OK", "new SDK, ${delete}2025-06-01 -> NotFound"; $new31 = $new50[0], "old SDK, ${delete}2024-07-01.20.0 -> NotFound"
$good = @{ Sent = $new50; Output = "[0].Id = 'win2-a'"; Errors = "E`nClientRequestId: `nRequestId: $id`nError code: PoolNotFound"; Texts = 'V: 4:05:06 PM - a' }
$primitives = @{ Errors = 'Could not load Microsoft.Extensions.Primitives'; Ids = @(); Sent = @($new50[0]) }
foreach ($t in @(
        @('same', 'all50', @{}), @('same', 'first31', @{ Sent = $new31 }), @('DIFFERENT, Output', 'all50', @{ Output = "[0].Id = 'other'" }), @('DIFFERENT, Errors', 'all50', @{ Errors = 'Error code: PoolNotFound' }), @('DIFFERENT, Texts', 'all50', @{ Texts = '' }),
        @('NOT AS', 'all50', @{ Sent = @() }), @('NOT AS', 'all50', @{ Sent = @($new50[1]) }), @('NOT AS', 'all50', @{ Sent = $new50 + $new50[1] }), @('NOT AS', 'all50', @{ Sent = $new50[1], $new50[0] }),
        @('NOT AS', 'all50', @{ Sent = $new50.Replace('-> OK', '-> NoContent') }), @('NOT AS', 'all50', @{ Sent = $new50.Replace('-> OK', '-> nothing') }), @('NOT AS', 'all50', @{ Sent = $new50.Replace('GET /pools?', 'GET /jobs?') }), @('NOT AS', 'all50', @{ Sent = $new50.Replace('2024-07-01.20.0', '2025-06-01') }),
        @('NOT AS', 'all50', @{ Sent = $new50.Replace('win2-a', 'win2-b') }), @('NOT AS', 'all50', @{ Sent = $new50.Replace('2025-06-01', '2024-07-01.20.0') }), @('NOT AS', 'all50', @{ Sent = $new50.Replace('NotFound', 'Forbidden') }), @('NOT AS', 'all50', @{ Sent = $new31 }), @('NOT AS', 'first31', @{ Sent = $new50 }),
        @('NOT AS', 'all50', @{ Errors = 'Error code: JobNotFound' }), @('NOT AS', 'all50', @{ Expect = "$asks, DELETE /pools/win\d-a NotFound PoolNotFound with other" }),
        @('same', 'all50', @{ Sent = $new50.Replace("id eq 'a'", '%69d%20eq%20%27a%27') }), @('NOT AS', 'all50', @{ Sent = $new50.Replace("id eq 'a'", "id eq 'ab'") }), @('NOT AS', 'all50', @{ Sent = $new50.Replace("&`$filter=id eq 'a'", '') }),
        @('same', 'all50', @{ Sent = @($new50[0].Replace('OK', 'ServiceUnavailable')) + $new50 }), @('same', 'all50', @{ Sent = $new50[0], $new50[1].Replace('NotFound', 'nothing'), $new50[1] }), @('NOT AS', 'all50', @{ Sent = @($new50[0].Replace('OK', 'NotFound')) + $new50 }),
        @('fails as today', 'first31', $primitives, $true), @('NOT AS', 'first31', $primitives), @('NOT AS', 'first31', @{ Errors = $primitives.Errors; Ids = @(); Sent = $new31 }, $true),
        @('NO ANSWER', 'all50', @{ ReplyId = '' }), @('WRONG IDS', 'all50', @{ Ids = @("client '1', service '$id'") }), @('WRONG IDS', 'all50', @{ Ids = @("client '', service ''") })
    )) {
    $change = $good.Clone(); foreach ($k in $t[2].Keys) { $change[$k] = $t[2][$k] }
    $v = Get-Verdict (New-Answer) (New-Answer $change) $t[1] ([bool]$t[3]); if (-not $v.StartsWith($t[0])) { throw "The rules are broken: '$v' instead of '$($t[0])' for $($t[1]) and $($t[2] | ConvertTo-Json -Compress)" }
}
if (-not (Get-Verdict $null (New-Answer $good) all50).StartsWith('NO ANSWER') -or -not (Get-Verdict (New-Answer) $null all50).StartsWith('NO ANSWER')) { throw 'The rules are broken: a missing answer counts' }
foreach ($n in 1..3) {        # a list on one page is wrong, on two or three it's right
    $x = New-Answer @{ Expect = "2+x $asks nothing"; Sent = @("old SDK, $list -> OK") + @("old SDK, GET /pools?`$skiptoken=1&api-version=2024-07-01.20.0 -> OK") * ($n - 1); Output = ''; Errors = '' }
    if ([bool](Get-Wrong $x released) -ne ($n -eq 1)) { throw "The rules are broken: $n pages, '$(Get-Wrong $x released)'" }
}
$is = @{ released = @{ sdk = '1.0.0'; dll = 'B' * 64 }; all50 = @{ sdk = '1.0.1-alpha.20270102.1'; dll = 'A' * 64 } }
$dlls = 'Microsoft.Azure.PowerShell.Cmdlets.Batch 4.1.3', 'Microsoft.Azure.PowerShell.Cmdlets.Accounts 5.5.5', 'Microsoft.Azure.Batch 16.3.1+1', 'Azure.Compute.Batch 1.0.1-alpha.20270102.1+1', 'Azure.Core 1.64.0+1' | ForEach-Object { "$_ $('A' * 64) from C:\day\modules\all50\x.dll" }
$fits = @{ Part = 'zero'; PowerShell = '5.1.26100.1'; Auth = 'key'; Dlls = $dlls }
foreach ($change in @{}, @{ PowerShell = '7.6.11' }, @{ Auth = 'entra' }, @{ Part = 'nodes' }, @{ PowerShell = $null }, @{ Dlls = @() }, @{ Dlls = $dlls[0..2] }, @{ Dlls = @('WRONG: x') }, @{ Dlls = $dlls.Replace('all50', 'first31') }, @{ Dlls = $dlls.Replace('A' * 64, 'B' * 64) }, @{ Dlls = $dlls.Replace('1.0.1-alpha.20270102.1', '1.0.0') }) {
    $d = $fits.Clone(); foreach ($k in $change.Keys) { $d[$k] = $change[$k] }
    $x = Get-Misfit ([pscustomobject]@{ Part = 'zero'; Module = 'all50'; Edition = '5.1'; Auth = 'key'; Data = [pscustomobject]$d }) $is
    if ([bool]$x -ne [bool]$change.Count) { throw "The rules are broken: a window with $($change | ConvertTo-Json -Compress) gets '$x'" }
}
if ($First31.Count -ne 31 -or @($All | Select-Object -Unique).Count -ne 50) { throw 'The lists don''t have 31 and 50 commands' }
if ($SelfTest) { 'The rules hold.'; return }

$run = Get-Content "$Folder\states.json" -Raw | ConvertFrom-Json -AsHashtable; $states = @('first31', 'all50' | Where-Object { $run.ContainsKey($_) })
$windows = @(Get-ChildItem $Folder -File -Filter *.json | ForEach-Object {
        if ($_.Name -match '^(zero|nodes)-(released|first31|all50)-(7|5\.1)-(entra|key)\.json$') { [pscustomobject]@{ Part = $Matches[1]; Module = $Matches[2]; Edition = $Matches[3]; Auth = $Matches[4]; Name = $_.BaseName; Data = try { Get-Content $_.FullName -Raw | ConvertFrom-Json } catch { } } }
    })
$misfit = @{}; foreach ($w in $windows) { if ($why = Get-Misfit $w $run) { $misfit[$w.Name] = ", $why" } }; $windows = @($windows | Where-Object { -not $misfit[$_.Name] })        # a window that doesn't fit its name counts as missing
$launches = @(Get-Content "$Folder\windows.txt" -ErrorAction Ignore)
$parts = @($launches | ForEach-Object { ($_ -split '-')[0] } | Select-Object -Unique)
$look = [Collections.Generic.List[object]]::new(); $table = @(); $seen = @{}; $repeated = @(); $worst = @{}; $answer = [ordered]@{}
function Add-Look([string]$Module, [string]$Text) { $look.Add([pscustomobject]@{ State = $Module -eq 'released' ? '' : $Module; Text = $Text }) }        # what concerns the released one, concerns both
foreach ($part in $parts) { foreach ($m in @('released') + $states) { foreach ($way in '7-entra', '5.1-entra', '7-key', '5.1-key') {
            if ("$m-$way" -ne 'released-5.1-key' -and ("$part-$m-$way" -notin $windows.Name -or "$part-$m-$way-FAILED" -in $launches)) { Add-Look $m "**$part-$m-$way**: NO ANSWER$($misfit["$part-$m-$way"])" }
        } } }
foreach ($w in $windows) {
    $total = $w.Part -eq 'zero' ? ($w.Auth -eq 'key' ? 86 : 82) : ($w.Auth -eq 'key' ? 18 : 39); $must = $w.Part -eq 'zero' ? 12 : $w.Auth -eq 'entra' ? 2 : 0
    $known = @($w.Data.Facts.PSObject.Properties | Where-Object { $_.Name -notmatch '^waiting: |: all of it$' }).Count; if ($known -ne $must) { Add-Look $w.Module "**$($w.Name)**: NOT ANSWERED, $known facts instead of $must" }
    if (@($w.Data.Calls.Name | Select-Object -Unique).Count -ne $total) { Add-Look $w.Module "**$($w.Name)**: $(@($w.Data.Calls).Count) calls instead of $total" }
    foreach ($x in $w.Data.Calls) { $n = @($x.Sent).Count - @(Get-Sent $x).Count; if ($n) { $repeated += "- $($w.Name), $($x.Name): $n more, after $(@($x.Sent | ForEach-Object { ($_ -split ' -> ')[-1] }) -match $TryAgain -join ', ')" } }
}

foreach ($w in $windows | Where-Object Module -ne 'released') {
    # The released module fails with a key on 5.1, so both windows with a key are compared with the released one on 7.
    $partner = $windows | Where-Object Name -eq "$($w.Part)-released-$($w.Auth -eq 'key' ? '7' : $w.Edition)-$($w.Auth)"; $count = @{}; $mineBad = 0
    $names = @(@($w.Data.Calls.Name) + @($partner.Data.Calls.Name) | Where-Object { $_ } | Select-Object -Unique)
    foreach ($n in $names) {
        $mine = $w.Data.Calls | Where-Object Name -eq $n; $old = $partner.Data.Calls | Where-Object Name -eq $n
        foreach ($x in $mine, $old) { if ($x -and $Corrected[$n]) { $x.Expect = $Corrected[$n] } }
        $asToday = $w.Auth -eq 'key' -and $w.Edition -eq '5.1' -and $w.Module -eq 'first31' -and @($mine.Uses | Where-Object { $_ -in $Last19 }).Count
        $v = Get-Verdict $old $mine $w.Module $asToday; $count[$v]++
        if ($v -notin 'same', 'fails as today') { Add-Look $w.Module "**$($w.Name)**, ${n}: $v"; if ($v -notlike '*, the released one*') { $mineBad++ }; continue }
        # Two kinds of proof: the action worked, or Batch answered about the thing itself (404 or 409), so it accepted the sign-in. A refused signature is 403.
        $cmd = $mine.Command; $last = @(Get-Sent $mine)[-1]; $key = "$($w.Module)-$($w.Edition)-$($w.Auth) $cmd"
        $proof = if ($v -ne 'same') { $v } elseif ($last.Status -in 'NotFound', 'Conflict') { "accepted: $($last.Status) $(Get-Kind $mine)" } elseif (-not $mine.Errors -and ($cmd -notlike 'Get-*' -or $mine.Output)) { "worked, $($last.Sdk) SDK" }
        if ($proof -and (-not $seen[$key] -or $proof -like 'worked*' -or $seen[$key] -eq 'fails as today')) { $seen[$key] = $proof }
    }
    if ($w.Part -eq 'zero') { $worst[$w.Module] = [Math]::Max([int]$worst[$w.Module], $mineBad) }; $fine = [int]$count['same'] + [int]$count['fails as today']
    $table += [pscustomobject]@{ Window = $w.Name; PowerShell = $w.Data.PowerShell; Calls = $names.Count; Same = [int]$count['same']; 'Fails as today' = [int]$count['fails as today']; 'To look at' = $names.Count - $fine }
}
$columns = @(foreach ($s in $states) { foreach ($way in '7-entra', '7-key', '5.1-entra', '5.1-key') { "$s-$way" } })
if ('nodes' -in $parts -and 'zero' -in $parts) { foreach ($column in $columns) { foreach ($cmd in $All) {
            $s = ($column -split '-')[0]; $got = $seen["$column $cmd"]; $moved = $s -eq 'all50' -or $cmd -in $First31
            if ($column -like '*-entra' ? $got -notlike 'worked*' : -not $got -or ($moved -and $got -eq 'fails as today')) { Add-Look $s "**$column**, ${cmd}: NOT PROVEN, $($got ?? 'no answer that counts')" }
        } } }

$facts = @(foreach ($w in $windows) { foreach ($f in $w.Data.Facts.PSObject.Properties) { [pscustomobject]@{ Module = $w.Module; Window = $w.Name; What = $f.Name; Value = $f.Value } } })
$modes = @(Get-Content "$Folder\mode.txt" -ErrorAction Ignore); $recorded = @(Get-Content "$Folder\recordings.txt" -ErrorAction Ignore | Where-Object { $_ -like '*  recorded and played back*' } | ForEach-Object { ($_ -split '  ')[0, 1] -join ' ' })
$overall = $states ? 'GREEN' : 'NOT GREEN'; $again = @()
$top = foreach ($s in $states) {
    $mine = @($look | Where-Object State -in '', $s); $open = @($facts | Where-Object { $_.Module -in 'released', $s -and $_.Value -match '^(not |$)' } | Group-Object What)
    $left = @((Import-Csv "$PSScriptRoot\tests.csv" | Where-Object { $_.$s }).Test | Where-Object {
        $class, $test = $_ -split '\.'
        "$s $_" -notin $recorded -or -not (Get-Item -LiteralPath "$Folder\SessionRecords\$s\Microsoft.Azure.Commands.Batch.Test.ScenarioTests.$class\$test.json" -ErrorAction Ignore).Length
    })
    $missing = @(
        if ($left) { "$($left.Count) recordings$(if ($left.Count -lt 6) { " ($($left -join ', '))" })" }
        foreach ($part in 'zero', 'nodes') { if ($part -notin $parts) { "the windows '$part'" } }
        if ($mine) { "$($mine.Count) comparisons" }
        if ($open) { "$($open.Count) facts" }
        if (-not ($modes -match '^- mode-2024-07-01, nodes: 1, wanted (default|simplified), now simplified$') -or
            -not ($modes -match '^- mode-2025-06-01, nodes: 1, wanted (default|simplified), now simplified$')) { 'the communication mode' }
        if (-not (Test-Path "$Folder\deleted.txt")) { 'the deletion' }
    )
    if ($missing) { $overall = 'NOT GREEN' }
    $again += @(
        if ($left) { "record$($s -replace '\D')" }
        if ($missing -contains 'the communication mode') { 'nodes' }
        'zero', 'nodes' | Where-Object { $_ -notin $parts }
        @($mine.Text) + @($open.Group.Window) | ForEach-Object { [regex]::Match("$_", '^(?:\*\*)?(zero|nodes)-').Groups[1].Value }
    )
    "- **$($Label[$s]): $($missing ? 'NOT GREEN.' : 'GREEN.')** $($missing ? "Missing or wrong: $($missing -join '; '). " : '')Branch $($run[$s].branch) at $($run[$s].commit.Substring(0, 11)), SDK $($run[$s].sdk), [built here]($($run[$s].run))"
    # For day.ps1, after the windows without nodes: how many of them have no result, and the most calls of one in which the new one is wrong. It doesn't count what's wrong with the released one too: that's our expectation
    $answer[$s] = [pscustomobject]@{ Lost = @($mine | Where-Object Text -match '^\*\*zero-\S+\*\*: NO ANSWER').Count; Worst = [int]$worst[$s] }
}
$again = @('zero', 'nodes', 'record31', 'record50' | Where-Object { $_ -in $again })

$lines = @("# $overall - Azure day ($($states -join ', ')), $((Get-Item $Folder).CreationTime.ToString('MMM d, yyyy, h:mm tt'))", ''); $lines += $top; $lines += "- Corrected by hand: $($Corrected.Count ? ($Corrected.Keys -join ', ') : 'nothing')"
if ($again) { $lines += "- To repeat what's missing or wrong, in a new group: ``.\day.ps1 -Until '<end>' -Parts $($again -join ',')``. That doesn't help if our expectation is wrong (then -Corrected) or the new code." }
$lines += ''
if ($table) { $lines += '| ' + ($table[0].PSObject.Properties.Name -join ' | ') + ' |'; $lines += '|' + ('---|' * $table[0].PSObject.Properties.Name.Count); $lines += $table | ForEach-Object { '| ' + ($_.PSObject.Properties.Value -join ' | ') + ' |' } }
$lines += '', '## To look at', ''; $lines += $look.Count ? ($look | ForEach-Object { "- $($_.Text)" }) : 'Nothing.'
$lines += $facts | Where-Object Value -match '^(not |$)' | Group-Object What, Value | ForEach-Object { "- $($_.Group[0].What): $($_.Group[0].Value) ($($_.Group.Window -join ', '))" }
$lines += '', '## What stopped early', ''; $lines += (Get-Content "$Folder\problems.txt" -ErrorAction Ignore) ?? 'Nothing.'
$lines += '', '## Requests that were sent again (no error)', ''; $lines += $repeated ? $repeated : 'None.'
$lines += '', '## Communication mode of new pools with a node', '', 'The two pools have no wish and were made with one API version each. The pool of a job was made by `New-AzBatchJob` of that window.', ''; $lines += $modes ? $modes : '- Not answered for the two pools.'
$lines += $facts | Where-Object What -like 'communication mode*' | ForEach-Object { "- $($_.Window), $($_.What): $($_.Value)" }
$lines += '', '## Proof per command', '', '"worked": the action happened. "accepted": Batch looked for the thing and answered, so it accepted the signature.', '', "| Command | $($columns -join ' | ') |", ('|---|' + '---|' * $columns.Count)
$lines += foreach ($cmd in $All) { "| $cmd | $(($columns | ForEach-Object { $seen["$_ $cmd"] ?? '**none**' }) -join ' | ') |" }
$lines += ''; $lines += foreach ($column in $columns -like '*-key') { "- ${column}: $(@($All | Where-Object { $seen["$column $_"] -match '^(worked|accepted)' }).Count) signatures accepted, $(@($All | Where-Object { $seen["$column $_"] -eq 'fails as today' }).Count) fail as today" }
$lines += '', '## Facts', '', '| Window | What | |', '|---|---|---|'; $lines += $facts | ForEach-Object { "| $($_.Window) | $($_.What) | $($_.Value) |" }
$lines += '', '## What the saves changed (Batch''s own JSON before and after)', ''
$lines += foreach ($w in $windows) { foreach ($x in $w.Data.Calls | Where-Object Name -like 'save *') { "- $($w.Name), $($x.Name): $($x.Output -replace "`n", '; ')" } }
$lines += '', '## Accounts and DLLs', ''; $lines += Get-Content "$Folder\accounts.txt" -ErrorAction Ignore; $lines += $windows | ForEach-Object { $_.Data.Dlls } | Sort-Object -Unique | ForEach-Object { "- $_" }
[IO.File]::WriteAllLines("$Folder\report.md", [string[]]$lines)
$lines | Select-Object -First ($table.Count + 14) | Write-Host; Write-Host "All of it: $Folder\report.md"
$answer
