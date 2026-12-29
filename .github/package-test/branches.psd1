# What each run has to show. A row: tests in total, passed, skipped, then the groups of commands that the branch has moved
# to the new SDK. The names are the pushed branches without "ci/". A branch without a row fails.
@{
    # The upstream commit under all branches. The row "main" tests it alone.
    Main       = '17421d17749f1ed7c9fff1c69d94e805ecfc7f04'
    Branches   = @{
        'main'            =  715,  714, 1
        'pr1-client'      =  796,  795, 1
        'pr2-conversions' =  745,  744, 1
        'round0'          =  826,  825, 1
        'pr3-pools'       =  938,  937, 1, 'pools'
        'pr4-jobs'        =  946,  945, 1, 'jobs'
        'pr5-tasks'       =  942,  941, 1, 'tasks'
        'pr6-nodes-files' =  984,  983, 1, 'nodes'
        '31'              = 1332, 1331, 1, 'pools', 'jobs', 'tasks', 'nodes'
        'pr7-actions'     = 1406, 1405, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions'
        'pr8-deletes'     = 1432, 1431, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions', 'deletes'
    }
    Moved      = @{
        pools   = 'Get-AzBatchPool', 'New-AzBatchPool', 'Set-AzBatchPool', 'Start-AzBatchPoolResize', 'Enable-AzBatchAutoScale',
                  'Test-AzBatchAutoScale', 'Get-AzBatchPoolNodeCount', 'Get-AzBatchSupportedImage'
        jobs    = 'Get-AzBatchJob', 'New-AzBatchJob', 'Set-AzBatchJob', 'Disable-AzBatchJob', 'Get-AzBatchJobPreparationAndReleaseTaskStatus',
                  'Get-AzBatchJobSchedule', 'New-AzBatchJobSchedule', 'Set-AzBatchJobSchedule'
        tasks   = 'Get-AzBatchTask', 'New-AzBatchTask', 'Set-AzBatchTask', 'Get-AzBatchSubtask', 'Get-AzBatchTaskCount', 'Get-AzBatchTaskSlotCount'
        nodes   = 'Get-AzBatchComputeNode', 'Remove-AzBatchComputeNode', 'Get-AzBatchComputeNodeExtension', 'Get-AzBatchRemoteLoginSetting',
                  'Start-AzBatchComputeNodeServiceLogUpload', 'New-AzBatchComputeNodeUser', 'Set-AzBatchComputeNodeUser',
                  'Get-AzBatchNodeFile', 'Get-AzBatchNodeFileContent'
        actions = 'Disable-AzBatchAutoScale', 'Stop-AzBatchPoolResize', 'Enable-AzBatchJob', 'Stop-AzBatchJob', 'Enable-AzBatchJobSchedule',
                  'Disable-AzBatchJobSchedule', 'Stop-AzBatchJobSchedule', 'Enable-AzBatchTask', 'Stop-AzBatchTask',
                  'Enable-AzBatchComputeNodeScheduling', 'Disable-AzBatchComputeNodeScheduling', 'Restart-AzBatchComputeNode', 'Reset-AzBatchComputeNode'
        deletes = 'Remove-AzBatchPool', 'Remove-AzBatchJob', 'Remove-AzBatchJobSchedule', 'Remove-AzBatchTask', 'Remove-AzBatchComputeNodeUser',
                  'Remove-AzBatchNodeFile'
    }
    # These runs also save a test project that can make new recordings on another machine.
    Recordings = '31', 'pr7-actions', 'pr8-deletes'
}
