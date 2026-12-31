# Cases for the 50 commands that move to the new SDK. branches.psd1 says which of them a branch has moved.
# Key failures of moved commands, by SDK version: both = 5.1 and 7, desktop = 5.1 only. All other cells, including tokens, must pass.
# 1.0.1 (our own build) and 1.1.1 have both signing fixes, so with them every moved command must pass.
$keyFailures = @'
Command,1.0.0,1.0.1,1.1.0,1.1.1
Disable-AzBatchAutoScale,both,ok,ok,ok
Stop-AzBatchPoolResize,both,ok,ok,ok
Enable-AzBatchComputeNodeScheduling,both,ok,ok,ok
Disable-AzBatchComputeNodeScheduling,both,ok,ok,ok
Restart-AzBatchComputeNode,both,ok,ok,ok
Reset-AzBatchComputeNode,both,ok,ok,ok
Enable-AzBatchJob,both,ok,ok,ok
Stop-AzBatchJob,both,ok,ok,ok
Enable-AzBatchJobSchedule,both,ok,ok,ok
Disable-AzBatchJobSchedule,both,ok,ok,ok
Stop-AzBatchJobSchedule,both,ok,ok,ok
Enable-AzBatchTask,both,ok,ok,ok
Stop-AzBatchTask,both,ok,ok,ok
Remove-AzBatchPool,desktop,ok,desktop,ok
Remove-AzBatchComputeNodeUser,desktop,ok,desktop,ok
Remove-AzBatchJob,desktop,ok,desktop,ok
Remove-AzBatchJobSchedule,desktop,ok,desktop,ok
Remove-AzBatchTask,desktop,ok,desktop,ok
Remove-AzBatchNodeFile,desktop,ok,desktop,ok
'@ | ConvertFrom-Csv

# Entirely synthetic account, key and token. No environment variables, sign-in or account lookup.
$fakeAccount = 'madeupbatch'
$fakeKey = [byte[]](1..64)
$fakeToken = 'made-up-batch-token'
$requestId = '00000000-0000-0000-0000-000000000123'
$fileText = "Hello from the task`n"
$previousText = 'keep this copy'
$largeSize = 70MB

function Get-Phases($Case, [bool]$RetryDownloads) {
    'normal'
    'denied'
    if ($RetryDownloads -and $Case.Command -eq 'Get-AzBatchNodeFileContent') { 'retry-file'; 'retry-stream' }
}

function Test-LargeDownload($Case, [string]$Phase) {
    $Case.Id -eq 'Get-AzBatchNodeFileContent.node' -and $Phase -like 'retry-*'
}

function New-PoolInfo {
    $info = New-Object Microsoft.Azure.Commands.Batch.Models.PSPoolInformation
    $info.PoolId = 'pool1'
    $info
}

function New-FakePassword {
    $value = New-Object Security.SecureString
    'fake'.ToCharArray() | ForEach-Object { $value.AppendChar($_) }
    $value
}

# The path is escaped, the query is decoded. -Before is the request that comes first: the ID of a case for the extra GET or
# HEAD made by a save or download, or a case of its own for the first page of a list. The server fills in {port}.
# Inputs are factories: a save freezes its object, so never reuse one for the error case.
function New-Case {
    param(
        [string]$Command, [scriptblock]$Parameters, [string]$Request, [int]$Status = 200,
        [string]$Body, [string]$Answer, [string]$Type, [hashtable]$Fields, $Before,
        [switch]$OldApi, [string]$Range, [string]$Variant
    )
    $method, $target = $Request -split ' ', 2
    $path, $query = $target -split '\?', 2
    $old = $Command -notin $Moved
    [pscustomobject]@{
        Id = "$Command$Variant"; Command = $Command; Old = $old; Parameters = $Parameters
        Method = $method; Path = $path; Query = $query; Body = $Body; Range = $Range
        Api = $(if ($old -or $OldApi) { '2024-07-01.20.0' } else { '2025-06-01' })
        Before = $Before; Status = $Status; Answer = $Answer; Type = $Type; Fields = $Fields
    }
}

