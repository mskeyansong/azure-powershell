#Requires -Version 7.4
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or $env:GITHUB_REF_NAME -ne 'ci/azure-day-rehearsal' -or $env:GH_TOKEN -or
    $env:TEST_CSM_ORGID_AUTHENTICATION -or (Get-Item "$HOME\.Azure\AzureRmContext.json" -ErrorAction Ignore).Length -or
    (Test-Path "$HOME\.Azure\testcredentials.json")) { throw 'Expected a clean, disposable Windows runner.' }
$env:POWERSHELL_TELEMETRY_OPTOUT = $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:POWERSHELL_UPDATECHECK = 'Off'; $env:DOTNET_GENERATE_ASPNET_CERTIFICATE = 'false'; $env:DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE = 'true'
$env:AZURE_TEST_MODE = 'Playback'
. "$PSScriptRoot\support.ps1"
. "$PSScriptRoot\scripts\cases.ps1"
. "$PSScriptRoot\fixtures.ps1"
$out = 'C:\day\results'; $group = "Batch-Offline-$([guid]::NewGuid())"
$engines = @{}
foreach ($program in Get-Command dotnet.exe,pwsh.exe,powershell.exe -CommandType Application -All) { $engines[$program.Source] = $program.Source }
foreach ($branch in '31','pr8-deletes') { $engines[$branch] = "C:\day\src\$branch\src\Batch\Batch.Test\bin\Debug\net8.0\testhost.exe" }
$servers = @{}; $problems = 0; $trusted = $false
$wire = [Collections.Generic.List[string]]::new()
try {
    'Enabling loopback-only egress for both shells and test hosts.' | Set-Content "$out\stage.txt"
    Block-Egress
    & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File C:\day\scripts\prepare.ps1
    if ($LASTEXITCODE -or !(Test-Path 'C:\day\prepared.json')) { throw "prepare exited $LASTEXITCODE" }
    Add-Content "$out\stage.txt" 'Prepared both builds. Starting servers.'
    $certificate = New-LoopbackCertificate
    $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate.Export('Cert'))
    $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root','LocalMachine')
    $store.Open('ReadWrite'); $store.Add($public); $trusted = $true
    foreach ($mode in 'token','key') {
        $servers[$mode] = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
        $servers[$mode].Start()
        Set-Item "env:${mode}_PORT" $servers[$mode].LocalEndpoint.Port
    }
    $cases = @{}; foreach ($case in Get-BatchCases) { $cases[$case.Id] = $case.Answer }
    $items = @{}; $big = [byte[]]::new(80000000); $env:FILE_HASH = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($big))
    $child = Start-Process "$PSHOME\pwsh.exe" -ArgumentList '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File C:\day\scripts\windows.ps1' -NoNewWindow -PassThru
    $null = $child.Handle; $deadline = (Get-Date).AddMinutes(17)
    while (!$child.HasExited) {
        if ((Get-Date) -gt $deadline) { throw 'Window timeout' }
        foreach ($mode in $servers.Keys) {
            $server = $servers[$mode]
            if (!$server.Pending()) { continue }
            $client = $server.AcceptTcpClient(); $client.ReceiveTimeout = $client.SendTimeout = 30000
            $stream = [Net.Security.SslStream]::new($client.GetStream())
            try {
                $stream.AuthenticateAsServer($certificate, $false, [Security.Authentication.SslProtocols]::Tls12, $false)
                $request = Read-Request $stream
                $port = $server.LocalEndpoint.Port
                if ($request.Headers.host -ne "127.0.0.1:$port") { throw 'Not a local request' }
                $wanted = if ($request.Headers['user-agent'] -like '*AzurePowerShell/*') { $mode } else { 'token' }
                [byte[]]$fakeKey = if ($request.Query['$select'] -eq 'id,commandLine') { 129..192 } else { 65..128 }
                $actual = Get-Authentication $request
                if ($actual -cne $wanted) { $problems++; Reply 403 -Code AuthenticationFailed }
                else { Respond }
            } catch {
                $problems++
                $message = "Server line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.GetBaseException().Message)"
                Add-Content "$out\server-errors.txt" $message
                if ($problems -lt 5) { Write-Warning $message }
                try { Send-Text $stream "HTTP/1.1 400 Bad Request`r`nContent-Length: 0`r`nConnection: close`r`n`r`n" } catch {}
            } finally { $stream.Dispose(); $client.Dispose() }
        }
        Start-Sleep -Milliseconds 3
    }
    $child.WaitForExit()
    if ($child.ExitCode -or $problems) { throw "Windows exited $($child.ExitCode); server/authentication errors: $problems" }
    $captured = @(foreach ($file in Get-ChildItem $out -Filter '*-*-*-*.json') {
        $data = Get-Content $file.FullName -Raw | ConvertFrom-Json
        $auth = if ($data.Auth -eq 'key') { 'key' } else { 'token' }
        foreach ($sent in $data.Calls.Sent) { "$auth $([uri]::UnescapeDataString($sent))" }
    })
    $diff = @(Compare-Object ($wire | Sort-Object) ($captured | Sort-Object) -CaseSensitive)
    if ($diff) {
        $diff | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" } | Set-Content "$out\wire-diff.txt"
        throw "Wire and captured requests differ: $($diff.Count). See wire-diff.txt."
    }
    $summary = "22 windows complete. All $($wire.Count) SDK requests match the wire. No offline differences. No live evidence."
    Add-Content "$out\stage.txt" $summary
    Add-Content $env:GITHUB_STEP_SUMMARY $summary
} catch {
    Add-Content "$out\stage.txt" "Failure at $($_.InvocationInfo.ScriptLineNumber): $_"
    throw
} finally {
    try {
        if ($child -and !$child.HasExited) { $child.Kill($true) }
        foreach ($server in $servers.Values) { $server.Stop() }
        if ($trusted) { $store.Remove($public) }
    } finally {
        if ($store) { $store.Dispose() }
        if ($public) { $public.Dispose() }
        if ($certificate) { $certificate.Dispose() }
        Get-NetFirewallRule -Group $group -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    }
}
