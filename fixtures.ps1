# Route by HTTP requests, not by the client's test names or expectations.
function Reply([int]$Status, $Data, [string]$Code) {
    $reason = ([Net.HttpStatusCode]$Status).ToString() -creplace '(?<!^)([A-Z][a-z])', ' $1'
    $replyId = [guid]::NewGuid()
    $headers = @("HTTP/1.1 $Status $reason", "request-id: $replyId", 'DataServiceVersion: 3.0', 'Connection: close')
    if ($request.Headers['return-client-request-id'] -eq 'true') { $headers += "client-request-id: $($request.Headers['client-request-id'])" }
    if ($Code) { $Data = @{ code = $Code; message = @{ lang = 'en-US'; value = "Offline $Code." } } }
    $bytes = [byte[]]::new(0)
    if ($request.Method -eq 'HEAD') {
        if (!$Code) {
            $headers += 'ocp-creation-time: Mon, 30 Nov 2026 07:00:00 GMT', 'Last-Modified: Mon, 30 Nov 2026 08:00:00 GMT',
                'ocp-batch-file-isdirectory: False', 'ocp-batch-file-mode: 0100644', 'Content-Type: text/plain',
                "ocp-batch-file-url: $([uri]::EscapeDataString("https://127.0.0.1:$port$path"))"
        }
        $headers += "Content-Length: $(if ($Code) { 0 } elseif ($path -like '*/big.bin') { $big.Length } else { 6 })"
    } elseif ($Status -ne 204) {
        if ($Data -is [byte[]]) { $bytes = $Data; $headers += 'Content-Type: application/octet-stream' }
        elseif ($Data) {
            if ($Data -isnot [string]) { $Data = ConvertTo-Json $Data -Depth 24 -Compress }
            $bytes = [Text.Encoding]::UTF8.GetBytes($Data)
            $headers += 'Content-Type: application/json;odata=minimalmetadata; charset=utf-8'
        }
        $headers += "Content-Length: $($bytes.Length)"
    }
    # Use the SDK's wire user agent, independently of the debug headers used by the client.
    if ($request.Headers['client-request-id']) {
        $ua = $request.Headers['user-agent']
        $sdk = if ($ua -like '*azsdk-net-Compute.Batch/*') { 'new' } elseif ($ua -like '*Microsoft.Azure.Batch.Protocol.BatchServiceClient/*') { 'old' } else { throw 'Unknown SDK' }
        if ($request.Headers.ContainsKey('x-ms-client-request-id') -and !$request.Headers['x-ms-client-request-id']) { throw 'Empty x-ms-client-request-id' }
        $target = ($request.First -split ' ')[1]
        if ($request.Headers['ocp-range']) { $target += "&ocp-range=$($request.Headers['ocp-range'])" }
        $wire.Add("$actual $sdk SDK, $($request.Method) $([uri]::UnescapeDataString($target)) -> $([Net.HttpStatusCode]$Status)")
    }
    [IO.File]::AppendAllText("$out\wire.txt", "$mode $($request.First) $actual -> $Status $Code client=$($request.Headers['client-request-id']) service=$replyId`n")
    Send-Text $stream (($headers -join "`r`n") + "`r`n`r`n")
    if ($bytes.Length) { $stream.Write($bytes, 0, $bytes.Length) }
}

