# One fresh PowerShell process per module, edition and credential. Started by run.ps1 only.
param(
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)][ValidateSet('accounts','accounts-new')][string]$AccountsFolder,
    [Parameter(Mandatory)][ValidateSet('stack','release')][string]$Source,
    [Parameter(Mandatory)][ValidateSet('key','token')][string]$Auth,
    [Parameter(Mandatory)][int]$Major,
    [Parameter(Mandatory)][int]$Port,
    [Parameter(Mandatory)][string]$Core,
    [switch]$ExpectTrack2,
    [switch]$RetryDownloads
)
$ErrorActionPreference = 'Stop'
$WarningPreference = $ProgressPreference = 'SilentlyContinue'
$ConfirmPreference = 'None'
$run = "$Source-$Major-$Auth"
if ($env:BATCH_PACKAGE_RUN -ne $run -or $PSVersionTable.PSVersion.Major -ne $Major -or
    ($Major -eq 5 -and $PSVersionTable.PSVersion.Minor -ne 1) -or ![Environment]::Is64BitProcess) {
    throw 'Use run.ps1 on a disposable x64 Windows machine.'
}
$env:PSModulePath = "$Work\$AccountsFolder;$Work\$Source;$PSHOME\Modules"
$env:Azure_PS_Data_Collection = 'false'
# Else the first command starts a thread that looks for newer modules in the Gallery.
$env:AZUREPS_CHECK_FOR_UPGRADE = 'false'
$env:NO_PROXY = '127.0.0.1'
[Net.WebRequest]::DefaultWebProxy = [Net.WebProxy]::new()
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
. "$PSScriptRoot\cases.ps1"

$batch = "$Work\$Source\Az.Batch\4.1.3"
$accounts = "$Work\$AccountsFolder\Az.Accounts\5.5.5"
foreach ($path in $accounts,$batch) {
    $name = Split-Path (Split-Path $path) -Leaf
    Import-Module "$path\$name.psd1" -ErrorAction Stop
    if ((Get-Module $name).ModuleBase -ne $path) { throw "Wrong $name" }
    "PowerShell $($PSVersionTable.PSVersion) imported $name $((Get-Module $name).Version)"
}
$cases = @(Get-BatchCases)
$commands = @($cases.Command | Sort-Object -Unique)
$exported = (Get-Module Az.Batch).NestedModules | ForEach-Object { $_.ExportedCmdlets.Values }
$service = @($exported | Where-Object { $_.Parameters.ContainsKey('BatchContext') -and $_.Name -ne 'Get-AzBatchPoolUsageMetric' } |
    ForEach-Object Name | Sort-Object -Unique)
if ($commands.Count -ne 50 -or (Compare-Object $commands $service)) { throw "Unexpected service commands: $($service -join ', ')" }

# Az.Accounts only offers cached tokens for a few resource names. On this in-memory cloud
# the Graph slot maps to the resource name Batch requests. No provider calls or saved login.
$ns = 'Microsoft.Azure.Commands.Common.Authentication.Abstractions'
$endpoint = "https://127.0.0.1:$Port"
$cloud = New-Object "$ns.AzureEnvironment"
$cloud.Name = 'Offline'
$cloud.ResourceManagerUrl = $cloud.ActiveDirectoryAuthority = $cloud.ActiveDirectoryServiceEndpointResourceId = "$endpoint/"
$cloud.BatchEndpointResourceId = "$endpoint/batch/"
$cloud.GraphEndpointResourceId = 'BatchEndpointResourceId'
$account = New-Object "$ns.AzureAccount"
$account.Id = 'nobody@example.invalid'
$account.Type = 'AccessToken'
$account.ExtendedProperties['AccessToken'] = 'unused-offline-token'
$account.ExtendedProperties['GraphAccessToken'] = $fakeToken
$tenant = New-Object "$ns.AzureTenant"
$tenant.Id = '00000000-0000-0000-0000-0000000000aa'
$sub = New-Object "$ns.AzureSubscription"
$sub.Id = '00000000-0000-0000-0000-0000000000bb'
$sub.Name = 'Offline'
$sub.State = 'Enabled'
$profileData = New-Object Microsoft.Azure.Commands.Common.Authentication.Models.AzureRmProfile
$profileData.EnvironmentTable['Offline'] = $cloud
$profileData.DefaultContext = New-Object "$ns.AzureContext" -ArgumentList $sub,$account,$cloud,$tenant
([type]"$ns.AzureRmProfileProvider")::Instance.Profile = $profileData
$ctx = New-Object Microsoft.Azure.Commands.Batch.BatchAccountContext -ArgumentList $profileData.DefaultContext
$ctx.GetType().GetProperty('AccountName').SetValue($ctx, $fakeAccount, $null)
$ctx.GetType().GetProperty('TaskTenantUrl').SetValue($ctx, $endpoint, $null)
if ($Auth -eq 'key') {
    $ctx.GetType().GetProperty('PrimaryAccountKey').SetValue($ctx, [Convert]::ToBase64String($fakeKey), $null)
    if ($Major -eq 5) {
        # Known bug: with a key on 5.1, the old SDK fails before it sends anything. Left alone, it tries again for about a minute.
        $oldClient = $ctx.GetType().GetProperty('BatchOMClient', [Reflection.BindingFlags]'Instance,NonPublic').GetValue($ctx, $null)
        # Last policy wins; keep the other defaults, including the task collection result handler.
        $oldClient.CustomBehaviors.Add([Microsoft.Azure.Batch.RetryPolicyProvider]::NoRetryProvider())
    }
}

