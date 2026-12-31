# Dot-sourced by the child script, before the SDK is loaded: the module path, the closed proxy and two helpers. (Where a real
# sign-in exists, this file also has to check that the process can't open it. A throwaway machine has none.)
$ErrorActionPreference = 'Stop'
"PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)), $([Runtime.InteropServices.RuntimeInformation]::FrameworkDescription)"
if ("$($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)" -ne $env:OFFLINE_PS_VERSION) { throw "Expected PowerShell $env:OFFLINE_PS_VERSION" }
$env:PSModulePath = $env:OFFLINE_PSMODULEPATH
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    # .NET Framework ignores the proxy variables. The second argument lets loopback bypass the closed proxy port.
    [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy($env:OFFLINE_DEAD_PROXY, $true)
}

# The whole exception chain, with the file name that the CLR blames.
function Show-Failure($ErrorRecord, [string]$Indent = '    ') {
    $x = $ErrorRecord.Exception
    while ($x) {
        $file = if ($x -is [IO.FileLoadException] -or $x -is [IO.FileNotFoundException] -or $x -is [BadImageFormatException]) { "  [file: $($x.FileName)]" } else { '' }
        '{0}{1} 0x{2:X8}: {3}{4}' -f $Indent, $x.GetType().FullName, $x.HResult, ($x.Message -replace '\s+', ' ').Trim(), $file
        if ($x -is [Reflection.ReflectionTypeLoadException]) { $x.LoaderExceptions | ForEach-Object { "$Indent  loader: $($_.Message)" } }
        $x = $x.InnerException
    }
}
function Show-Loaded([string]$Pattern) {
    $loaded = [AppDomain]::CurrentDomain.GetAssemblies()
    $loaded | Where-Object { $_.GetName().Name -match $Pattern } | Sort-Object { $_.GetName().Name } | ForEach-Object {
        $tfm = ($_.GetCustomAttributesData() | Where-Object { $_.AttributeType.Name -eq 'TargetFrameworkAttribute' } | ForEach-Object { $_.ConstructorArguments[0].Value }) -join ''
        '    {0} {1} [{2}] <- {3}' -f $_.GetName().Name, $_.GetName().Version, $tfm, $(if ($_.IsDynamic -or -not $_.Location) { '(no location)' } else { [IO.Path]::GetFullPath($_.Location).Replace((Split-Path (Split-Path $env:OFFLINE_HOME)), '<work>') })
    }
    foreach ($name in 'Azure.Core', 'Azure.Compute.Batch', 'SigningTest') {
        $assembly = @($loaded | Where-Object { $_.GetName().Name -eq $name })
        if ($assembly.Count -ne 1 -or $assembly[0].Location -ne "$env:OFFLINE_SDK\$name.dll") { throw "Wrong or missing $name in $env:OFFLINE_SDK" }
    }
}
