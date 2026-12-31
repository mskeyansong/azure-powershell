# Runs in the PowerShell under test, in a new process for each case. Windows PowerShell 5.1 has to understand it too.
# Imports the cleaned modules, creates both Batch clients and the async pager. Nothing is enumerated or requested.
param([string]$Modules, [string]$Version, [string]$CoreVersion, [string]$BatchVersion, [string]$AsyncFolder)
$env:PSModulePath = $Modules + [IO.Path]::PathSeparator + [IO.Path]::Combine($PSHOME, 'Modules')
$ErrorActionPreference = 'Stop'
$desktop = $PSVersionTable.PSEdition -eq 'Desktop'
$result = [ordered]@{
    Ok = $false; Stage = 'host'; PowerShell = "$($PSVersionTable.PSVersion)"; Owner = ''; Copies = @(); Warnings = @(); Error = ''
    Runtime = [Runtime.InteropServices.RuntimeInformation]::FrameworkDescription
}

function Test-SamePath($One, $Two) { [IO.Path]::GetFullPath($One) -eq [IO.Path]::GetFullPath($Two) }
function Get-Loaded($Name) { [AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq $Name } }

try {
    $actual = if ($desktop) { $PSVersionTable.PSVersion.ToString(2) } else { $PSVersionTable.PSVersion.ToString() }
    if ($actual -ne $Version) { throw "Expected PowerShell $Version." }
    if ($desktop) { [Net.WebRequest]::DefaultWebProxy = New-Object Net.WebProxy($env:HTTPS_PROXY, $true) }

    $result.Stage = 'import'
    foreach ($name in 'Az.Accounts', 'Az.Batch') {
        $folder = Join-Path $Modules $name
        $result.Warnings += @(Import-Module (Join-Path $folder "$name.psd1") 3>&1 | ForEach-Object { "$_" })
        $loaded = @(Get-Module $name)
        if ($loaded.Count -ne 1 -or !(Test-SamePath $loaded[0].ModuleBase $folder)) { throw "Wrong $name." }
    }

    $result.Stage = 'clients'
    $type = [Microsoft.Azure.Commands.Batch.BatchAccountContext]
    $flags = [Reflection.BindingFlags]'Instance,Public,NonPublic'
    # No real account: the key is 64 zero bytes.
    $context = $type.GetConstructors()[0].Invoke(@($null))
    $type.GetProperty('AccountName', $flags).SetValue($context, 'offline', $null)
    $type.GetProperty('TaskTenantUrl', $flags).SetValue($context, 'https://127.0.0.1:9', $null)
    $type.GetProperty('PrimaryAccountKey', $flags).SetValue($context, [Convert]::ToBase64String([byte[]]::new(64)), $null)
    $oldClient = $type.GetProperty('BatchOMClient', $flags).GetValue($context, $null)
    $client = $type.GetProperty('Track2Client', $flags).GetValue($context, $null)
    if (!$oldClient -or !$client) { throw 'A Batch client is missing.' }

    $result.Stage = 'binding'
    $core = @(Get-Loaded 'Azure.Core')
    $sdk = $client.GetType().Assembly
    if ($core.Count -ne 1 -or $core[0].GetName().Version.ToString(3) -ne $CoreVersion -or
        !(Test-SamePath $core[0].Location ([IO.Path]::Combine($Modules, 'Az.Accounts', 'lib', 'netstandard2.0', 'Azure.Core.dll')))) { throw 'Wrong Azure.Core.' }
    if ($sdk.GetName().Version.ToString(3) -ne $BatchVersion -or
        !(Test-SamePath $sdk.Location ([IO.Path]::Combine($Modules, 'Az.Batch', 'Azure.Compute.Batch.dll')))) { throw 'Wrong Azure.Compute.Batch.' }
    $async = 'Microsoft.Bcl.AsyncInterfaces'
    $asset = [Microsoft.Azure.PowerShell.AssemblyLoading.ConditionalAssemblyProvider]::GetAssemblies()[$async].Item1
    if (!(Test-SamePath $asset ([IO.Path]::Combine($Modules, 'Az.Accounts', 'lib', $AsyncFolder, "$async.dll")))) { throw "Az.Accounts doesn't offer the $AsyncFolder file." }

    $result.Stage = 'GetPoolsAsync'
    try { $pages = $client.GetPoolsAsync() }
    catch {
        # For a PowerShell that doesn't fill in optional parameters.
        if ($_.Exception.GetType().Name -ne 'MethodException') { throw }
        $pages = $client.GetPoolsAsync($null, $null, $null, $null, $null, $null, [Threading.CancellationToken]::None)
    }
    $returned = $pages.GetType().GetMethod('AsPages').ReturnType
    if ($returned -ne $pages.GetType().BaseType.GetMethod('AsPages').ReturnType) { throw 'AsPages has two different return types.' }
    $result.Owner = $returned.Assembly.GetName().Name
    $result.Ok = $true
} catch {
    $cause = $_.Exception.GetBaseException()
    $text = "$($cause.GetType().Name): $($cause.Message)" -replace '\s+', ' '
    $result.Error = $text.Substring(0, [Math]::Min(400, $text.Length))
}

# Which copies are loaded, and whose IAsyncEnumerable<T> each of them gives. After a failure too, because it explains it.
try {
    foreach ($copy in @(Get-Loaded 'Microsoft.Bcl.AsyncInterfaces')) {
        $where = if ($desktop) { 'Desktop' } else { [Runtime.Loader.AssemblyLoadContext]::GetLoadContext($copy).Name }
        $owner = $copy.GetType('System.Collections.Generic.IAsyncEnumerable`1', $true).Assembly.GetName().Name
        $result.Copies += "$($copy.GetName().Version) in $where, type from $owner"
        if ($AsyncFolder -eq 'netstandard2.1' -and $owner -ne 'System.Private.CoreLib') { throw 'A copy has its own IAsyncEnumerable<T>.' }
    }
    if (!$result.Copies) { throw 'Microsoft.Bcl.AsyncInterfaces was not loaded.' }
} catch {
    $result.Ok = $false
    if (!$result.Error) { $result.Error = $_.Exception.GetBaseException().Message }
}
[Console]::Out.WriteLine('RESULT ' + (ConvertTo-Json $result -Compress))
exit [int](!$result.Ok)