function Respond {
    $path = [uri]::UnescapeDataString($request.Path); $method = $request.Method; $route = "$method $path"
    $body = if ($request.Body) { $request.Body | ConvertFrom-Json -AsHashtable }
    $filter = $request.Query['$filter']
    if ($filter -like 'noSuchName*') { Reply 400 -Code InvalidQueryParameterValue; return }
    if ($route -eq 'GET /supportedimages') { Reply 200 $cases['Get-AzBatchSupportedImage']; return }
    if ($path -match '/nodes/tvmps_0+') { Reply 404 -Code NodeNotFound; return }
    if ($path -match '^/pools/[^/]+-none') { Reply 404 -Code PoolNotFound; return }
    if ($path -match '^/jobs/[^/]+/tasks/none$') { Reply 404 -Code TaskNotFound; return }
    if ($path -match '/files/') {
        if ($path -match '/tasks/t1/') { Reply 409 -Code TaskFilesUnavailable }
        elseif ($path -like '*/none.txt' -or $route -like 'GET */b.txt') { Reply 404 -Code FileNotFound }
        elseif ($method -in 'HEAD','DELETE') { Reply 200 }
        elseif ($path -like '*/big.sha.txt') { Reply 200 ([Text.Encoding]::ASCII.GetBytes("$($env:FILE_HASH.ToLowerInvariant())  big.bin`n")) }
        elseif ($path -like '*/big.bin') { Reply 200 $big }
        elseif ($request.Headers['ocp-range'] -eq 'bytes=1-3') { Reply 200 ([Text.Encoding]::ASCII.GetBytes('ell')) }
        else { Reply 200 ([Text.Encoding]::ASCII.GetBytes("hello`n")) }
        return
    }
    if ($path -like '*/files') {
        $files = @(if ($path -match '/shared') { foreach ($i in 1..12) { @{ name = "startup/file$i"; isDirectory = $false; properties = @{ contentLength = 6; lastModified = '2026-11-30T08:00:00Z' } } } })
        Reply 200 @{ value = $files }; return
    }
    if ($route -eq 'GET /nodecounts') {
        $id = ($filter -split "'")[1]; $n = if ($id -eq 'shared_1') { 2 } else { 0 }
        Reply 200 @{ value = @(@{ poolId = $id; dedicated = @{ idle = $n; total = $n }; lowPriority = @{ total = 0 } }) }; return
    }
    if ($route -eq 'GET /jobs/many/tasks') {
        $page = if ($request.Query['$skiptoken']) { 1000..1099 } else { 0..999 }
        $data = @{ value = $items['many'][$page] }
        if ($page[0] -eq 0) { $data['odata.nextLink'] = "https://127.0.0.1:$port$path`?`$skiptoken=page2&api-version=2024-07-01.20.0" }
        Reply 200 $data; return
    }
    if ($route -like 'POST */addtaskcollection') {
        if ($path -eq '/jobs/many/addtaskcollection') { $items['many'] += @(foreach ($t in $body.value) { @{ id = $t.id } }) }
        Reply 200 @{ value = @(foreach ($t in $body.value) { @{ taskId = $t.id; status = 'success' } }) }; return
    }
    if ($route -like 'GET */taskcounts') { Reply 200 ($cases['Get-AzBatchTaskCount'] -replace '"active":\d+', '"active":252'); return }
    if ($route -eq 'GET /jobs/shared/tasks/main') { Reply 200 @{ id = 'main'; commandLine = '/bin/true'; executionInfo = @{ exitCode = 0 } }; return }
    if ($path -like '*/subtasksinfo') { if ($path -like '/jobs/shared/*') { Reply 200 $cases['Get-AzBatchSubtask'] } else { Reply 200 @{ value = @() } }; return }
    if ($path -like '*/jobpreparationandreleasetaskstatus') { if ($path -like '/jobs/shared/*') { Reply 200 $cases['Get-AzBatchJobPreparationAndReleaseTaskStatus'] } else { Reply 200 @{ value = @() } }; return }
    if ($path -like '*/remoteloginsettings') { Reply 200 $cases['Get-AzBatchRemoteLoginSetting']; return }
    if ($path -like '*/extensions*') {
        $ext = $cases['Get-AzBatchComputeNodeExtension'].Replace('script','apphealth')
        if ($path -like '*/extensions') { $ext = '{"value":[' + $ext + ']}' }
        Reply 200 $ext; return
    }
    if ($path -match '^/pools/([^/]+)/nodes(?:/([^/]+))?(?:/(.+))?$') {
        $pool, $node, $action = $Matches[1,2,3]
        if (!$node) {
            $nodes = @(if ($pool -notlike '*-pool') { @{ id = 'nodeA'; state = 'idle' }; if ($pool -eq 'shared_1') { @{ id = 'nodeB'; state = 'idle' } } })
            Reply 200 @{ value = $nodes }
        } elseif (!$action) { Reply 200 @{ id = $node; state = 'idle'; schedulingState = 'disabled' } }
        elseif ($action -eq 'uploadbatchservicelogs') { Reply 200 @{ virtualDirectoryName = "$pool/$node/1"; numberOfFilesUploaded = 3 } }
        elseif ($action -eq 'users') { Reply 201 }
        elseif ($method -eq 'DELETE' -and $items[$path]) { Reply 404 -Code NodeUserNotFound }
        elseif ($action -in 'reboot','reimage') { Reply 202 }
        else { if ($method -eq 'DELETE') { $items[$path] = $true }; Reply 200 }
        return
    }
    if ($path -match '^/(?:pools|jobs|jobschedules|jobs/[^/]+/tasks)$') {
        if ($method -eq 'POST') {
            $key = "$path/$($body.id)"
            if ($items[$key]) { Reply 409 -Code PoolExists; return }
            if ($path -eq '/pools') { $body.allocationState = 'steady'; $body.targetNodeCommunicationMode = 'simplified' }
            # GET /pools uses the 2024 representation even when the POST used 2025.
            if ($key -like '*-disks') {
                $disk = $body.virtualMachineConfiguration.dataDisks[0]
                if ($request.Query['api-version'] -eq '2025-06-01') {
                    $disk.storageAccountType = $disk.managedDisk.storageAccountType
                    $disk.Remove('managedDisk')
                }
                if (!$disk.storageAccountType) { throw 'No data disk type' }
            }
            if ($key -like '*-own') {
                $pool = $body.id.Replace('-own', "_$([guid]::NewGuid())"); $body.executionInfo = @{ poolId = $pool }
                $items["/pools/$pool"] = @{ targetNodeCommunicationMode = 'simplified'; currentNodeCommunicationMode = 'simplified' }
            }
            $items[$key] = $body; Reply 201
        } else {
            $prefix = ($filter -split "'")[1]
            Reply 200 @{ value = @($items["$path/$prefix$(if ($path -eq '/pools') { 'pool' } elseif ($path -eq '/jobs') { 'job' } elseif ($path -eq '/jobschedules') { 'sched' } else { '1' })"]) }
        }
        return
    }
    if ($route -like 'GET /jobschedules/*/jobs') { Reply 200 @{ value = @() }; return }
    if ($route -like 'POST */updateproperties' -or $method -eq 'PUT') {
        $key = $path -replace '/updateproperties$'
        if ($key -notmatch '-(keep|newer)$') { foreach ($k in $body.Keys) { $items[$key][$k] = $body[$k] } }
        if ($method -eq 'PUT') { Reply 200 } else { Reply 204 }; return
    }
    if ($method -eq 'GET' -and $items[$path]) { Reply 200 $items[$path]; return }
    if ($method -eq 'DELETE') { if ($path -like '*/tasks/*') { Reply 200 } else { Reply 202 }; return }
    if ($route -match '^POST /pools/[^/]+-(pool/stopresize|disks/evaluateautoscale)$') { Reply 409 -Code OperationInvalidForCurrentState; return }
    if ($path -like '*/evaluateautoscale') { Reply 200 ($cases['Test-AzBatchAutoScale'].Replace('Nodes=2','Nodes=1')); return }
    if ($path -match '/(enable|disable)autoscale$') { Reply 200; return }
    if ($route -match '^POST /(jobschedules/[^/]+/(enable|disable)|jobs/[^/]+/tasks/[^/]+/(terminate|reactivate))$') { Reply 204; return }
    if ($route -match '^POST (/jobs/[^/]+)/disable$') { $items[$Matches[1]].state = 'disabled' }
    if ($route -match '^POST .*/(resize|stopresize|enable|disable|terminate|removenodes)$') { Reply 202; return }
    throw "No fixture for $route"
}
