# Shared by the driver scripts (PowerShell 7). Made for a throwaway machine that has no sign-in of its own.
#
# Every test process is a fresh one with a small environment:
#  - its user and TEMP folders are empty ones in _work\home\<id>;
#  - it gets no variable that could carry credentials, or settings for Azure or .NET;
#  - its proxy is a closed port, with NO_PROXY for 127.0.0.1 and localhost.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Save = Split-Path $PSScriptRoot
$Work = Join-Path $Save '_work'
$Logs = Join-Path $Save 'logs'
$Exe = @{
    '5.1' = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    '7'   = 'C:\Program Files\PowerShell\7\pwsh.exe'
}

# A loopback port that nothing listens on: bind it, read the number, close it.
function Get-ClosedPort {
    $l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); $p
}

# Runs $Script in a fresh process of $Edition. Returns the exit code, the output, every remote address that the process was
# seen connected to (sampled, a cross-check and not a packet capture), and the files that it left in its user folders.
function Invoke-Isolated {
    param(
        [Parameter(Mandatory)][ValidateSet('5.1', '7')][string]$Edition,
        [Parameter(Mandatory)][string]$Script,
        [hashtable]$ExtraEnv = @{},
        [int]$TimeoutSeconds = 300
    )
    $homeDir = Join-Path $Work "home\$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    $null = New-Item -ItemType Directory -Force "$homeDir\AppData\Roaming", "$homeDir\AppData\Local", "$homeDir\Tmp"
    $dead = "http://127.0.0.1:$(Get-ClosedPort)"

    $start = [Diagnostics.ProcessStartInfo]::new($Exe[$Edition])
    foreach ($a in '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Script) { $start.ArgumentList.Add($a) }
    $start.WorkingDirectory = $homeDir
    $start.RedirectStandardInput = $start.RedirectStandardOutput = $start.RedirectStandardError = $true
    $e = $start.Environment
    foreach ($name in @($e.Keys)) {
        # Only plain Windows variables are passed on.
        if ($name -notmatch '^(SystemRoot|SystemDrive|windir|ComSpec|PATHEXT|OS|NUMBER_OF_PROCESSORS|PROCESSOR_.*|ProgramData|ALLUSERSPROFILE|ProgramFiles.*|ProgramW6432|CommonProgram.*|PUBLIC|COMPUTERNAME|USERNAME|USERDOMAIN)$') { $null = $e.Remove($name) }
    }
    $builtin = if ($Edition -eq '7') { "$(Split-Path $Exe['7'])\Modules" } else { "$env:SystemRoot\System32\WindowsPowerShell\v1.0\Modules" }
    $more = @{
        Path = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
        USERPROFILE = $homeDir; HOME = $homeDir; APPDATA = "$homeDir\AppData\Roaming"; LOCALAPPDATA = "$homeDir\AppData\Local"
        TEMP = "$homeDir\Tmp"; TMP = "$homeDir\Tmp"
        POWERSHELL_TELEMETRY_OPTOUT = '1'; POWERSHELL_UPDATECHECK = 'Off'
        HTTP_PROXY = $dead; HTTPS_PROXY = $dead; ALL_PROXY = $dead; NO_PROXY = '127.0.0.1,localhost'
        PSModulePath = $builtin; OFFLINE_PSMODULEPATH = $builtin; OFFLINE_DEAD_PROXY = $dead; OFFLINE_HOME = $homeDir
    } + $ExtraEnv
    foreach ($name in $more.Keys) { $e[$name] = [string]$more[$name] }
    $e['OFFLINE_PS_VERSION'] = if ($Edition -eq '7') { '7.6' } else { '5.1' }

    $p = [Diagnostics.Process]::Start($start)
    try {
        $p.StandardInput.Close()
        $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds); $timedOut = $false; $remote = @{}
        while (-not $p.WaitForExit(40)) {
            Get-CimInstance -Namespace root/StandardCimv2 -ClassName MSFT_NetTCPConnection -Filter "OwningProcess=$($p.Id)" -OperationTimeoutSec 3 -ErrorAction SilentlyContinue |
                ForEach-Object { if ($_.RemoteAddress -notin '0.0.0.0', '::') { $remote["$($_.RemoteAddress):$($_.RemotePort)"] = $true } }
            if ((Get-Date) -gt $deadline) { $p.Kill($true); $timedOut = $true; break }
        }
        if (!$p.WaitForExit(5000) -or !$out.Wait(5000) -or !$err.Wait(5000)) { throw "PowerShell $Edition failed to exit or close its output." }
        $files = @(Get-ChildItem $homeDir -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.Substring($homeDir.Length + 1) })
        [pscustomobject]@{
            Edition = $Edition; ExitCode = $p.ExitCode; TimedOut = $timedOut; Output = $out.Result; Error = $err.Result
            Remote = @($remote.Keys | Sort-Object | ForEach-Object { if ("http://$_" -eq $dead) { "$_ (the closed proxy port)" } else { $_ } }); Files = $files; Home = $homeDir
        }
    }
    finally {
        if (!$p.HasExited) { $p.Kill($true) }
        $p.Dispose()
    }
}
