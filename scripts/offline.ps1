if ($env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_REF_NAME -ne 'ci/azure-day-rehearsal') { throw 'CI only' }
[int]$Port = if ($Auth -eq 'key') { $env:KEY_PORT } else { $env:TOKEN_PORT }
if ($Port -lt 1024) { throw 'No offline server' }
. "$PSScriptRoot\cases.ps1"
$env:NO_PROXY = '127.0.0.1'
[Net.WebRequest]::DefaultWebProxy = [Net.WebProxy]::new()
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
# Az.Accounts only offers cached tokens for a few resource names. On this in-memory cloud
# the Graph slot maps to the resource name Batch requests. No provider calls or saved login.
$ns = 'Microsoft.Azure.Commands.Common.Authentication.Abstractions'
$endpoint = "https://127.0.0.1:$Port"
$cloud = New-Object "$ns.AzureEnvironment"
$cloud.Name = 'Offline'
$cloud.ResourceManagerUrl = $cloud.ActiveDirectoryAuthority = $cloud.ActiveDirectoryServiceEndpointResourceId = "$endpoint/"
$cloud.BatchEndpointResourceId = "$endpoint/batch/"
$cloud.GraphEndpointResourceId = 'BatchEndpointResourceId'
$offlineAccount = New-Object "$ns.AzureAccount"
$offlineAccount.Id = 'nobody@example.invalid'
$offlineAccount.Type = 'AccessToken'
$offlineAccount.ExtendedProperties['AccessToken'] = 'unused-offline-token'
$offlineAccount.ExtendedProperties['GraphAccessToken'] = $fakeToken
$tenant = New-Object "$ns.AzureTenant"
$tenant.Id = [guid]::NewGuid().ToString()
$sub = New-Object "$ns.AzureSubscription"
$sub.Id = [guid]::NewGuid().ToString()
$sub.Name = 'Offline'
$sub.State = 'Enabled'
$profileData = New-Object Microsoft.Azure.Commands.Common.Authentication.Models.AzureRmProfile
$profileData.EnvironmentTable['Offline'] = $cloud
$profileData.DefaultContext = New-Object "$ns.AzureContext" -ArgumentList $sub,$offlineAccount,$cloud,$tenant
([type]"$ns.AzureRmProfileProvider")::Instance.Profile = $profileData
$ctx = New-Object Microsoft.Azure.Commands.Batch.BatchAccountContext -ArgumentList $profileData.DefaultContext
$ctx.GetType().GetProperty('AccountName').SetValue($ctx, $fakeAccount, $null)
$ctx.GetType().GetProperty('TaskTenantUrl').SetValue($ctx, $endpoint, $null)
if ($Auth -eq 'key') {
    $ctx.GetType().GetProperty('PrimaryAccountKey').SetValue($ctx, [Convert]::ToBase64String($fakeKey), $null)
    $ctx.GetType().GetProperty('SecondaryAccountKey').SetValue($ctx, [Convert]::ToBase64String([byte[]](129..192)), $null)
}
