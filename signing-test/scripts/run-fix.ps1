# Compares two builds of Azure.Compute.Batch, without the change ("old") and with it ("fixed"): is every request signed with
# the length that is really sent? The test never talks to Azure: the requests go to a listener on 127.0.0.1, and the
# account, the key and the token are made up.
#
#   pwsh -NoProfile -ExecutionPolicy Bypass -File run-fix.ps1 -Old <dll> -Fixed <dll> -Packages <bin\Release of packages.csproj> -Cache <NuGet folder>
#
# $env:SDK_VERSION is the version of the .NET SDK that compiles the calls.
#
# Two runs, with their logs in ..\logs-netstandard and ..\logs-netframework:
#   netstandard    Azure.Core's .NET Standard build, which Az.Accounts loads, on Windows PowerShell 5.1 and PowerShell 7
#   netframework   Azure.Core's .NET Framework build, as in a normal .NET Framework program, on 5.1 only. It sends the
#                  requests with HttpWebRequest instead of HttpClient
#
# It stops with an error when a build or a child process fails, when a request is missing or sent too often, or when the fix
# changes the DELETE with a token. What was logged up to there stays.
param(
    [Parameter(Mandatory)][string]$Old,
    [Parameter(Mandatory)][string]$Fixed,
    [Parameter(Mandatory)][string]$Packages,
    [Parameter(Mandatory)][string]$Cache
)
. "$PSScriptRoot\common.ps1"
if (Test-Path "$Save\logs*") { throw "$Save already has results. Move its logs folders away first." }
if (Test-Path $Work) { Remove-Item $Work -Recurse -Force }
$null = New-Item -ItemType Directory -Force $Logs, "$Work\tmp"
$env:TEMP = $env:TMP = "$Work\tmp"
$pwsh = $Exe['7']

function Step([string]$Log, [string]$Command) {
    Write-Host "-- $Log"
    & $pwsh -NoProfile -NonInteractive -Command $Command 2>&1 | Out-File "$Logs\$Log" -Encoding utf8
    if ($LASTEXITCODE) { throw "$Log failed: exit $LASTEXITCODE. See $Logs\$Log" }
}

# The DELETE with a token in a saved log, without what differs on every call or build.
function Get-TokenDelete([string]$File) {
    $request = [regex]::Match([IO.File]::ReadAllText($File), '(?m)^DELETE /pools/token1\?[^#]*').Value
    ($request -split '\r?\n' | Where-Object { $_ -and $_ -notmatch '^(client-request-id|x-ms-client-request-id|Host|User-Agent):' }) -join ' | '
}

$dlls = [ordered]@{ old = $Old; fixed = $Fixed }
foreach ($name in $dlls.Keys) {
    $set = "$Work\sdk\$name"
    $null = New-Item -ItemType Directory -Force $set, "$set-netframework"
    Copy-Item "$Packages\netstandard2.0\*.dll" $set
    # Az.Accounts takes the .NET Framework files of these two on Windows PowerShell.
    Copy-Item "$Packages\net472\System.Numerics.Vectors.dll", "$Packages\net472\System.Runtime.CompilerServices.Unsafe.dll" $set -Force
    Copy-Item $dlls[$name] "$set\Azure.Compute.Batch.dll"
    Step "build-$name.txt" "& '$PSScriptRoot\build-policies.ps1' -Sdk '$set' -Cache '$Cache'"
    Copy-Item "$Packages\net472\*.dll" "$set-netframework"
    Copy-Item "$set\Azure.Compute.Batch.dll", "$set\SigningTest.dll" "$set-netframework"
    foreach ($target in $set, "$set-netframework") {
        if ((Get-FileHash $dlls[$name]).Hash -ne (Get-FileHash "$target\Azure.Compute.Batch.dll").Hash) { throw "Wrong Batch build in $target" }
    }
}

foreach ($run in 'netstandard', 'netframework') {
    $suffix = if ($run -eq 'netframework') { '-netframework' } else { '' }
    $editions = if ($run -eq 'netframework') { @('5.1') } else { @('5.1', '7') }
    $null = New-Item -ItemType Directory -Force $Logs
    Step 'summary.txt' "& '$PSScriptRoot\run-wire.ps1' -Sdks 'old$suffix', 'fixed$suffix' -Editions '$($editions -join "', '")' -Variants 'sdk'"
    Write-Host '-- recheck.txt'
    python -I "$PSScriptRoot\recheck.py" $Logs 2>&1 | Out-File "$Logs\recheck.txt" -Encoding utf8
    if ($LASTEXITCODE) { throw "recheck.py failed: $LASTEXITCODE" }
    $changed = @(foreach ($edition in $editions) {
        $before = Get-TokenDelete "$Logs\wire-old$suffix-ps$edition-sdk.txt"
        $after = Get-TokenDelete "$Logs\wire-fixed$suffix-ps$edition-sdk.txt"
        $same = [bool]$before -and $before -ceq $after
        "PowerShell $edition, DELETE with a token: same request with and without the fix: $same" | Out-File "$Logs\token.txt" -Encoding utf8 -Append
        if (-not $same) { $edition }
    })
    Move-Item $Logs "$Logs-$run"
    Write-Host "== $run"
    Get-Content "$Logs-$run\summary.txt", "$Logs-$run\recheck.txt", "$Logs-$run\token.txt"
    if ($changed) { throw "The DELETE with a token isn't the same with and without the fix, on PowerShell $($changed -join ' and '). See $Logs-$run\token.txt" }
}
