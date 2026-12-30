# One window: a fresh process with one Az.Batch and one way to sign in. day.ps1 starts it. Only a complete .json file counts; .partial shows how far a stopped one came.
param(
    [Parameter(Mandatory)][string]$Module, [ValidateSet('load', 'zero', 'nodes')][string]$Part = 'load', [ValidateSet('entra', 'key')][string]$Auth = 'entra',
    [string]$Prefix, [string]$Group, [string]$Account, [string]$Later, [string]$Out,
    [string]$Pool, [string]$Shared, [string]$Second, [string]$Dir, [string]$Sha        # only for the part "nodes": the two nodes, the task and the file that all windows read
)
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$env:PSModulePath = "$Module;$PSHOME\Modules"
. "$PSScriptRoot\lib.ps1"
Import-Module Az.Accounts; Import-Module Az.Batch

function Get-Loaded {
    foreach ($name in 'Microsoft.Azure.PowerShell.Cmdlets.Batch','Microsoft.Azure.PowerShell.Cmdlets.Accounts','Microsoft.Azure.Batch','Azure.Compute.Batch','Azure.Core') {
        $a = @([AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq $name })
        if (-not $a -and $name -eq 'Azure.Core' -and ($Part -eq 'load' -or $Module -like '*\released')) { continue }
        if ($a.Count -ne 1 -or [IO.Path]::GetFullPath($a[0].Location) -notlike "$Module\*" -or $a[0].GetCustomAttributes([Runtime.Versioning.TargetFrameworkAttribute], $false)[0].FrameworkName -ne '.NETStandard,Version=v2.0') { throw "Wrong or missing $name" }
        $file = [IO.Path]::GetFullPath($a[0].Location)        # with the hash, because our Az.Batch and the released one both say 4.1.3
        "$name $([Diagnostics.FileVersionInfo]::GetVersionInfo($file).ProductVersion) $((Get-FileHash $file).Hash) from $file"
    }
}
if ($Part -eq 'load') { Get-Loaded; exit 0 }

. "$PSScriptRoot\offline.ps1"
foreach ($s in $ctx.PrimaryAccountKey, $ctx.SecondaryAccountKey, ($env:DAY_LOGS -split '\?')[1]) { if ($s) { $Secrets.Add($s) } }
$Endpoint = $ctx.TaskTenantUrl; $c = @{ BatchContext = $ctx }; $P = $Prefix; $ns = 'Microsoft.Azure.Commands.Batch.Models'
$at = [datetime]::Parse($Later, [Globalization.CultureInfo]::InvariantCulture, 'RoundtripKind')
$password = "Pw1-$([guid]::NewGuid())"; $Secrets.Add($password); $pw = ConvertTo-SecureString $password -AsPlainText -Force
$work = Join-Path (Split-Path $Out) "$Part-$P"; $null = New-Item -ItemType Directory -Force $work
$Calls = New-Object Collections.ArrayList; $Facts = [ordered]@{}

# With a key on 5.1, the old SDK fails before it sends anything, and then it tries again for about a minute. One try is enough for the 19 commands that didn't move:
# else this window alone would need 25 minutes. A change of the key makes a new client, so it's checked before every call.
$OneTry = $Auth -eq 'key' -and $PSVersionTable.PSVersion.Major -eq 5 -and $Module -like '*\first31'; $OneTryClient = $null
function Stop-Retries {
    $old = $ctx.GetType().GetProperty('BatchOMClient', [Reflection.BindingFlags]'Instance,NonPublic').GetValue($ctx, $null)
    if (-not [object]::ReferenceEquals($old, $script:OneTryClient)) { $old.CustomBehaviors.Add([Microsoft.Azure.Batch.RetryPolicyProvider]::NoRetryProvider()); $script:OneTryClient = $old }
}

