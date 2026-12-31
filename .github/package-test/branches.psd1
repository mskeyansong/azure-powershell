# What each run has to show. A row: tests in total, passed, skipped, then the groups of commands that the branch has moved
# to the new SDK. The names are the pushed branches without "ci/". A branch without a row fails.
# CheckIn includes the client's short JSON retry. The package's interrupted downloads are counted separately.
# TestUploadComputeNodeServiceLogs is the one skipped case on every branch.
@{
    # The upstream commit under all branches. The row "main" tests it alone.
    Main       = '17421d17749f1ed7c9fff1c69d94e805ecfc7f04'
    Branches   = @{
        'main'            =  715,  714, 1
        'pr1-client'      =  799,  798, 1
        'pr2-conversions' =  753,  752, 1
        'round0'          =  837,  836, 1
        'pr3-pools'       =  948,  947, 1, 'pools'
        'pr4-jobs'        =  958,  957, 1, 'jobs'
        'pr5-tasks'       =  949,  948, 1, 'tasks'
        'pr6-nodes-files' =  985,  984, 1, 'nodes'
        '31'              = 1329, 1328, 1, 'pools', 'jobs', 'tasks', 'nodes'
        'pr7-actions'     = 1403, 1402, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions'
        'pr8-deletes'     = 1429, 1428, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions', 'deletes'
        # The newest 31 and 8, while the Azure test needs ci/31 and ci/pr8-deletes as they are. Take these two out after it.
        '31-next'          = 1329, 1328, 1, 'pools', 'jobs', 'tasks', 'nodes'
        'pr8-deletes-next' = 1429, 1428, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions', 'deletes'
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
    Recordings = '31', 'pr7-actions', 'pr8-deletes', '31-next', 'pr8-deletes-next'
}
