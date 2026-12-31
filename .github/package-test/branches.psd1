# What each run has to show, for the round on SDK 1.1.1. A row: tests in total, passed, skipped, then the groups of commands that the
# branch has moved to the new SDK. The names are the pushed branches without "ci/". A branch without a row fails.
# TestUploadComputeNodeServiceLogs is the one skipped case on every branch.
@{
    # The upstream commit under all branches
    Main       = '32a600eee8deddb12388542020439e1ea02fe95c'
    Branches   = @{
        # All 50 commands with the smallest change that works. One test less than on 1.0.0: it checked that a bug of 1.0.0 is still there.
        'sdk111-all50-min' = 1428, 1427, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions', 'deletes'
        # The same without the API version in our code. It has to fail: this shows which tests notice a missing version.
        'sdk111-no-pin'    = 1428, 1427, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions', 'deletes'
        # The plan: pull requests 1 to 6, then the move of the module to 1.1.1 (another chat's three commits), then 7 and 8.
        'sdk111-move'        = 1333, 1332, 1, 'pools', 'jobs', 'tasks', 'nodes'
        'sdk111-pr7-actions' = 1407, 1406, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions'
        'sdk111-pr8-deletes' = 1433, 1432, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions', 'deletes'
        # February: the module names the released 1.1.0, on a main that already has Azure.Core 1.65.1 and pull requests 1 to 6 (feb-main).
        # Push them with -Released 1.1.0 -NoCore -Main <feb-main>.
        'sdk111-feb-move'    = 1333, 1332, 1, 'pools', 'jobs', 'tasks', 'nodes'
        'sdk111-feb-pr7'     = 1407, 1406, 1, 'pools', 'jobs', 'tasks', 'nodes', 'actions'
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
}