# $Expect has to be true with both SDKs. It names every request that the call sends, in order: method, path and status, with ", " between two requests, "3x " before
# one that comes three times and "2+x " before one that comes twice or more. Then the kind of answer: a type of Az.Batch, text, nothing, closed, an error code, or "error"
# if the answer has no code (HEAD). Each part is a regex. "with ..." is what the answer has to show. After a "?" is what the query has to contain, as plain text with %20 for
# a space. The range of a download is a header, but it's written there too. compare.ps1 checks all of it, and of each request also the SDK and the API version.
#
# While two Az commands run in one pipe, each of them shows the requests of both. So the first one is in brackets, (Get-...) | Set-..., and is done before the second one starts.
# Two calls have a real pipe, as customers write it. There, the ID that Batch gives to each request shows which ones are copies: the same ID is the same request.
function Call([string]$Name, [string]$Expect, [scriptblock]$Do) {
    $DebugPreference = 'Continue'; $VerbosePreference = 'Continue'; $ErrorActionPreference = 'Continue'
    if ($OneTry) { Stop-Retries }
    $all = New-Object Collections.ArrayList
    # With Entra the release can drop the first collection POST from its debug stream.
    # Listen to Microsoft.Rest directly for that call. No client ID override, no extra requests.
    $trace = $null
    if ($Name -eq '250 tasks at once' -and $Module -like '*\released' -and $Auth -eq 'entra') {
        $queue = [Collections.Concurrent.ConcurrentQueue[string]]::new()
        $trace = [Microsoft.Azure.Commands.ResourceManager.Common.ServiceClientTracingInterceptor]::new($queue, $null, $null)
        [Microsoft.Rest.ServiceClientTracing]::AddTracingInterceptor($trace)
    }
    try { & $Do *>&1 | ForEach-Object { if (-not $trace -or $_ -isnot [Management.Automation.DebugRecord]) { $null = $all.Add($_) } } }
    catch { $null = $all.Add($_) }
    finally { if ($trace) { $null = [Microsoft.Rest.ServiceClientTracing]::RemoveTracingInterceptor($trace) } }
    if ($trace) { foreach ($line in $queue) { $null = $all.Add([Management.Automation.DebugRecord]::new($line)) } }
    $sent = New-Object Collections.ArrayList; $objects = New-Object Collections.ArrayList; $errors = @(); $ids = @(); $texts = @(); $reply = ''; $answered = @{}
    foreach ($x in $all) {
        if ($x -is [Management.Automation.DebugRecord]) {
            if ($Name -in '250 tasks at once','tasks of a piped job','remove a task') {
                $sample = ($x.Message -split '\r?\n') -match '^\s*(?:HTTP (?:Method|REQUEST|RESPONSE)|Status Code|Absolute Uri|User-Agent|[\w-]*request-id|ocp-range|Accept-Language|GET|POST|DELETE|https://127\.0\.0\.1|OK)\b'
                if ($sample) { [IO.File]::AppendAllText("$Out.trace.txt", "$Name :: " + ($sample -join ' ') + "`n") }
            }
            if ($x.Message -match 'HTTP REQUEST =') {
                $reply = ''
                $sdk = if ($x.Message -match '(?im)^\s*x-ms-return-client-request-id\s*:') { 'new' } else { 'old' }
                $to = [regex]::Match($x.Message, 'Absolute Uri:\s+(https?://[^/\s]+)([^\r\n]*)'); $path = $to.Groups[2].Value.Trim()
                if ($to.Groups[1].Value -ne $Endpoint) { $path = "/another-address$path" }
                $range = [regex]::Match($x.Message, '(?im)^ocp-range *: *(\S+)').Groups[1].Value; if ($range) { $path += "&ocp-range=$range" }
                $null = $sent.Add("$sdk SDK, $([regex]::Match($x.Message, 'HTTP Method:\s+(\S+)').Groups[1].Value) $path -> nothing")
            }
            elseif ($x.Message -match 'HTTP RESPONSE =' -and $sent.Count) {
                $reply = [regex]::Match($x.Message, '(?im)^request-id *: *([0-9a-f-]{36})\r?$').Groups[1].Value
                if ($reply -and $answered.ContainsKey($reply)) {
                    # A second listener can repeat just the response. Remove only a matching pending copy.
                    if ($sent[-1] -ceq $answered[$reply]) { $sent.RemoveAt($sent.Count - 1) }
                    continue
                }
                if ($reply) { $answered[$reply] = $sent[-1] }
                $sent[$sent.Count - 1] = $sent[$sent.Count - 1] -replace '-> nothing$', "-> $([regex]::Match($x.Message, 'Status Code:\s+(\S+)').Groups[1].Value)"
            }
        }
        elseif ($x -is [Management.Automation.ErrorRecord]) {
            $e = $x.Exception; $kind = $e.GetType().FullName
            for ($i = $e.InnerException; $i; $i = $i.InnerException) { $kind += " < $($i.GetType().FullName)" }
            $errors += "$kind, $($x.FullyQualifiedErrorId), $($x.CategoryInfo.Category)`n$($e.Message)"; if ($e.InnerException) { $errors += "inside: $($e.GetBaseException().Message)" }
            if ($e.GetType().Name -eq 'BatchException') { $m = [regex]::Match($e.Message, '(?m)^ClientRequestId: ?(.*?)\r?\nRequestId: ?(.*?)\r?$'); $ids += "client '$($m.Groups[1].Value)', service '$($m.Groups[2].Value)'" }
        }
        elseif ($x -is [Management.Automation.VerboseRecord]) { $texts += "V: $($x.Message)" }
        elseif ($x -is [Management.Automation.WarningRecord]) { $texts += "W: $($x.Message)" }
        elseif ($x -isnot [Management.Automation.InformationRecord]) { $null = $objects.Add($x) }
    }
    $lines = for ($i = 0; $i -lt $objects.Count; $i++) { Show $objects[$i] "[$i]" }
    $uses = @([regex]::Matches("$Do", '\b(?!New-AzBatchResourceFile)[A-Z][a-z]+-AzBatch\w+') | ForEach-Object { $_.Value })        # the last one is the one that's tested
    $row = [pscustomobject]@{ Name = $Name; Expect = $Expect; Command = $uses[-1]; Uses = $uses; Sent = @($sent); Output = @($lines) -join "`n"; Errors = $errors -join "`n"; Ids = @($ids); ReplyId = $reply; Texts = $texts -join "`n" }
    $why = Find-Secret (ConvertTo-Json $row -Depth 5 -Compress)        # an error of the service can quote a signed link
    if ($why) { $row.Output = $row.Texts = ''; $row.Errors = "Not saved, because it has $why" }
    Save-Text "$Out.partial" (ConvertTo-Json $row -Depth 5 -Compress) -Append
    $null = $Calls.Add($row)
    Write-Host ('    {0} {1,-46} {2}' -f $P, $Name, $(if ($sent.Count) { $sent[$sent.Count - 1] } else { 'nothing sent' }))
}

function Fact([string]$Name, [scriptblock]$Get) { $Facts[$Name] = try { "$(& $Get)" } catch { "not known: $($_.Exception.Message)" } }

# A wait that takes too long only spoils the calls after it that need it. The report names it.
function Wait-Here([string]$What, [int]$Seconds, [scriptblock]$Test) { try { Wait-For $What $Seconds $Test } catch { $Facts["waiting: $What"] = "NOT REACHED in $Seconds seconds" } }