# $Moved: the commands on the new SDK. All others send what the released module sends.
function Get-BatchCases([string[]]$Moved) {
    # Representative requests and responses from Batch.Test's request tests.
    New-Case Get-AzBatchSupportedImage { @{} } 'GET /supportedimages' `
        -Answer '{"value":[{"imageReference":{"publisher":"canonical","offer":"ubuntu-24_04-lts","sku":"server","version":"latest"},"nodeAgentSKUId":"batch.node.ubuntu 24.04","osType":"linux","verificationType":"verified"}]}' `
        -Type PSImageInformation -Fields @{ 'ImageReference.Sku' = 'server'; NodeAgentSkuId = 'batch.node.ubuntu 24.04' }
    New-Case Get-AzBatchPoolNodeCount { @{ PoolId = 'pool1' } } 'GET /nodecounts?$filter=(poolId eq ''pool1'')' `
        -Answer '{"value":[{"poolId":"pool1","dedicated":{"idle":3},"lowPriority":{"running":2}}]}' `
        -Type PSPoolNodeCounts -Fields @{ PoolId = 'pool1'; 'Dedicated.Idle' = 3; 'LowPriority.Running' = 2 }
    New-Case New-AzBatchPool {
        $image = New-Object Microsoft.Azure.Commands.Batch.Models.PSImageReference 'ubuntu-24_04-lts','canonical','server','latest'
        $vm = New-Object Microsoft.Azure.Commands.Batch.Models.PSVirtualMachineConfiguration $image,'batch.node.ubuntu 24.04'
        @{ Id = 'pool1'; VirtualMachineSize = 'standard_d2s_v3'; VirtualMachineConfiguration = $vm; TargetDedicatedComputeNodes = 3 }
    } 'POST /pools' 201 -Body '{
        "id":"pool1","vmSize":"standard_d2s_v3","targetDedicatedNodes":3,"enableInterNodeCommunication":false,
        "virtualMachineConfiguration":{"imageReference":{"publisher":"canonical","offer":"ubuntu-24_04-lts","sku":"server","version":"latest"},"nodeAgentSKUId":"batch.node.ubuntu 24.04"}
    }'
    New-Case Start-AzBatchPoolResize { @{ Id = 'pool1'; TargetDedicatedComputeNodes = 2 } } 'POST /pools/pool1/resize' 202 `
        -Body '{"targetDedicatedNodes":2}'
    New-Case Enable-AzBatchAutoScale { @{ Id = 'pool1'; AutoScaleFormula = '$TargetDedicatedNodes=2;' } } 'POST /pools/pool1/enableautoscale' `
        -Body '{"autoScaleFormula":"$TargetDedicatedNodes=2;"}'
    New-Case Test-AzBatchAutoScale { @{ Id = 'pool1'; AutoScaleFormula = '$TargetDedicatedNodes=2;' } } 'POST /pools/pool1/evaluateautoscale' `
        -Body '{"autoScaleFormula":"$TargetDedicatedNodes=2;"}' -Answer '{"timestamp":"2026-11-30T08:00:00Z","results":"$TargetDedicatedNodes=2;"}' `
        -Type PSAutoScaleRun -Fields @{ Results = '$TargetDedicatedNodes=2;'; 'Timestamp.Kind' = 'Utc' }

    New-Case New-AzBatchJob { @{ Id = 'job1'; PoolInformation = New-PoolInfo } } 'POST /jobs' 201 `
        -Body '{"id":"job1","priority":0,"poolInfo":{"poolId":"pool1"},"usesTaskDependencies":false}'
    New-Case New-AzBatchJobSchedule {
        $spec = New-Object Microsoft.Azure.Commands.Batch.Models.PSJobSpecification
        $spec.PoolInformation = New-PoolInfo
        $schedule = New-Object Microsoft.Azure.Commands.Batch.Models.PSSchedule
        $schedule.RecurrenceInterval = [TimeSpan]::FromHours(1)
        @{ Id = 'schedule1'; Schedule = $schedule; JobSpecification = $spec }
    } 'POST /jobschedules' 201 -Body '{"id":"schedule1","schedule":{"recurrenceInterval":"PT1H"},"jobSpecification":{"poolInfo":{"poolId":"pool1"}}}'
    New-Case Disable-AzBatchJob { @{ Id = 'job1'; DisableJobOption = 'Terminate' } } 'POST /jobs/job1/disable' 202 `
        -Body '{"disableTasks":"terminate"}'
    New-Case Get-AzBatchJobPreparationAndReleaseTaskStatus { @{ Id = 'job1' } } 'GET /jobs/job1/jobpreparationandreleasetaskstatus' `
        -Answer '{"value":[{"poolId":"pool1","nodeId":"node1","jobPreparationTaskExecutionInfo":{"state":"completed","exitCode":0,"retryCount":2}}]}' `
        -Type PSJobPreparationAndReleaseTaskExecutionInformation -Fields @{ ComputeNodeId = 'node1'; 'JobPreparationTaskExecutionInformation.RetryCount' = 2 }

    New-Case New-AzBatchTask { @{ JobId = 'job1'; Id = 'task1'; CommandLine = 'cmd /c echo hello' } } 'POST /jobs/job1/tasks' 201 `
        -Body '{"id":"task1","commandLine":"cmd /c echo hello"}'
    New-Case Get-AzBatchTask { @{ JobId = 'job1'; Id = 'task1' } } 'GET /jobs/job1/tasks/task1' -OldApi `
        -Answer '{"id":"task1","commandLine":"run.sh","authenticationTokenSettings":{"access":["job"]},"constraints":{"maxWallClockTime":"PT1H","retentionTime":"P7D","maxTaskRetryCount":3}}' `
        -Type PSCloudTask -Fields @{ Id = 'task1'; CommandLine = 'run.sh'; 'AuthenticationTokenSettings.Access' = 'Job' }
    New-Case Set-AzBatchTask {
        $task = Get-AzBatchTask -BatchContext $ctx -JobId job1 -Id task1
        $task.Constraints = New-Object Microsoft.Azure.Commands.Batch.Models.PSTaskConstraints ([TimeSpan]::FromHours(2)),([TimeSpan]::FromDays(1)),5
        @{ Task = $task }
    } 'PUT /jobs/job1/tasks/task1' -Before Get-AzBatchTask -Body '{"constraints":{"maxWallClockTime":"PT2H","retentionTime":"P1D","maxTaskRetryCount":5}}'
    New-Case Get-AzBatchSubtask { @{ JobId = 'job1'; TaskId = 'task1' } } 'GET /jobs/job1/tasks/task1/subtasksinfo' `
        -Answer '{"value":[{"id":3,"state":"preparing"}]}' -Type PSSubtaskInformation -Fields @{ Id = 3; State = 'Preparing' }
    $counts = '{"taskCounts":{"active":1,"running":2,"completed":7,"succeeded":4,"failed":3},"taskSlotCounts":{"active":10,"running":20,"completed":70,"succeeded":40,"failed":30}}'
    New-Case Get-AzBatchTaskCount { @{ JobId = 'job1' } } 'GET /jobs/job1/taskcounts' -Answer $counts `
        -Type PSTaskCounts -Fields @{ Active = 1; Running = 2; Completed = 7; Succeeded = 4; Failed = 3 }
    New-Case Get-AzBatchTaskSlotCount { @{ JobId = 'job1' } } 'GET /jobs/job1/taskcounts' -Answer $counts `
        -Type PSTaskSlotCounts -Fields @{ Active = 10; Running = 20; Completed = 70; Succeeded = 40; Failed = 30 }

    New-Case Get-AzBatchComputeNode { @{ PoolId = 'pool1'; Id = 'node1' } } 'GET /pools/pool1/nodes/node1' `
        -Answer '{"id":"node1","state":"idle","ipAddress":"203.0.113.10"}' -Type PSComputeNode -Fields @{ Id = 'node1'; State = 'Idle'; IPAddress = '203.0.113.10' }
    New-Case Remove-AzBatchComputeNode { @{ PoolId = 'pool1'; Ids = 'node1'; Force = $true } } 'POST /pools/pool1/removenodes' 202 `
        -Body '{"nodeList":["node1"]}'
    New-Case Get-AzBatchComputeNodeExtension {
        @{ PoolId = 'pool1'; ComputeNodeId = 'node1'; Name = 'script'; Select = 'provisioningState,vmExtension' }
    } 'GET /pools/pool1/nodes/node1/extensions/script?$select=provisioningState,vmExtension' `
        -Answer '{"provisioningState":"Succeeded","vmExtension":{"name":"script","publisher":"Microsoft.Azure.Extensions","type":"CustomScript","typeHandlerVersion":"2.1","autoUpgradeMinorVersion":true}}' `
        -Type PSNodeVMExtension -Fields @{ ProvisioningState = 'Succeeded'; 'VmExtension.Name' = 'script'; 'VmExtension.Type' = 'CustomScript' }
    New-Case Get-AzBatchRemoteLoginSetting { @{ PoolId = 'pool1'; ComputeNodeId = 'node1' } } 'GET /pools/pool1/nodes/node1/remoteloginsettings' `
        -Answer '{"remoteLoginIPAddress":"203.0.113.10","remoteLoginPort":50000}' -Type PSRemoteLoginSettings -Fields @{ IPAddress = '203.0.113.10'; Port = 50000 }
    $time = if ('Start-AzBatchComputeNodeServiceLogUpload' -in $Moved) { '2026-11-30T08:00:00.0000000Z' } else { '2026-11-30T08:00:00Z' }
    New-Case Start-AzBatchComputeNodeServiceLogUpload {
        @{ PoolId = 'pool1'; ComputeNodeId = 'node1'; ContainerUrl = 'https://example.invalid/logs'; StartTime = [datetime]::new(2026,11,30,8,0,0,[DateTimeKind]::Utc) }
    } 'POST /pools/pool1/nodes/node1/uploadbatchservicelogs' -Body ('{"containerUrl":"https://example.invalid/logs","startTime":"' + $time + '"}') `
        -Answer '{"virtualDirectoryName":"pool1/node1/1","numberOfFilesUploaded":3}' -Type PSStartComputeNodeServiceLogUploadResult `
        -Fields @{ VirtualDirectoryName = 'pool1/node1/1'; NumberOfFilesUploaded = 3 }
    New-Case New-AzBatchComputeNodeUser {
        @{ PoolId = 'pool1'; ComputeNodeId = 'node1'; Name = 'user1'; Password = New-FakePassword }
    } 'POST /pools/pool1/nodes/node1/users' 201 -Body '{"name":"user1","isAdmin":false,"password":"fake"}'
    New-Case Set-AzBatchComputeNodeUser {
        @{ PoolId = 'pool1'; ComputeNodeId = 'node1'; Name = 'user1'; Password = New-FakePassword }
    } 'PUT /pools/pool1/nodes/node1/users/user1' -Body '{"password":"fake"}'

    New-Case Get-AzBatchNodeFile { @{ JobId = 'job1'; TaskId = 'task1'; Path = 'wd/stdout.txt' } } 'HEAD /jobs/job1/tasks/task1/files/wd%2Fstdout.txt' `
        -Type PSNodeFile -Fields @{ Path = 'wd/stdout.txt'; IsDirectory = $false; 'Properties.ContentLength' = 20; 'Properties.FileMode' = '0100644' }
    New-Case Get-AzBatchNodeFileContent {
        @{ JobId = 'job1'; TaskId = 'task1'; Path = 'wd/stdout.txt'; DestinationPath = $destination; ByteRangeStart = 0; ByteRangeEnd = 19 }
    } 'GET /jobs/job1/tasks/task1/files/wd%2Fstdout.txt' -Before Get-AzBatchNodeFile -Range 'bytes=0-19' -Answer $fileText
    # The normal case reads a range. Both retry cases request the entire node file.
    New-Case Get-AzBatchNodeFile {
        @{ PoolId = 'pool1'; ComputeNodeId = 'node1'; Path = 'startup/stdout.txt' }
    } 'HEAD /pools/pool1/nodes/node1/files/startup%2Fstdout.txt' -Variant '.node' `
        -Type PSNodeFile -Fields @{ Path = 'startup/stdout.txt'; IsDirectory = $false; 'Properties.ContentLength' = $largeSize }
    New-Case Get-AzBatchNodeFileContent {
        @{ PoolId = 'pool1'; ComputeNodeId = 'node1'; Path = 'startup/stdout.txt'; DestinationPath = $destination; ByteRangeStart = 0; ByteRangeEnd = 19 }
    } 'GET /pools/pool1/nodes/node1/files/startup%2Fstdout.txt' -Variant '.node' -Before 'Get-AzBatchNodeFile.node' -Range 'bytes=0-19' -Answer $fileText

    # Without optional settings these 13 POSTs have no body. The node-file DELETE has two routes.
    New-Case Disable-AzBatchAutoScale { @{ Id = 'pool1' } } 'POST /pools/pool1/disableautoscale'
    New-Case Stop-AzBatchPoolResize { @{ Id = 'pool1' } } 'POST /pools/pool1/stopresize' 202
    New-Case Enable-AzBatchComputeNodeScheduling { @{ PoolId = 'pool1'; Id = 'node1' } } 'POST /pools/pool1/nodes/node1/enablescheduling'
    New-Case Disable-AzBatchComputeNodeScheduling { @{ PoolId = 'pool1'; Id = 'node1' } } 'POST /pools/pool1/nodes/node1/disablescheduling'
    New-Case Restart-AzBatchComputeNode { @{ PoolId = 'pool1'; Id = 'node1' } } 'POST /pools/pool1/nodes/node1/reboot' 202
    New-Case Reset-AzBatchComputeNode { @{ PoolId = 'pool1'; Id = 'node1' } } 'POST /pools/pool1/nodes/node1/reimage' 202
    New-Case Enable-AzBatchJob { @{ Id = 'job1' } } 'POST /jobs/job1/enable' 202
    New-Case Stop-AzBatchJob { @{ Id = 'job1' } } 'POST /jobs/job1/terminate' 202
    New-Case Enable-AzBatchJobSchedule { @{ Id = 'schedule1' } } 'POST /jobschedules/schedule1/enable' 204
    New-Case Disable-AzBatchJobSchedule { @{ Id = 'schedule1' } } 'POST /jobschedules/schedule1/disable' 204
    New-Case Stop-AzBatchJobSchedule { @{ Id = 'schedule1' } } 'POST /jobschedules/schedule1/terminate' 202
    New-Case Enable-AzBatchTask { @{ JobId = 'job1'; Id = 'task1' } } 'POST /jobs/job1/tasks/task1/reactivate' 204
    New-Case Stop-AzBatchTask { @{ JobId = 'job1'; Id = 'task1' } } 'POST /jobs/job1/tasks/task1/terminate' 204
    New-Case Remove-AzBatchPool { @{ Id = 'pool1'; Force = $true } } 'DELETE /pools/pool1' 202
    New-Case Remove-AzBatchComputeNodeUser { @{ PoolId = 'pool1'; ComputeNodeId = 'node1'; Name = 'user1' } } 'DELETE /pools/pool1/nodes/node1/users/user1'
    New-Case Remove-AzBatchJob { @{ Id = 'job1'; Force = $true } } 'DELETE /jobs/job1' 202
    New-Case Remove-AzBatchJobSchedule { @{ Id = 'schedule1'; Force = $true } } 'DELETE /jobschedules/schedule1' 202
    New-Case Remove-AzBatchTask { @{ JobId = 'job1'; Id = 'task1'; Force = $true } } 'DELETE /jobs/job1/tasks/task1'
    New-Case Remove-AzBatchNodeFile {
        @{ JobId = 'job1'; TaskId = 'task1'; Path = 'wd/stdout.txt'; Force = $true }
    } 'DELETE /jobs/job1/tasks/task1/files/wd%2Fstdout.txt?recursive=false'
    New-Case Remove-AzBatchNodeFile {
        @{ PoolId = 'pool1'; ComputeNodeId = 'node1'; Path = 'startup/stdout.txt'; Recursive = $true; Force = $true }
    } 'DELETE /pools/pool1/nodes/node1/files/startup%2Fstdout.txt?recursive=true' -Variant '.node'

    # The last six commands and Get-AzBatchTask retain the earlier API on the new SDK.
    New-Case Get-AzBatchPool { @{ Id = 'pool1'; Select = 'id,metadata' } } 'GET /pools/pool1?$select=id,metadata' -OldApi `
        -Answer '{"id":"pool1","metadata":[{"name":"label","value":"before"}]}' -Type PSCloudPool -Fields @{ Id = 'pool1'; 'Metadata.label' = 'before' }
    # A list in two pages. The service makes the second address, so only there the SDK signs a query that it didn't write.
    # The first page is empty, so that a refused second page gives an error and no output, like every other case.
    $firstPage = New-Case Get-AzBatchPool { @{} } 'GET /pools' -OldApi `
        -Answer '{"value":[],"odata.nextLink":"https://127.0.0.1:{port}/pools?$skiptoken=WATV2%3A1%2140%21YWJj%2Bdef%2F%3D%3D&api-version=2024-07-01.20.0"}'
    New-Case Get-AzBatchPool { @{} } 'GET /pools?$skiptoken=WATV2:1!40!YWJj+def/==' -OldApi -Variant '.list' -Before $firstPage `
        -Answer '{"value":[{"id":"pool2","state":"active"}]}' -Type PSCloudPool -Fields @{ Id = 'pool2'; State = 'Active' }
    New-Case Set-AzBatchPool {
        $pool = Get-AzBatchPool -BatchContext $ctx -Id pool1 -Select 'id,metadata'
        $pool.Metadata['label'] = 'after'
        @{ Pool = $pool }
    } 'POST /pools/pool1/updateproperties' 204 -OldApi -Before Get-AzBatchPool `
        -Body '{"certificateReferences":[],"applicationPackageReferences":[],"metadata":[{"name":"label","value":"after"}]}'
    New-Case Get-AzBatchJob { @{ Id = 'job1'; Select = 'id,poolInfo,priority' } } 'GET /jobs/job1?$select=id,poolInfo,priority' -OldApi `
        -Answer '{"id":"job1","priority":1,"poolInfo":{"poolId":"pool1"}}' -Type PSCloudJob -Fields @{ Id = 'job1'; Priority = 1; 'PoolInformation.PoolId' = 'pool1' }
    New-Case Set-AzBatchJob {
        $job = Get-AzBatchJob -BatchContext $ctx -Id job1 -Select 'id,poolInfo,priority'
        $job.Priority = 200
        @{ Job = $job }
    } 'PUT /jobs/job1' -OldApi -Before Get-AzBatchJob -Body '{"priority":200,"poolInfo":{"poolId":"pool1"}}'
    New-Case Get-AzBatchJobSchedule {
        @{ Id = 'schedule1'; Select = 'id,schedule,jobSpecification' }
    } 'GET /jobschedules/schedule1?$select=id,schedule,jobSpecification' -OldApi `
        -Answer '{"id":"schedule1","schedule":{"recurrenceInterval":"P1D"},"jobSpecification":{"poolInfo":{"poolId":"pool1"}}}' `
        -Type PSCloudJobSchedule -Fields @{ Id = 'schedule1'; 'Schedule.RecurrenceInterval.TotalHours' = 24; 'JobSpecification.PoolInformation.PoolId' = 'pool1' }
    New-Case Set-AzBatchJobSchedule {
        $schedule = Get-AzBatchJobSchedule -BatchContext $ctx -Id schedule1 -Select 'id,schedule,jobSpecification'
        $schedule.Schedule.RecurrenceInterval = [TimeSpan]::FromHours(12)
        @{ JobSchedule = $schedule }
    } 'PUT /jobschedules/schedule1' -OldApi -Before Get-AzBatchJobSchedule `
        -Body '{"schedule":{"recurrenceInterval":"PT12H"},"jobSpecification":{"poolInfo":{"poolId":"pool1"}}}'
}