# Walk public model properties, including those not in the default format view. Avoid differences
# between 5.1 and 7's JSON representations of dates, enums and collections.
function Get-View($Value, [int]$Depth = 0) {
    if ($Depth -gt 15) { throw 'Unexpected cycle or depth in command output' }
    if ($null -eq $Value) { return $null }
    $t = $Value.GetType()
    if ($Value -is [datetime]) { return "DateTime:$($Value.Kind):$($Value.Ticks)" }
    if ($Value -is [timespan]) { return "TimeSpan:$($Value.Ticks)" }
    if ($Value -is [string] -or $t.IsPrimitive -or $t.IsEnum) { return "$($t.FullName):$Value" }
    if ($Value -is [Collections.IDictionary]) {
        $dict = [ordered]@{}
        foreach ($key in ($Value.Keys | Sort-Object)) { $dict[$key] = Get-View $Value[$key] ($Depth+1) }
        return $dict
    }
    if ($Value -is [Collections.IEnumerable]) {
        $items = @(foreach ($item in $Value) { Get-View $item ($Depth+1) })
        return ,$items
    }
    if ($t.Namespace -ne 'Microsoft.Azure.Commands.Batch.Models') { throw "Unknown output type $t" }
    $view = [ordered]@{ '$type' = $t.FullName }
    foreach ($property in $t.GetProperties([Reflection.BindingFlags]'Public,Instance') | Sort-Object Name) {
        $view[$property.Name] = Get-View ($property.GetValue($Value.PSObject.BaseObject, $null)) ($Depth+1)
    }
    return $view
}

# First HTTPS without the modules, so that a problem with TLS or the certificate shows its own reason once, not in every command.
$tcp = [Net.Sockets.TcpClient]::new('127.0.0.1', $Port)
try {
    $tls = [Net.Security.SslStream]::new($tcp.GetStream())
    $tls.AuthenticateAsClient('127.0.0.1', $null, [Security.Authentication.SslProtocols]::Tls12, $false)
    "HTTPS works: $($tls.SslProtocol)"
} finally { $tcp.Dispose() }

