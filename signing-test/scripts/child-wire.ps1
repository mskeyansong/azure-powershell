# Child process, without any Az module: sends every request of Harness.cs with one variant (OFFLINE_VARIANT) to the loopback
# listener. The SDK comes from the files in OFFLINE_SDK. An AssemblyResolve handler finds the dependencies
# there by name, which is how Az.Accounts does it on Windows PowerShell. From child-wire-bare.ps1 of the first test.
. "$PSScriptRoot\child-guard.ps1"
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
public static class SdkFolder {
    public static void Use(string dir) {
        AppDomain.CurrentDomain.AssemblyResolve += (s, e) => {
            string p = Path.Combine(dir, new AssemblyName(e.Name).Name + ".dll");
            return File.Exists(p) ? Assembly.LoadFrom(p) : null;
        };
    }
}
'@
[SdkFolder]::Use($env:OFFLINE_SDK)
$null = [Reflection.Assembly]::LoadFrom("$env:OFFLINE_SDK\Azure.Core.dll")
$null = [Reflection.Assembly]::LoadFrom("$env:OFFLINE_SDK\Azure.Compute.Batch.dll")
$null = [Reflection.Assembly]::LoadFrom("$env:OFFLINE_SDK\SigningTest.dll")
$failed = 0
function Send-All($Client, $Calls) {
    "transport: $([SigningTest.Harness]::Transport)"
    foreach ($c in $Calls) {
        try { "$($c.Name) : ok ($($c.Send($Client)))" } catch { $script:failed++; "$($c.Name) : FAILED"; Show-Failure $_ }
    }
}
Send-All ([SigningTest.Harness]::Create($env:OFFLINE_URL, $env:OFFLINE_ACCOUNT, $env:OFFLINE_KEY, $env:OFFLINE_VARIANT, [NullString]::Value)) ([SigningTest.Harness]::KeyCalls())
# The same policy added to a client that signs in with a token. In Az.Batch it would only be added for an account key.
Send-All ([SigningTest.Harness]::Create($env:OFFLINE_URL, $env:OFFLINE_ACCOUNT, $env:OFFLINE_KEY, $env:OFFLINE_VARIANT, $env:OFFLINE_TOKEN)) ([SigningTest.Harness]::TokenCalls())
'loaded:'
Show-Loaded '^(Azure\.Core|Azure\.Compute\.Batch|SigningTest|System\.ClientModel|System\.Net\.Http|System\.Text\.Json|System\.Memory)$'
exit $failed