# Saves an object without a change. Batch's own JSON before and after, in both API versions, shows if the save changed anything else.
# Each of $Settings has to be there before. If Batch refuses the tags or the token settings, the object is made without them, and they stay NOT ANSWERED.
function Save-Unchanged([string]$Name, [string]$Kind, [string]$MadeWith, [hashtable]$Settings, [string]$Expect, [scriptblock]$Body, [scriptblock]$Save) {
    foreach ($s in $Settings.Keys) { $Facts["${Name}: $s"] = 'NOT ANSWERED, the save failed' }
    try { Save-AndCompare $Name $Kind $MadeWith $Settings $Expect $Body $Save } catch { $Facts["${Name}: all of it"] = "NOT ANSWERED: $($_.Exception.Message)" }
}
function Save-AndCompare($Name, $Kind, $MadeWith, $Settings, $Expect, $Body, $Save) {
    $id = ''; $refused = ''; $before = @(); $after = @()
    foreach ($pick in @(1, 1), @(1, 0), @(0, 1), @(0, 0)) {
        $b = & $Body @pick
        try { $null = Rest POST "/$Kind" $MadeWith $b; $id = $b.id; break } catch { $e = "$($_.ErrorDetails) $($_.Exception.Message)"; $refused += ' ' + [regex]::Match($e, '(?<="code":\s*")\w+|\b[45]\d\d\b').Value }
    }
    $look = { foreach ($v in $Today, $New) { Show (Rest GET "/$Kind/$id" $v) $v } }
    if ($id) {
        $before = @(& $look); Call $Name $Expect $Save; $after = @(& $look); $null = Rest DELETE "/$Kind/$id" $Today
        $row = $Calls[$Calls.Count - 1]; if ($row.Errors) { return }
        $changed = @(Compare-Object $before $after -CaseSensitive | Where-Object { $_.InputObject -notmatch '\.(eTag|lastModified|executionInfo\..*|state|previousState|allocationState|\w*[tT]ransitionTime) = ' } | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" })
        $row.Output = if ($changed) { "The save also changed:`n" + ($changed -join "`n") } else { "The save changed nothing else ($($before.Count) values)" }
    }
    foreach ($s in $Settings.Keys) {
        $Facts["${Name}: $s"] = if (-not ($before -match $Settings[$s])) { "NOT ANSWERED, not there before the save. Batch refused:$refused" } elseif ($after -match $Settings[$s]) { 'kept' } elseif ($Expect -match $s) { 'lost, as we expect today' } else { 'NOT KEPT' }
    }
}

function New-Vm([switch]$Disks) {
    $vm = New-Object "$ns.PSVirtualMachineConfiguration" -ArgumentList (New-Object "$ns.PSImageReference" -ArgumentList 'ubuntu-24_04-lts', 'canonical', 'server'), 'batch.node.ubuntu 24.04'
    if ($Disks) {        # the new API version writes both in another way
        $vm.DataDisks = New-Object "System.Collections.Generic.List[$ns.PSDataDisk]"
        $vm.DataDisks.Add((New-Object "$ns.PSDataDisk" -ArgumentList 0, 16, 'ReadOnly', 'PremiumLRS'))
        $vm.OSDisk = New-Object "$ns.PSOSDisk"; $vm.OSDisk.EphemeralOSDiskSettings = New-Object "$ns.PSDiffDiskSettings"; $vm.OSDisk.EphemeralOSDiskSettings.Placement = 'CacheDisk'
    }
    $vm
}
function New-Start([string]$Command = 'echo start') {
    $t = New-Object "$ns.PSStartTask" -ArgumentList "/bin/bash -c '$Command'"; $t.WaitForSuccess = $true; $t.MaxTaskRetryCount = 1; $t.EnvironmentSettings = @{ A = '1' }
    $t.UserIdentity = New-Object "$ns.PSUserIdentity" -ArgumentList (New-Object "$ns.PSAutoUserSpecification" -ArgumentList 'Pool', 'Admin'); $t
}
function New-PoolInfo([switch]$Own, [int]$Nodes) {
    $i = New-Object "$ns.PSPoolInformation"; if (-not $Own) { $i.PoolId = "$P-pool"; return $i }
    $s = New-Object "$ns.PSPoolSpecification"; $s.VirtualMachineSize = 'standard_d2ds_v5'; $s.VirtualMachineConfiguration = New-Vm; $s.TargetDedicatedComputeNodes = $Nodes; $s.Metadata = @{ team = 'track2' }
    if ($Nodes) { $s.StartTask = New-Start 'echo a > a.txt; echo b > b.txt' }
    $i.AutoPoolSpecification = New-Object "$ns.PSAutoPoolSpecification"; $i.AutoPoolSpecification.AutoPoolIdPrefix = $P; $i.AutoPoolSpecification.PoolLifetimeOption = 'Job'; $i.AutoPoolSpecification.PoolSpecification = $s; $i
}
$pool0 = @{ VirtualMachineSize = 'standard_d2ds_v5'; TargetDedicatedComputeNodes = 0; TargetLowPriorityComputeNodes = 0 }
$steady = { param($id) (Rest GET "/pools/$id" $Today).allocationState -eq 'steady' }

if ($Part -eq 'zero') {
    Call 'images' "GET /supportedimages?`$filter=osType%20eq%20'linux' OK PSImageInformation" { Get-AzBatchSupportedImage @c -Filter "osType eq 'linux'" }
    Call 'images, wrong filter' "GET /supportedimages?`$filter=noSuchName%20eq%20'x' BadRequest Invalid\w+" { Get-AzBatchSupportedImage @c -Filter "noSuchName eq 'x'" }

    # ---- pools
    Call 'new pool' 'POST /pools Created nothing' { New-AzBatchPool @c @pool0 -Id "$P-pool" -VirtualMachineConfiguration (New-Vm) -TaskSlotsPerNode 2 -ResizeTimeout ([timespan]'00:20:00') -DisplayName 'Azure day' -StartTask (New-Start) -Metadata @{ team = 'track2' } }
    Call 'the same pool again' 'POST /pools Conflict PoolExists' { New-AzBatchPool @c @pool0 -Id "$P-pool" -VirtualMachineConfiguration (New-Vm) }
    Call 'new pool with disks' 'POST /pools Created nothing' { New-AzBatchPool @c @pool0 -Id "$P-disks" -VirtualMachineConfiguration (New-Vm -Disks) }
    Wait-Here 'the pool is steady' 90 { & $steady "$P-pool" }
    Fact 'communication mode a new pool asks for' { $mode = (Rest GET "/pools/$P-pool" $Today).targetNodeCommunicationMode; if ($mode -in 'default', 'simplified') { $mode } else { "NOT AS WE EXPECT: $mode" } }
    Call 'pool' "GET /pools/$P-pool OK PSCloudPool with TaskSlotsPerNode = 2" { Get-AzBatchPool @c -Id "$P-pool" }
    Call 'pool with disks' "GET /pools/$P-disks OK PSCloudPool with DataDisks\[0\] is" { Get-AzBatchPool @c -Id "$P-disks" }
    Call 'pool with statistics' "GET /pools/$P-pool?`$select=id&`$expand=stats OK PSCloudPool" { Get-AzBatchPool @c -Id "$P-pool" -Select id -Expand stats }
    Call 'pools by filter' "GET /pools?`$filter=startswith(id,'$P-')&`$select=id,state,vmSize OK PSCloudPool" { Get-AzBatchPool @c -Filter "startswith(id,'$P-')" -Select 'id,state,vmSize' }
    Call 'change a pool' "GET /pools/$P-pool OK, POST /pools/$P-pool/updateproperties NoContent nothing" { $x = Get-AzBatchPool @c -Id "$P-pool"; $x.StartTask = New-Object "$ns.PSStartTask" -ArgumentList '/bin/true'; $x | Set-AzBatchPool @c }
    Call 'pool after the change' "GET /pools/$P-pool OK PSCloudPool with StartTask\.CommandLine = '/bin/true'" { Get-AzBatchPool @c -Id "$P-pool" }
    Wait-Here 'the pool is counted' 120 { @((Rest GET "/nodecounts?`$filter=poolId eq '$P-pool'" $Today).value).Count }
    Call 'node counts' "GET /pools/$P-pool OK, GET /nodecounts?`$filter=(poolId%20eq%20'$P-pool') OK PSPoolNodeCounts with Dedicated\.Total = 0" { (Get-AzBatchPool @c -Id "$P-pool") | Get-AzBatchPoolNodeCount @c }
    Call 'resize' "POST /pools/$P-pool/resize Accepted nothing" { Start-AzBatchPoolResize @c -Id "$P-pool" -TargetDedicatedComputeNodes 0 -ResizeTimeout ([timespan]'00:15:00') -ComputeNodeDeallocationOption TaskCompletion }
    Wait-Here 'the pool is steady' 90 { & $steady "$P-pool" }
    Call 'stop a resize that is over' "POST /pools/$P-pool/stopresize Conflict OperationInvalidForCurrentState" { Stop-AzBatchPoolResize @c -Id "$P-pool" }
    Call 'try a formula' "POST /pools/$P-disks/evaluateautoscale Conflict OperationInvalidForCurrentState" { Test-AzBatchAutoScale @c -Id "$P-disks" -AutoScaleFormula '$TargetDedicatedNodes=1;' }
    Call 'autoscale on' "POST /pools/$P-pool/enableautoscale OK nothing" { Enable-AzBatchAutoScale @c -Id "$P-pool" -AutoScaleFormula '$TargetDedicatedNodes=0;' -AutoScaleEvaluationInterval ([timespan]'00:10:00') }
    Call 'try a formula, with autoscale on' "POST /pools/$P-pool/evaluateautoscale OK PSAutoScaleRun with TargetDedicatedNodes=1" { Test-AzBatchAutoScale @c -Id "$P-pool" -AutoScaleFormula '$TargetDedicatedNodes=1;' }
    Call 'try a wrong formula' "POST /pools/$P-pool/evaluateautoscale OK PSAutoScaleRun" { Test-AzBatchAutoScale @c -Id "$P-pool" -AutoScaleFormula '$x=1/0;' }
    Call 'autoscale off' "POST /pools/$P-pool/disableautoscale OK nothing" { Disable-AzBatchAutoScale @c -Id "$P-pool" }

    # ---- a node that isn't there. With a key, "NodeNotFound" shows that Batch accepted the signature: a wrong one gets "AuthenticationFailed" before Batch looks for the node.
    $no = @{ BatchContext = $ctx; PoolId = "$P-pool" }; $ghost = "tvmps_$('0' * 64)_d"; $there = "/pools/$P-pool/nodes/$ghost"
    Call 'nodes of an empty pool' "GET /pools/$P-pool/nodes OK nothing" { Get-AzBatchComputeNode @no }
    Call 'no such node' "GET $there NotFound NodeNotFound" { Get-AzBatchComputeNode @no -Id $ghost }
    Call 'no such node: login' "GET $there/remoteloginsettings NotFound NodeNotFound" { Get-AzBatchRemoteLoginSetting @no -ComputeNodeId $ghost }
    Call 'no such node: extensions' "GET $there/extensions NotFound NodeNotFound" { Get-AzBatchComputeNodeExtension @no -ComputeNodeId $ghost }
    Call 'no such node: new user' "POST $there/users NotFound NodeNotFound" { New-AzBatchComputeNodeUser @no -ComputeNodeId $ghost -Name u1 -Password $pw -ExpiryTime $at }
    Call 'no such node: change user' "PUT $there/users/u1 NotFound NodeNotFound" { Set-AzBatchComputeNodeUser @no -ComputeNodeId $ghost -Name u1 -Password $pw }
    Call 'no such node: remove user' "DELETE $there/users/u1 NotFound NodeNotFound" { Remove-AzBatchComputeNodeUser @no -ComputeNodeId $ghost -Name u1 }
    Call 'no such node: scheduling off' "POST $there/disablescheduling NotFound NodeNotFound" { Disable-AzBatchComputeNodeScheduling @no -Id $ghost }
    Call 'no such node: scheduling on' "POST $there/enablescheduling NotFound NodeNotFound" { Enable-AzBatchComputeNodeScheduling @no -Id $ghost }
    Call 'no such node: restart' "POST $there/reboot NotFound NodeNotFound" { Restart-AzBatchComputeNode @no -Id $ghost }
    Call 'no such node: reset' "POST $there/reimage NotFound NodeNotFound" { Reset-AzBatchComputeNode @no -Id $ghost }
    Call 'no such pool: remove a node' "POST /pools/$P-none/removenodes NotFound PoolNotFound" { Remove-AzBatchComputeNode @c -PoolId "$P-none" -Ids $ghost -Force }
    Call 'no such node: log upload' "POST $there/uploadbatchservicelogs NotFound NodeNotFound" { Start-AzBatchComputeNodeServiceLogUpload @no -ComputeNodeId $ghost -ContainerUrl 'https://example.invalid/logs' -StartTime $at.AddDays(-9) }

    # ---- jobs and tasks. The pool has no nodes, so no task ever runs
    Call 'new job' 'POST /jobs Created nothing' {
        New-AzBatchJob @c -Id "$P-job" -PoolInformation (New-PoolInfo) -DisplayName 'Azure day' -Priority 5 -UsesTaskDependencies -OnAllTasksComplete NoAction -Metadata @{ team = 'track2' } -CommonEnvironmentSettings @{ X = '1' } `
            -Constraints (New-Object "$ns.PSJobConstraints" -ArgumentList ([timespan]'1.00:00:00'), 2) -JobPreparationTask (New-Object "$ns.PSJobPreparationTask" -ArgumentList '/bin/true') -JobReleaseTask (New-Object "$ns.PSJobReleaseTask" -ArgumentList '/bin/true')
    }
    Call 'new job with its own pool' 'POST /jobs Created nothing' { New-AzBatchJob @c -Id "$P-auto" -PoolInformation (New-PoolInfo -Own) }
    Call 'job' "GET /jobs/$P-job OK PSCloudJob with Priority = 5" { Get-AzBatchJob @c -Id "$P-job" }
    Call 'jobs by filter' "GET /jobs?`$filter=startswith(id,'$P-')&`$select=id,priority OK PSCloudJob" { Get-AzBatchJob @c -Filter "startswith(id,'$P-')" -Select 'id,priority' }
    Call 'change a job' "GET /jobs/$P-job OK, PUT /jobs/$P-job OK nothing" { $x = Get-AzBatchJob @c -Id "$P-job"; $x.Priority = 7; $x | Set-AzBatchJob @c }
    Call 'job after the change' "GET /jobs/$P-job OK PSCloudJob with Priority = 7" { Get-AzBatchJob @c -Id "$P-job" }
    Call 'preparation status' "GET /jobs/$P-job/jobpreparationandreleasetaskstatus OK nothing" { Get-AzBatchJobPreparationAndReleaseTaskStatus @c -Id "$P-job" }
    Call 'new task' "POST /jobs/$P-job/tasks Created nothing" {
        New-AzBatchTask @c -JobId "$P-job" -Id t1 -CommandLine "/bin/bash -c 'echo 1'" -EnvironmentSettings @{ A = '1' } -ResourceFiles (New-AzBatchResourceFile -HttpUrl 'https://example.com/a' -FilePath 'a') `
            -Constraints (New-Object "$ns.PSTaskConstraints" -ArgumentList ([timespan]'01:00:00'), ([timespan]'02:00:00'), 1) -DependsOn ([Microsoft.Azure.Batch.TaskDependencies]::OnId('m1'))
    }
    Call 'new short task' "POST /jobs/$P-job/tasks Created nothing" { New-AzBatchTask @c -JobId "$P-job" -Id t2 -CommandLine '/bin/true' }
    Call '250 tasks at once' "3x POST /jobs/$P-job/addtaskcollection OK nothing" { New-AzBatchTask @c -JobId "$P-job" -Tasks (1..250 | ForEach-Object { New-Object "$ns.PSCloudTask" -ArgumentList "m$_", '/bin/true' }) }
    Call 'task' "GET /jobs/$P-job/tasks/t1 OK PSCloudTask" { Get-AzBatchTask @c -JobId "$P-job" -Id t1 }
    Call 'no such task' "GET /jobs/$P-job/tasks/none NotFound TaskNotFound" { Get-AzBatchTask @c -JobId "$P-job" -Id none }
    # a real pipe
    Call 'tasks of a piped job' "GET /jobs/$P-job OK, GET /jobs/$P-job/tasks?`$filter=startswith(id,'t')&`$select=id,state,commandLine OK PSCloudTask" { Get-AzBatchJob @c -Id "$P-job" | Get-AzBatchTask @c -Filter "startswith(id,'t')" -Select 'id,state,commandLine' }
    Call 'shared: 1100 tasks on two pages or more' "2+x GET /jobs/many/tasks?`$select=id OK text with '1100 tasks, 1100 different'" { $x = @(Get-AzBatchTask @c -JobId many -MaxCount 2000 -Select id); "$($x.Count) tasks, $(@($x.Id | Sort-Object -Unique).Count) different" }
    Call 'change a task' "GET /jobs/$P-job/tasks/t1 OK, PUT /jobs/$P-job/tasks/t1 OK nothing" { $x = Get-AzBatchTask @c -JobId "$P-job" -Id t1; $x.Constraints = New-Object "$ns.PSTaskConstraints" -ArgumentList $null, $null, 3; $x | Set-AzBatchTask @c }
    Call 'task after the change' "GET /jobs/$P-job/tasks/t1 OK PSCloudTask with MaxTaskRetryCount = 3" { Get-AzBatchTask @c -JobId "$P-job" -Id t1 }
    Wait-Here 'all tasks are counted' 120 { (Rest GET "/jobs/$P-job/taskcounts" $Today).taskCounts.active -eq 252 }
    Call 'task counts' "GET /jobs/$P-job/taskcounts OK PSTaskCounts with Active = 252" { Get-AzBatchTaskCount @c -JobId "$P-job" }
    Call 'slot counts' "GET /jobs/$P-job/taskcounts OK PSTaskSlotCounts with Active = 252" { Get-AzBatchTaskSlotCount @c -JobId "$P-job" }
    Call 'new task of a piped job' "GET /jobs/$P-job OK, POST /jobs/$P-job/tasks Created nothing" { (Get-AzBatchJob @c -Id "$P-job") | New-AzBatchTask @c -Id t3 -CommandLine '/bin/true' }
    Call 'subtasks of a task without any' "GET /jobs/$P-job/tasks/t1/subtasksinfo OK nothing" { Get-AzBatchSubtask @c -JobId "$P-job" -TaskId t1 }
    Call 'file of a task that never ran' "HEAD /jobs/$P-job/tasks/t1/files/stdout.txt Conflict error" { Get-AzBatchNodeFile @c -JobId "$P-job" -TaskId t1 -Path stdout.txt }
    Call 'content of a task that never ran' "HEAD /jobs/$P-job/tasks/t1/files/stdout.txt Conflict error" { Get-AzBatchNodeFileContent @c -JobId "$P-job" -TaskId t1 -Path stdout.txt -DestinationPath "$work\none.txt" }
    Call 'remove a file of a task that never ran' "DELETE /jobs/$P-job/tasks/t1/files/stdout.txt Conflict TaskFilesUnavailable" { Remove-AzBatchNodeFile @c -JobId "$P-job" -TaskId t1 -Path stdout.txt -Force }

    # ---- job schedules. The first run is a week away, so there's never a job
    Call 'new job schedule' 'POST /jobschedules Created nothing' {
        $x = New-Object "$ns.PSSchedule"; $x.DoNotRunUntil = $at; $x.RecurrenceInterval = [timespan]'1.00:00:00'
        New-AzBatchJobSchedule @c -Id "$P-sched" -Schedule $x -JobSpecification (New-Object "$ns.PSJobSpecification" -ArgumentList (New-PoolInfo -Own)) -Metadata @{ team = 'track2' }
    }
    Call 'job schedule' "GET /jobschedules/$P-sched OK PSCloudJobSchedule" { Get-AzBatchJobSchedule @c -Id "$P-sched" }
    Call 'job schedules by filter' "GET /jobschedules?`$filter=startswith(id,'$P-')&`$select=id,schedule OK PSCloudJobSchedule" { Get-AzBatchJobSchedule @c -Filter "startswith(id,'$P-')" -Select 'id,schedule' }
    Call 'jobs of a job schedule' "GET /jobschedules/$P-sched OK, GET /jobschedules/$P-sched/jobs OK nothing" { (Get-AzBatchJobSchedule @c -Id "$P-sched") | Get-AzBatchJob @c }
    Call 'change a job schedule' "GET /jobschedules/$P-sched OK, PUT /jobschedules/$P-sched OK nothing" { $x = Get-AzBatchJobSchedule @c -Id "$P-sched"; $x.Schedule.RecurrenceInterval = [timespan]'2.00:00:00'; $x | Set-AzBatchJobSchedule @c }
    Call 'job schedule after the change' "GET /jobschedules/$P-sched OK PSCloudJobSchedule with RecurrenceInterval = 2\.00:00:00" { Get-AzBatchJobSchedule @c -Id "$P-sched" }

    # ---- saves without a change. "keep" has the settings that only today's API version shows, "newer" the one that only the new version shows
    $vm = @{ imageReference = @{ publisher = 'canonical'; offer = 'ubuntu-24_04-lts'; sku = 'server' }; nodeAgentSKUId = 'batch.node.ubuntu 24.04' }
    $bare = @{ vmSize = 'standard_d2ds_v5'; virtualMachineConfiguration = $vm; targetDedicatedNodes = 0; metadata = @(@{ name = 'a'; value = 'b' }) }; $plan = @{ doNotRunUntil = $Later; recurrenceInterval = 'P1D' }
    $keep = { param($tags) if ($tags) { $bare + @{ targetNodeCommunicationMode = 'simplified'; resourceTags = @{ team = 'track2' } } } else { $bare + @{ targetNodeCommunicationMode = 'simplified' } } }
    $newer = $bare + @{ taskSchedulingPolicy = @{ nodeFillType = 'pack'; jobDefaultOrder = 'creationtime' } }
    $job = { param($pool, $life, $token) $m = @{ id = 'm'; commandLine = '/bin/true' }; if ($token) { $m.authenticationTokenSettings = @{ access = @('job') } }; @{ poolInfo = @{ autoPoolSpecification = @{ poolLifetimeOption = $life; pool = $pool } }; jobManagerTask = $m } }
    $is = @{ tags = "resourceTags\.team = 'track2'"; 'communication mode' = "targetNodeCommunicationMode = 'simplified'" }; $isJob = $is + @{ 'token settings' = "authenticationTokenSettings\.access\[0\] = 'job'" }; $isNewer = @{ jobDefaultOrder = "jobDefaultOrder = 'creationtime'" }
    Save-Unchanged 'save a pool' 'pools' $Today $is "GET /pools/$P-keep OK, POST /pools/$P-keep/updateproperties NoContent text with nothing else" { param($tags) (& $keep $tags) + @{ id = "$P-keep" } } { (Get-AzBatchPool @c -Id "$P-keep") | Set-AzBatchPool @c }
    Save-Unchanged 'save a job' 'jobs' $Today $isJob "GET /jobs/$P-keep OK, PUT /jobs/$P-keep OK text with nothing else" { param($tags, $token) (& $job (& $keep $tags) 'job' $token) + @{ id = "$P-keep" } } { (Get-AzBatchJob @c -Id "$P-keep") | Set-AzBatchJob @c }
    Save-Unchanged 'save a job schedule' 'jobschedules' $Today $isJob "GET /jobschedules/$P-keep OK, PUT /jobschedules/$P-keep OK text with nothing else" { param($tags, $token) @{ id = "$P-keep"; schedule = $plan; jobSpecification = (& $job (& $keep $tags) 'jobschedule' $token) } } { (Get-AzBatchJobSchedule @c -Id "$P-keep") | Set-AzBatchJobSchedule @c }
    Save-Unchanged 'save a pool with a newer setting' 'pools' $New $isNewer "GET /pools/$P-newer OK, POST /pools/$P-newer/updateproperties NoContent text with nothing else" { $newer + @{ id = "$P-newer" } } { (Get-AzBatchPool @c -Id "$P-newer") | Set-AzBatchPool @c }
    Save-Unchanged 'save a job with a newer setting' 'jobs' $New $isNewer "GET /jobs/$P-newer OK, PUT /jobs/$P-newer OK text with nothing else" { (& $job $newer 'job') + @{ id = "$P-newer" } } { (Get-AzBatchJob @c -Id "$P-newer") | Set-AzBatchJob @c }
    $orderChange = '^The save (changed nothing else.*|also changed:(\n[^\n]+\.jobDefaultOrder = [^\n]+)+)$'
    Save-Unchanged 'save a job schedule with a newer setting' 'jobschedules' $New $isNewer "GET /jobschedules/$P-newer OK, PUT /jobschedules/$P-newer OK text with $orderChange" { @{ id = "$P-newer"; schedule = $plan; jobSpecification = (& $job $newer 'jobschedule') } } { (Get-AzBatchJobSchedule @c -Id "$P-newer") | Set-AzBatchJobSchedule @c }

    if ($Auth -eq 'key') {        # after a change of the key, nothing works with an object that was read with the other one
        Call 'pool, then the other key (then nothing sent)' "GET /pools/$P-pool OK closed" { $x = Get-AzBatchPool @c -Id "$P-pool"; $ctx.KeyInUse = 'Secondary'; $x | Set-AzBatchPool @c }
        $ctx.KeyInUse = 'Primary'
        Call 'job, then the other key (then nothing sent)' "GET /jobs/$P-job OK closed" { $x = Get-AzBatchJob @c -Id "$P-job"; $ctx.KeyInUse = 'Secondary'; $x | Get-AzBatchTask @c }
        $ctx.KeyInUse = 'Primary'
        Call 'task, then the other key (then nothing sent)' "GET /jobs/$P-job/tasks/t1 OK closed" { $x = Get-AzBatchTask @c -JobId "$P-job" -Id t1; $ctx.KeyInUse = 'Secondary'; $x | Set-AzBatchTask @c }
        $first = $ctx.PrimaryAccountKey; $slot = $ctx.GetType().GetProperty('PrimaryAccountKey'); $slot.SetValue($ctx, [Convert]::ToBase64String([byte[]](1..64)), $null)        # made up, so only the second key can work
        Call 'read with the second key' "GET /jobs/$P-job/tasks/t1?`$select=id,commandLine OK PSCloudTask" { Get-AzBatchTask @c -JobId "$P-job" -Id t1 -Select 'id,commandLine' }
        $slot.SetValue($ctx, $first, $null); $ctx.KeyInUse = 'Primary'
    }
    Call 'stop a task' "POST /jobs/$P-job/tasks/t1/terminate NoContent nothing" { Stop-AzBatchTask @c -JobId "$P-job" -Id t1 }
    Call 'start a task again' "POST /jobs/$P-job/tasks/t1/reactivate NoContent nothing" { Enable-AzBatchTask @c -JobId "$P-job" -Id t1 }
    # a real pipe. With the 31, it reads with the new SDK and deletes with the old one
    Call 'remove a task' "GET /jobs/$P-job/tasks/t2 OK, DELETE /jobs/$P-job/tasks/t2 OK nothing" { Get-AzBatchTask @c -JobId "$P-job" -Id t2 | Remove-AzBatchTask @c -Force }
    Call 'job off' "POST /jobs/$P-job/disable Accepted nothing" { Disable-AzBatchJob @c -Id "$P-job" -DisableJobOption Requeue }
    Wait-Here 'the job is off' 60 { (Rest GET "/jobs/$P-job" $Today).state -eq 'disabled' }
    Call 'job on' "POST /jobs/$P-job/enable Accepted nothing" { Enable-AzBatchJob @c -Id "$P-job" }
    Call 'stop a job' "POST /jobs/$P-job/terminate Accepted nothing" { Stop-AzBatchJob @c -Id "$P-job" }
    Call 'job schedule off' "POST /jobschedules/$P-sched/disable NoContent nothing" { Disable-AzBatchJobSchedule @c -Id "$P-sched" }
    Call 'job schedule on' "POST /jobschedules/$P-sched/enable NoContent nothing" { Enable-AzBatchJobSchedule @c -Id "$P-sched" }
    Call 'stop a job schedule' "POST /jobschedules/$P-sched/terminate Accepted nothing" { Stop-AzBatchJobSchedule @c -Id "$P-sched" }
    Call 'remove a job schedule' "DELETE /jobschedules/$P-sched Accepted nothing" { Remove-AzBatchJobSchedule @c -Id "$P-sched" -Force }
    foreach ($s in 'job', 'auto') { Call "remove job $s" "DELETE /jobs/$P-$s Accepted nothing" { Remove-AzBatchJob @c -Id "$P-$s" -Force } }
    foreach ($s in 'pool', 'disks') { Call "remove pool $s" "DELETE /pools/$P-$s Accepted nothing" { Remove-AzBatchPool @c -Id "$P-$s" -Force } }
    Call 'remove a pool that is not there' "DELETE /pools/$P-none NotFound PoolNotFound" { Remove-AzBatchPool @c -Id "$P-none" -Force }
}

if ($Part -eq 'nodes') {
    $on = @{ BatchContext = $ctx; PoolId = $Pool }; $f = "$work\small.txt"; $big = "$work\big.bin"; $first = "/pools/$Pool/nodes/$Shared"; $files = '/jobs/shared/tasks/main/files'

    if ($Auth -eq 'entra') {        # with a node of its own, so nobody waits for another window: a pool does only one resize at a time. The new command makes the job and its pool; Batch ends both after 3 hours
        Call 'new job with a node' 'POST /jobs Created nothing' { New-AzBatchJob @c -Id "$P-own" -PoolInformation (New-PoolInfo -Own -Nodes 1) -Constraints (New-Object "$ns.PSJobConstraints" -ArgumentList ([timespan]'03:00:00'), 0) }
        Call 'new pool for a resize' 'POST /pools Created nothing' { New-AzBatchPool @c @pool0 -Id "$P-resize" -VirtualMachineConfiguration (New-Vm) }
        Wait-Here 'the pool is steady' 90 { & $steady "$P-resize" }
        Call 'resize to one node' "POST /pools/$P-resize/resize Accepted nothing" { Start-AzBatchPoolResize @c -Id "$P-resize" -TargetDedicatedComputeNodes 1 }
        Call 'stop a resize' "GET /pools/$P-resize OK, POST /pools/$P-resize/stopresize Accepted nothing" { (Get-AzBatchPool @c -Id "$P-resize") | Stop-AzBatchPoolResize @c }

        Wait-Here 'the node of the job is ready' 600 { $script:OwnPool = (Rest GET "/jobs/$P-own" $Today).executionInfo.poolId; $script:Node = @((Rest GET "/pools/$OwnPool/nodes" $Today).value | Where-Object { $_.state -eq 'idle' })[0].id; $script:Node }
        $own = @{ BatchContext = $ctx; PoolId = $OwnPool }; $mine = "/pools/$OwnPool/nodes/$Node"
        # Batch only says it while the pool has a node, and only in today's API version
        Fact 'communication mode of the pool of a new job' { $x = Rest GET "/pools/$OwnPool" $Today; "$(if ($x.targetNodeCommunicationMode -notin 'default', 'simplified' -or $x.currentNodeCommunicationMode -ne 'simplified') { 'NOT AS WE EXPECT: ' })wanted $($x.targetNodeCommunicationMode), now $($x.currentNodeCommunicationMode)" }
        Call 'new user' "POST $mine/users Created nothing" { New-AzBatchComputeNodeUser @own -ComputeNodeId $Node -Name u1 -Password $pw -ExpiryTime $at -IsAdmin }
        Call 'change a user' "PUT $mine/users/u1 OK nothing" { Set-AzBatchComputeNodeUser @own -ComputeNodeId $Node -Name u1 -Password $pw -ExpiryTime $at.AddDays(1) }
        Call 'remove a user' "DELETE $mine/users/u1 OK nothing" { Remove-AzBatchComputeNodeUser @own -ComputeNodeId $Node -Name u1 }
        Call 'remove a user again' "DELETE $mine/users/u1 NotFound NodeUserNotFound" { Remove-AzBatchComputeNodeUser @own -ComputeNodeId $Node -Name u1 }
        Call 'scheduling off' "POST $mine/disablescheduling OK nothing" { Disable-AzBatchComputeNodeScheduling @own -Id $Node }
        Call 'node with scheduling off' "GET ${mine}?`$select=id,schedulingState OK PSComputeNode with SchedulingState\.Disabled" { Get-AzBatchComputeNode @own -Id $Node -Select 'id,schedulingState' }
        Call 'scheduling on' "GET $mine OK, POST $mine/enablescheduling OK nothing" { (Get-AzBatchComputeNode @own -Id $Node) | Enable-AzBatchComputeNodeScheduling @c }
        Call 'log upload' "POST $mine/uploadbatchservicelogs OK text with files: True, folder: True" { $x = Start-AzBatchComputeNodeServiceLogUpload @own -ComputeNodeId $Node -ContainerUrl $env:DAY_LOGS -StartTime $at.AddDays(-9); "files: $($x.NumberOfFilesUploaded -gt 0), folder: $($x.VirtualDirectoryName -like "*$OwnPool*")" }
        Call 'remove a file of a node' "DELETE $mine/files/startup/wd/a.txt OK nothing" { Remove-AzBatchNodeFile @own -ComputeNodeId $Node -Path startup/wd/a.txt -Force }
        Call 'remove a piped file' "HEAD $mine/files/startup/wd/b.txt OK, DELETE $mine/files/startup/wd/b.txt OK nothing" { $script:gone = Get-AzBatchNodeFile @own -ComputeNodeId $Node -Path startup/wd/b.txt; $script:gone | Remove-AzBatchNodeFile @c -Force }
        [IO.File]::WriteAllText($f, 'old')
        Call 'download a file that is gone' "GET $mine/files/startup/wd/b.txt NotFound FileNotFound" { $script:gone | Get-AzBatchNodeFileContent @c -DestinationPath $f }
        Fact 'a failed download leaves the old local file' { $left = [IO.File]::ReadAllText($f) -ceq 'old'; if ($left -eq ($Module -notlike '*\released')) { "$left, as we expect" } else { "NOT AS WE EXPECT: $left" } }
        Call 'files that are left' "GET $mine/files?`$filter=startswith(name,'startup/wd/')&recursive=true OK nothing" { Get-AzBatchNodeFile @own -ComputeNodeId $Node -Filter "startswith(name,'startup/wd/')" -Recursive | ForEach-Object { $_.Path } }
        Call 'restart' "GET $mine OK, POST $mine/reboot Accepted nothing" { (Get-AzBatchComputeNode @own -Id $Node) | Restart-AzBatchComputeNode @c }
    }

    Call 'shared: node' "GET $first OK PSComputeNode" { Get-AzBatchComputeNode @on -Id $Shared }
    Call 'shared: two nodes of the list' "GET /pools/$Pool/nodes OK PSComputeNode" { Get-AzBatchComputeNode @on | Where-Object { $_.Id -in $Shared, $Second } }
    Call 'shared: login' "GET $first OK, GET $first/remoteloginsettings OK PSRemoteLoginSettings" { (Get-AzBatchComputeNode @on -Id $Shared) | Get-AzBatchRemoteLoginSetting @c }
    Call 'shared: extensions' "GET $first/extensions OK PSNodeVMExtension" { Get-AzBatchComputeNodeExtension @on -ComputeNodeId $Shared }
    Call 'shared: one extension' "GET $first/extensions/apphealth OK PSNodeVMExtension with 'apphealth'" { Get-AzBatchComputeNodeExtension @on -ComputeNodeId $Shared -Name apphealth }
    Call 'shared: node counts' "GET /nodecounts?`$filter=(poolId%20eq%20'$Pool') OK text with more: True" { $x = Get-AzBatchPoolNodeCount @on; "the two shared nodes and more: $($x.Dedicated.Total -ge 2)" }
    Call 'shared: finished task' 'GET /jobs/shared/tasks/main OK PSCloudTask with ExitCode = 0' { Get-AzBatchTask @c -JobId shared -Id main }
    Call 'shared: subtasks' 'GET /jobs/shared/tasks/main OK, GET /jobs/shared/tasks/main/subtasksinfo OK PSSubtaskInformation' { (Get-AzBatchTask @c -JobId shared -Id main) | Get-AzBatchSubtask @c }
    Call 'shared: preparation status' 'GET /jobs/shared/jobpreparationandreleasetaskstatus OK PSJobPreparationAndReleaseTaskExecutionInformation' { Get-AzBatchJobPreparationAndReleaseTaskStatus @c -Id shared }
    Call 'shared: files of the task' "GET ${files}?recursive=true OK PSNodeFile" { Get-AzBatchNodeFile @c -JobId shared -TaskId main -Recursive }
    Call 'shared: a file of the task' "HEAD $files/wd/small.txt OK PSNodeFile" { Get-AzBatchNodeFile @c -JobId shared -TaskId main -Path wd/small.txt }
    Call 'shared: files of a piped task' "GET /jobs/shared/tasks/main OK, GET ${files}?recursive=true OK PSNodeFile" { (Get-AzBatchTask @c -JobId shared -Id main) | Get-AzBatchNodeFile @c -Recursive }
    Call 'shared: files of a piped node' "GET $first OK, GET $first/files?`$filter=startswith(name,'startup/')&recursive=true OK PSNodeFile" { (Get-AzBatchComputeNode @on -Id $Shared) | Get-AzBatchNodeFile @c -Filter "startswith(name,'startup/')" -Recursive }
    Call 'shared: every file of the node' "GET $first/files?recursive=true OK text with more than 10: True" { "more than 10: $(@(Get-AzBatchNodeFile @on -ComputeNodeId $Shared -Recursive).Count -gt 10)" }
    Call 'shared: download a file' "HEAD $files/wd/small.txt OK, GET $files/wd/small.txt OK text with ^\[0\] = 'hello\n'`$" { Get-AzBatchNodeFileContent @c -JobId shared -TaskId main -Path wd/small.txt -DestinationPath $f; [IO.File]::ReadAllText($f) }
    Call 'shared: a few bytes of a file' "HEAD $first/files/$Dir/wd/small.txt OK, GET $first/files/$Dir/wd/small.txt?ocp-range=bytes=1-3 OK text with ^\[0\] = 'ell'`$" { $x = New-Object IO.MemoryStream; Get-AzBatchNodeFileContent @on -ComputeNodeId $Shared -Path "$Dir/wd/small.txt" -DestinationStream $x -ByteRangeStart 1 -ByteRangeEnd 3; [Text.Encoding]::ASCII.GetString($x.ToArray()) }
    Call 'shared: download 80 MB' "HEAD $files/wd/big.bin OK, GET $files/wd/big.bin OK text with as on the node: True" { (Get-AzBatchNodeFile @c -JobId shared -TaskId main -Path wd/big.bin) | Get-AzBatchNodeFileContent @c -DestinationPath $big; "as on the node: $((Get-FileHash $big).Hash -eq $Sha)" }
    Call 'shared: no such file' "HEAD $files/wd/none.txt NotFound error" { Get-AzBatchNodeFileContent @c -JobId shared -TaskId main -Path wd/none.txt -DestinationPath $f }

    if ($Auth -eq 'entra') {
        Call 'remove the pool of the resize' "DELETE /pools/$P-resize Accepted nothing" { Remove-AzBatchPool @c -Id "$P-resize" -Force }
        Wait-Here 'the node is back' 420 { (Rest GET "/pools/$OwnPool/nodes/$Node" $Today).state -eq 'idle' }
        Call 'reset' "POST $mine/reimage Accepted nothing" { Reset-AzBatchComputeNode @own -Id $Node }
        Call 'remove a node' "POST /pools/$OwnPool/removenodes Accepted nothing" { Remove-AzBatchComputeNode @own -Ids $Node -Force }        # nobody waits until it's gone: 3 to 5 minutes
        Call 'remove the job and its pool' "DELETE /jobs/$P-own Accepted nothing" { Remove-AzBatchJob @c -Id "$P-own" -Force }
    }
}
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
# What this window really was, not what it was asked to be. compare.ps1 checks it against the name of the file. The DLLs say which module, SDK and state.
$dlls = @(try { Get-Loaded } catch { "WRONG: $($_.Exception.Message)" }); $signIn = if ($ctx.PrimaryAccountKey) { 'key' } else { 'entra' }
Save-Text $Out (ConvertTo-Json -InputObject ([pscustomobject]@{ Part = $Part; PowerShell = "$($PSVersionTable.PSVersion)"; Auth = $signIn; Dlls = $dlls; Facts = $Facts; Calls = @($Calls) }) -Depth 6)
Remove-Item "$Out.partial"