$destination = "$Work\$run.download"
foreach ($case in $cases) {
    foreach ($phase in Get-Phases $case $RetryDownloads) {
        $id = "$($case.Id):$phase"
        # The calling thread waits for the response; the server reads this before replying.
        [IO.File]::WriteAllText("$Work\$run.current", $id)
        $row = [ordered]@{ Id = $id; Invoked = $false; OutputCount = 0; View = ''; Error = $null; File = $null; Problem = '' }
        $download = $case.Command -eq 'Get-AzBatchNodeFileContent'
        if ($download) { [IO.File]::WriteAllText($destination, $previousText) }
        $stream = $null
        try {
            $parameters = & $case.Parameters
            $large = Test-LargeDownload $case $phase
            if ($large) {
                $parameters.Remove('ByteRangeStart')
                $parameters.Remove('ByteRangeEnd')
            }
            if ($phase -eq 'retry-stream') {
                $stream = [IO.MemoryStream]::new()
                $stream.WriteByte([byte][char]'X')
                $parameters.Remove('DestinationPath')
                $parameters.DestinationStream = $stream
            }
            $records = [Collections.Generic.List[object]]::new()
            $row.Invoked = $true
            try {
                & $case.Command @parameters -BatchContext $ctx -ErrorAction Continue 2>&1 | ForEach-Object { $records.Add($_) }
            } catch { $records.Add($_) }
            $errors = @($records | Where-Object { $_ -is [Management.Automation.ErrorRecord] })
            $row.OutputCount = $records.Count - $errors.Count
            if ($errors.Count) {
                $e = $errors[0]
                $row.Error = [ordered]@{
                    Type = $e.Exception.GetType().FullName; Message = $e.Exception.Message; Cause = $e.Exception.GetBaseException().Message
                    Id = $e.FullyQualifiedErrorId; Category = "$($e.CategoryInfo.Category)"
                    Details = [string]$e.ErrorDetails.Message
                }
                if ($errors.Count -ne 1 -or $row.OutputCount) { throw "Expected one error and no output, got $($errors.Count) and $($row.OutputCount)" }
            } elseif ($case.Type) {
                if ($row.OutputCount -ne 1 -or $records[0].GetType().FullName -cne "Microsoft.Azure.Commands.Batch.Models.$($case.Type)") {
                    throw "Expected one $($case.Type), got $($row.OutputCount) object(s): $records"
                }
                $row.View = ConvertTo-Json -InputObject (Get-View $records[0]) -Depth 40 -Compress
                foreach ($field in $case.Fields.Keys) {
                    $value = $records[0]
                    foreach ($part in $field.Split('.')) { $value = $value.$part }
                    if ($null -eq $value -or [string]$value -cne [string]$case.Fields[$field]) {
                        throw "Expected $field = $($case.Fields[$field]), got '$value'"
                    }
                }
            } elseif ($row.OutputCount) { throw "Expected no output, got $($row.OutputCount) object(s)" }
            if ($stream) {
                if (!$stream.CanWrite -or $stream.Position -ne $stream.Length) { throw 'Stream closed or left at the wrong position' }
                if ($large) {
                    $stream.Position = 0
                    if ($stream.ReadByte() -ne [byte][char]'X') { throw 'Stream prefix was overwritten' }
                    $row.Bytes = $stream.Length - 1
                    $row.SHA256 = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash
                } else { $row.File = [Convert]::ToBase64String($stream.ToArray()) }
            } elseif ($large) {
                $row.Bytes = (Get-Item -LiteralPath $destination).Length
                $row.SHA256 = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash
            } elseif ($download) { $row.File = [Convert]::ToBase64String([IO.File]::ReadAllBytes($destination)) }
        } catch { $row.Problem = "Line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.GetBaseException().Message)" }
        finally { if ($stream) { $stream.Dispose() } }
        $line = ConvertTo-Json -InputObject $row -Depth 8 -Compress
        [IO.File]::AppendAllText("$Work\logs\$run.jsonl", "$line`n")
    }
}

# Check what actually loaded, not just what we copied. Do this after the calls, without preloading dependencies.
$folders = @{
    'Microsoft.Azure.PowerShell.Cmdlets.Batch' = $batch
    'Microsoft.Azure.Batch' = $batch
    'Azure.Compute.Batch' = $batch
    'Microsoft.Azure.PowerShell.Cmdlets.Accounts' = $accounts
    'Azure.Core' = "$accounts\lib\netstandard2.0"
}
foreach ($name in $folders.Keys) {
    $loaded = @([AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq $name })
    # Only moved commands send through Azure.Core. Without any, it need not have been loaded.
    if (!$loaded -and $name -eq 'Azure.Core' -and !$ExpectTrack2) { continue }
    # Az.Accounts builds its paths with "StartupScripts\..\lib", and PowerShell 7 reports them like that.
    $found = @($loaded | ForEach-Object { [IO.Path]::GetFullPath($_.Location) })
    if ($found.Count -ne 1 -or $found[0] -ne "$($folders[$name])\$name.dll") { throw "Wrong or missing $name in ${run}: $($found -join ', ')" }
    $framework = $loaded[0].GetCustomAttributes([Runtime.Versioning.TargetFrameworkAttribute], $false)[0].FrameworkName
    "$name $($loaded[0].GetName().Version) $framework SHA256 $((Get-FileHash $loaded[0].Location).Hash)"
    if ($framework -ne '.NETStandard,Version=v2.0') { throw "Wrong build of $name" }
    if ($name -eq 'Azure.Core' -and $AccountsFolder -eq 'accounts-new' -and $loaded[0].GetName().Version.ToString(3) -ne $Core) { throw "Not Azure.Core $Core" }
}
