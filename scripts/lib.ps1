# Shared by the scripts of the Azure day. Works in Windows PowerShell 5.1 too. Not started by itself.

$Today = '2024-07-01.20.0'; $New = '2025-06-01'                 # the two API versions of Batch
$Secrets = New-Object Collections.Generic.List[string]          # the exact keys, tokens and links of this run
$Children = New-Object Collections.Generic.List[Diagnostics.Process]        # what day.ps1 has to end if it stops
$env:AZUREPS_CHECK_FOR_UPGRADE = $env:Azure_PS_Data_Collection = 'false'        # else the first command looks for newer modules in the Gallery, which a Dev Box can't reach

function Find-Secret([string]$Text) {
    # Recordings have every address a second time, encoded. An encoded address can look like a key, so it's read instead.
    $Text = [regex]::Replace($Text, '"EncodedRequestUri": "([^"]*)"', { param($m) [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($m.Groups[1].Value)) })
    $Text = [uri]::UnescapeDataString([uri]::UnescapeDataString($Text))
    foreach ($s in $Secrets) { if ($s -and $Text.Contains($s)) { return 'a key, sign-in or link of this run' } }
    if ($Text -match 'eyJ[\w-]{20,}\.|Bearer \S{20}|SharedKey \S+:\S|AccountKey=|(?<![a-z])sig(=|%3d|\\u003d)|(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{86}==') { 'something that looks like a key, a sign-in or a signed link' }
}

function Save-Text([string]$File, [string]$Text, [switch]$Append) {
    $Text = $Text -replace '(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{43}=(?!=)', '<signature>'
    $why = Find-Secret $Text
    if ($why) { throw "Not saved, because it has ${why}: $(Split-Path $File -Leaf)" }
    if ($Append) { [IO.File]::AppendAllText($File, "$Text`n") } else { [IO.File]::WriteAllText($File, $Text) }
}

function Get-Token {
    $t = ConvertTo-SecureString $fakeToken -AsPlainText -Force
    if ($t -is [securestring]) { $t = (New-Object Net.NetworkCredential '', $t).Password }
    if (-not $Secrets.Contains($t)) { $Secrets.Add($t) }
    $t
}

# Batch without Az.Batch, always with the Entra sign-in: to prepare things, to wait, and to see what a command really changed.
# $Endpoint comes from the script that uses this file. A busy service or a lost connection gets three tries.
function Rest([string]$Method, [string]$Path, [string]$Api, $Body) {
    $a = @{ Method = $Method; UseBasicParsing = $true; TimeoutSec = 60 }
    if ($PSVersionTable.PSVersion.Major -ge 7) { $a.OperationTimeoutSeconds = 60 }
    $a.Uri = "$Endpoint$Path$(if ($Path.Contains('?')) { '&' } else { '?' })api-version=$Api"
    if ($Body) { $a.Body = ConvertTo-Json $Body -Depth 20 -Compress; $a.ContentType = 'application/json; odata=minimalmetadata; charset=utf-8' }
    for ($try = 1; ; $try++) {
        $a.Headers = @{ Authorization = "Bearer $(Get-Token)" }
        try { return Invoke-RestMethod @a }
        catch { $code = [int]$_.Exception.Response.StatusCode; if ($try -eq 3 -or ($code -ge 400 -and $code -lt 500 -and $code -ne 429)) { throw } }
        Start-Sleep 3
    }
}

# Runs one test of a test project that GitHub built (package-test\recordings.ps1). Returns why it failed, or nothing. Only on PowerShell 7.
# The output of a failed test can have keys and links. It stays in C:\day\private.
function Invoke-Test([string]$Tree, [string]$Test, [string]$Mode, [string]$Log, [datetime]$Stop) {
    $env:DOTNET_CLI_UI_LANGUAGE = 'en-US'; $env:DOTNET_NOLOGO = $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
    $env:PowerShellPlatform = 'PowerShell Core'; $env:AZURE_CLIENTS_SHOW_SECRETS_WARNING = 'true'         # as in the repo's own runs
    $env:AZURE_TEST_MODE = $Mode; $before = $env:PSModulePath; $env:PSModulePath = "$Tree\artifacts\Debug;$PSHOME\Modules"
    $a = 'vstest', 'Microsoft.Azure.PowerShell.Cmdlets.Batch.Test.dll', "--TestCaseFilter:FullyQualifiedName=Microsoft.Azure.Commands.Batch.Test.ScenarioTests.$Test"
    $p = Start-Process dotnet -ArgumentList $a -WorkingDirectory "$Tree\src\Batch\Batch.Test\bin\Debug\net8.0" -RedirectStandardOutput "$Log.txt" -RedirectStandardError "$Log.err" -NoNewWindow -PassThru
    $null = $p.Handle; $Children.Add($p); $env:PSModulePath = $before
    if (-not $p.WaitForExit([Math]::Max(1, [int]($Stop - (Get-Date)).TotalMilliseconds))) { $p.Kill($true); return "$Mode took too long" }
    if ($p.ExitCode -or "$(Get-Content "$Log.txt" -Raw)" -notmatch 'Passed:\s+1\b') { return "$Mode failed, see $Log.txt" }
    Remove-Item "$Log.txt", "$Log.err"
}

function Wait-For([string]$What, [int]$Seconds, [scriptblock]$Test) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) { try { if (& $Test) { return } } catch { }; Start-Sleep 3 }
    throw "Not reached in $Seconds seconds: $What"
}

# Every public property of an object, one line each: path = value. Also the types, empty lists and errors while reading.
function Show($Value, [string]$Path, [int]$Depth = 0) {
    if ($null -eq $Value) { return "$Path = null" }
    $type = $Value.GetType()
    if ($Value -is [string]) { return "$Path = '$Value'" }
    if ($Value -is [datetime] -or $Value -is [datetimeoffset]) { return "$Path = $($Value.ToString('o'))" }
    if ($Value -is [enum]) { return "$Path = $($type.Name).$Value" }
    if ($type.IsValueType -and $type.Namespace -eq 'System' -or $Value -is [uri] -or $Value -is [version]) { return "$Path = $Value ($($type.Name))" }
    if ($type.Namespace -like 'Newtonsoft.*') { return "$Path = $($Value.ToString() -replace '\s+', ' ')" }
    if ($Depth -gt 12) { return "$Path = (deeper)" }
    if ($type.Name -eq 'PSCustomObject') { foreach ($p in $Value.PSObject.Properties) { Show $p.Value "$Path.$($p.Name)" ($Depth + 1) }; return }
    if ($Value -is [Collections.IDictionary]) {
        if ($Value.Count -eq 0) { return "$Path = {}" }
        foreach ($k in ($Value.Keys | Sort-Object { "$_" })) { Show $Value[$k] "$Path[$k]" ($Depth + 1) }
        return
    }
    if ($Value -is [Collections.IEnumerable]) {
        $i = 0; foreach ($x in $Value) { Show $x "$Path[$i]" ($Depth + 1); $i++ }
        if ($i -eq 0) { "$Path = []" }
        return
    }
    "$Path is $($type.FullName)"
    foreach ($p in ($type.GetProperties() | Where-Object { $_.GetIndexParameters().Length -eq 0 } | Sort-Object Name)) {
        try { $x = $p.GetValue($Value.PSObject.BaseObject, $null) } catch { "$Path.$($p.Name) = error: $($_.Exception.GetBaseException().Message)"; continue }
        Show $x "$Path.$($p.Name)" ($Depth + 1)
    }
}
