# Started by run.ps1 only. The new Az.Batch with the released Az.Accounts: does it import, and can it make the two clients? Sends nothing.
param([Parameter(Mandatory)][string]$Work)
$WarningPreference = $ProgressPreference = 'SilentlyContinue'
$env:PSModulePath = "$Work\accounts;$Work\stack;$PSHOME\Modules"
$env:Azure_PS_Data_Collection = 'false'
$env:AZUREPS_CHECK_FOR_UPGRADE = 'false'
"PowerShell $($PSVersionTable.PSVersion)"
function Try-Step([string]$Name, [scriptblock]$Do) {
    try { $value = & $Do; "OK    ${Name}: $value" }
    catch {
        $x = $_.Exception.GetBaseException()
        "FAILS ${Name}: $($x.GetType().Name): $(($x.Message -split '\r?\n')[0])"
        "      $($_.Exception.ToString())"
    }
}
$flags = [Reflection.BindingFlags]'Instance,Public,NonPublic'
$script:ctx = $null
Try-Step 'Import-Module Az.Accounts 5.5.5' { Import-Module "$Work\accounts\Az.Accounts\5.5.5\Az.Accounts.psd1" -ErrorAction Stop; (Get-Module Az.Accounts).Version }
Try-Step 'Import-Module Az.Batch' { Import-Module "$Work\stack\Az.Batch\4.1.3\Az.Batch.psd1" -ErrorAction Stop; (Get-Module Az.Batch).Version }
Try-Step 'New BatchAccountContext' {
    $script:ctx = [Microsoft.Azure.Commands.Batch.BatchAccountContext].GetConstructors()[0].Invoke(@($null))
    foreach ($pair in @('AccountName', 'nobody'), @('TaskTenantUrl', 'https://127.0.0.1:9'), @('PrimaryAccountKey', [Convert]::ToBase64String([byte[]]::new(64)))) {
        $script:ctx.GetType().GetProperty($pair[0], $flags).SetValue($script:ctx, $pair[1], $null)
    }
    $script:ctx.GetType().Name
}
foreach ($client in 'BatchOMClient', 'Track2Client') {
    Try-Step "$client (the client of the $(if ($client -eq 'BatchOMClient') { 'old' } else { 'new' }) SDK)" {
        if (!$script:ctx) { throw 'no context' }
        $script:ctx.GetType().GetProperty($client, $flags).GetValue($script:ctx, $null).GetType().Assembly.GetName().Version
    }
}
