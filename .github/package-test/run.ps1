#Requires -Version 7.4
param(
    [Parameter(Mandatory)][string]$Branch, # A row of branches.psd1
    [Parameter(Mandatory)][string]$Build,
    [Parameter(Mandatory)][string]$AccountsBuild, # Az.Accounts from the same build
    [Parameter(Mandatory)][ValidatePattern('^1\.\d+\.\d+$')][string]$Core, # The Azure.Core of that build. It has to be the one that gets loaded
    [string]$Out = '.\package',
    [switch]$DisposableVM
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:POWERSHELL_TELEMETRY_OPTOUT = '1'
$env:POWERSHELL_UPDATECHECK = 'Off'
$clock = [Diagnostics.Stopwatch]::StartNew()
if (!$IsWindows -or ![Environment]::Is64BitProcess -or (!$DisposableVM -and $env:GITHUB_ACTIONS -ne 'true')) {
    throw 'Use a disposable x64 Windows runner or -DisposableVM on a fresh VM only.'
}
# Importing Az.Accounts leaves an empty AzureRmContext.json, also after the first job on the same VM. A sign-in fills it.
if ((Get-Item "$HOME\.Azure\AzureRmContext.json" -ErrorAction Ignore).Length -or (Test-Path "$HOME\.Azure\testcredentials.json")) {
    throw 'Use a fresh local account, without Azure credentials.'
}
if (Test-Path -LiteralPath $Out) { throw "Choose a new output directory: $Out" }
$work = (New-Item -ItemType Directory -Path $Out).FullName
$logs = (New-Item -ItemType Directory -Path "$work\logs").FullName
$Build = (Resolve-Path -LiteralPath $Build).Path
$AccountsBuild = (Resolve-Path -LiteralPath $AccountsBuild).Path
. "$PSScriptRoot\cases.ps1"
$table = Import-PowerShellDataFile "$PSScriptRoot\branches.psd1"
if (!$table.Branches[$Branch]) { throw "No row for '$Branch' in branches.psd1" }
$moved = @($table.Branches[$Branch] | Select-Object -Skip 3 | ForEach-Object {
    if (!$table.Moved.ContainsKey($_)) { throw "Unknown command group: $_" }
    $table.Moved[$_]
})

function Report([string]$Text) {
    Write-Host $Text
    Add-Content -LiteralPath "$logs\summary.txt" -Value $Text
    if ($env:GITHUB_STEP_SUMMARY) { Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Value $Text }
}

function Get-Release([string]$Name, [string]$Version, [string]$Folder, [string]$Sha512) {
    $archive = "$work\$Name.nupkg"
    $path = "$work\$Folder\$Name\$Version"
    Invoke-WebRequest "https://www.powershellgallery.com/api/v2/package/$Name/$Version" `
        -OutFile $archive -MaximumRetryCount 2 -RetryIntervalSec 3 -TimeoutSec 60
    if ((Get-FileHash $archive -Algorithm SHA512).Hash -ne $Sha512) { throw "Wrong Gallery hash: $Name $Version" }
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $path)
    # Remove only NuGet's envelope. These are not installed module files.
    foreach ($item in '_rels','package','[Content_Types].xml',"$Name.nuspec",'.signature.p7s') {
        $file = Join-Path $path $item
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force -Recurse }
    }
    if ((Import-PowerShellDataFile "$path\$Name.psd1").ModuleVersion -ne $Version) { throw "Wrong $Name version" }
    return $path
}

function Get-Files([string]$Path) {
    Get-ChildItem -LiteralPath $Path -File -Recurse -Force | ForEach-Object { $_.FullName.Substring($Path.Length+1) } | Sort-Object
}

# The released Az.Accounts has Azure.Core 1.64.0, but this SDK needs a newer one. So the new Az.Batch runs with the released files and
# the DLLs of the build, which has the update. Only FuzzySharp.dll stays the released one: just the release signs it, and Windows
# PowerShell refuses the one from NuGet.
function New-Accounts([string]$Released) {
    $new = "$work\accounts-new\Az.Accounts\5.5.5"
    $null = New-Item -ItemType Directory -Path (Split-Path $new)
    Copy-Item -LiteralPath $Released -Destination $new -Recurse
    $lines = foreach ($dll in Get-ChildItem -LiteralPath $new -File -Recurse -Filter *.dll | Where-Object Name -ne 'FuzzySharp.dll') {
        $name = $dll.FullName.Substring($new.Length + 1)
        $built = Join-Path $AccountsBuild $name
        if (!(Test-Path -LiteralPath $built)) { throw "The build of Az.Accounts has no $name" }
        $before = $dll.VersionInfo.FileVersion
        Copy-Item -LiteralPath $built -Destination $dll.FullName -Force
        $after = (Get-Item -LiteralPath $dll.FullName).VersionInfo.FileVersion
        "$name $before$(if ($after -ne $before) { " -> $after" })"
    }
    @('Az.Accounts for the new Az.Batch: the released 5.5.5 with the DLLs of the build. File versions:') + $lines | Tee-Object -FilePath "$logs\accounts.txt" | Out-Host
    $has = [Reflection.AssemblyName]::GetAssemblyName("$new\lib\netstandard2.0\Azure.Core.dll").Version.ToString(3)
    if ($has -ne $Core) { throw "The build has Azure.Core $has, not $Core" }
    # A newer Azure.Core can bring a library that the released files don't have.
    $more = @(Get-ChildItem -LiteralPath "$AccountsBuild\lib" -File -Recurse -Filter *.dll | ForEach-Object { $_.FullName.Substring($AccountsBuild.Length + 1) } |
        Where-Object { !(Test-Path -LiteralPath (Join-Path $new $_)) })
    foreach ($name in $more) {
        $to = Join-Path $new $name
        $null = New-Item -ItemType Directory -Path (Split-Path $to) -Force
        Copy-Item -LiteralPath (Join-Path $AccountsBuild $name) -Destination $to
    }
    if ($more) { Report "Added from the build of Az.Accounts, because the released files don't have it: $($more -join ', ')" }
}

function New-Package {
    $accounts = Get-Release Az.Accounts 5.5.5 accounts 'AD7F88EE80E3D3C774F7F172AE1160F1EDADB6BC92245C9DC51110FB46FD4C465248C734488E3AF446CCE0E3D924EE6A96FF115A20B031576DEAC844F835E78F'
    New-Accounts $accounts
    $old = Get-Release Az.Batch 4.1.3 release '2A47CE1A15202AAE79ACC8A49112947754535E254AEB96058492A6CD2DEF75B3EB3B7B9260FC42EDA24DCB3D51430871545C44ADF8DE8E3381CB00F379DCBF06'
    $new = (New-Item -ItemType Directory -Path "$work\stack\Az.Batch\4.1.3" -Force).FullName
    $manifest = Import-PowerShellDataFile "$Build\Az.Batch.psd1"
    $released = Import-PowerShellDataFile "$old\Az.Batch.psd1"
    $dlls = @($manifest.RequiredAssemblies) + @($manifest.NestedModules)
    if ($manifest.NestedModules -notcontains 'Microsoft.Azure.PowerShell.Cmdlets.Batch.dll' -or
        $manifest.RequiredAssemblies -notcontains 'Azure.Compute.Batch.dll' -or
        ($dlls -notmatch '^[\w.-]+\.dll$') -or (Compare-Object $released.CmdletsToExport $manifest.CmdletsToExport)) {
        throw 'Unexpected build manifest or cmdlet exports'
    }
    # Keep the Gallery loader, generated help and release-form manifest, not the Debug loader.
    # Every assembly (including both SDKs) must come from the Windows build, never from the test bin.
    foreach ($file in 'Az.Batch.psd1','Az.Batch.psm1','Microsoft.Azure.PowerShell.Cmdlets.Batch.dll-Help.xml') {
        Copy-Item -LiteralPath "$old\$file" -Destination $new
    }
    foreach ($file in $dlls + 'Batch.format.ps1xml') { Copy-Item -LiteralPath "$Build\$file" -Destination $new }
    if (($released.RequiredAssemblies -join ',') -cne ($manifest.RequiredAssemblies -join ',')) {
        $file = "$new\Az.Batch.psd1"
        $list = "RequiredAssemblies = '" + ($manifest.RequiredAssemblies -join "', '") + "'"
        $text = [IO.File]::ReadAllText($file) -replace '(?ms)^RequiredAssemblies = .*?(?=\r?\n\r?\n)', $list
        [IO.File]::WriteAllText($file, $text)
        if (((Import-PowerShellDataFile $file).RequiredAssemblies -join ',') -cne ($manifest.RequiredAssemblies -join ',')) {
            throw 'Failed to apply the build assembly list to the packaged manifest'
        }
    }
    $before = @(Get-Files $old)
    $after = @(Get-Files $new)
    $diff = @(Compare-Object $before $after -CaseSensitive)
    @(
        "Gallery Az.Batch 4.1.3 ($($before.Count) files)"; $before
        "Candidate ($($after.Count) files), SHA256"
        foreach ($name in $after) { "$((Get-FileHash -LiteralPath "$new\$name").Hash)  $name" }
        'File list differences (<= Gallery only, => candidate only)'
        if (!$diff) { 'none' } else { foreach ($d in $diff) { "$($d.SideIndicator) $($d.InputObject)" } }
    ) | Tee-Object -FilePath "$logs\files.txt" | Out-Host
    if ($diff | Where-Object { $_.SideIndicator -ne '=>' -or $_.InputObject -ne 'Azure.Compute.Batch.dll' }) {
        throw 'Unexpected shipped files. See files.txt.'
    }
    $sdk = [Reflection.AssemblyName]::GetAssemblyName("$new\Azure.Compute.Batch.dll").Version.ToString(3)
    if (!$keyFailures[0].PSObject.Properties[$sdk]) { throw "Add signing expectations for SDK $sdk before testing it" }
    Report "Released Az.Batch 4.1.3 with Az.Accounts 5.5.5, vs Windows build with its own Az.Accounts (Azure.Core $Core); $($dlls.Count) DLLs, $($diff.Count) file-list changes; SDK $sdk."
    return $sdk
}

function Block-Egress {
    if ($env:GITHUB_ACTIONS -eq 'true') { Set-NetFirewallProfile -All -Enabled True }
    $profiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore)
    if (!$profiles -or ($profiles | Where-Object { "$($_.Enabled)" -ne 'True' -or "$($_.AllowLocalFirewallRules)" -eq 'False' })) {
        throw 'Need Windows Firewall enabled on every profile and local block rules.'
    }
    # The same ranges as in the first job. Windows Firewall refuses a range that starts with ::1.
    foreach ($program in $engines.Values) {
        $rule = New-NetFirewallRule -Group $group -DisplayName "$group $program" -Profile Any -Program $program `
            -Direction Outbound -Action Block -Enabled True `
            -RemoteAddress '0.0.0.0-126.255.255.255','128.0.0.0-255.255.255.255','::2-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff'
        $active = Get-NetFirewallRule -PolicyStore ActiveStore -Name $rule.Name
        if ("$($active.Enabled)" -ne 'True' -or "$($active.Action)" -ne 'Block') { throw "Inactive rule for $program" }
    }
}

function New-LoopbackCertificate {
    # Azure.Core requires HTTPS for bearer tokens. Use real TLS, not a patched pipeline or a validation bypass.
    $rsa = [Security.Cryptography.RSA]::Create(2048)
    try {
        $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=127.0.0.1', $rsa,
            [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $san = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
        $san.AddIpAddress([Net.IPAddress]::Loopback)
        $req.CertificateExtensions.Add($san.Build())
        $req.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false,$false,0,$true))
        $eku = [Security.Cryptography.OidCollection]::new()
        $null = $eku.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'))
        $req.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($eku,$true))
        $now = [DateTimeOffset]::UtcNow
        $leaf = $req.CreateSelfSigned($now.AddMinutes(-1), $now.AddMinutes(30))
        # Schannel needs an associated key container. The reimported key is deleted on Dispose.
        return [Security.Cryptography.X509Certificates.X509Certificate2]::new($leaf.Export('Pfx'))
    } finally {
        if ($leaf) { $leaf.Dispose() }
        $rsa.Dispose()
    }
}

function Send-Text($Stream, [string]$Text) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $Stream.Write($bytes, 0, $bytes.Length)
}

function Read-Request($Stream) {
    # Latin-1 maps bytes one-to-one, including body bytes already buffered by ReadLine.
    $reader = [IO.StreamReader]::new($Stream, [Text.Encoding]::Latin1, $false, 4096, $true)
    $first = $reader.ReadLine()
    if ($first -cnotmatch '^([A-Z]+) (/[^ ?]+)\?([^ ]+) HTTP/1\.1$') { throw "Bad request line: $first" }
    $method, $path, $query = $Matches[1,2,3]
    $h = @{}
    while ($line = $reader.ReadLine()) {
        $name, $value = $line -split ':', 2
        if ($null -eq $value -or $h.ContainsKey($name)) { throw "Invalid or repeated header: $name" }
        $h[$name.ToLowerInvariant()] = $value.Trim()
    }
    if ($h.ContainsKey('transfer-encoding') -or ($h.ContainsKey('content-length') -and $h['content-length'] -notmatch '^(0|[1-9]\d{0,5})$')) {
        throw 'Unexpected HTTP framing'
    }
    if ($h.expect -eq '100-continue') { Send-Text $Stream "HTTP/1.1 100 Continue`r`n`r`n" }
    $length = [int]$h['content-length']
    $chars = [char[]]::new($length)
    if ($length -and $reader.ReadBlock($chars,0,$length) -ne $length) { throw 'Incomplete request body' }
    $body = [Text.UTF8Encoding]::new($false,$true).GetString([Text.Encoding]::Latin1.GetBytes($chars))
    $parameters = [Collections.Generic.SortedDictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($pair in $query.Split('&')) {
        $name, $value = $pair -split '=', 2
        if (!$name -or $null -eq $value) { throw 'Expected name=value query parameters' }
        $parameters.Add([Uri]::UnescapeDataString($name), [Uri]::UnescapeDataString($value))
    }
    [pscustomobject]@{ Method = $method; Path = $path; Query = $parameters; Headers = $h; Body = $body; First = $first }
}

function Get-Authentication($Request) {
    # Batch Shared Key, independently from the received verb, headers and escaped path.
    $h = $Request.Headers
    if ($h.authorization -ceq "Bearer $fakeToken" -and !$h.ContainsKey('ocp-date')) { return 'token' }
    if (!$h['ocp-date']) { return 'wrong' }
    $date = [DateTimeOffset]::ParseExact($h['ocp-date'], 'r', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
    if ([Math]::Abs(($date - [DateTimeOffset]::UtcNow).TotalMinutes) -gt 5) { return 'stale' }
    $ocp = -join ($h.Keys | Where-Object { $_ -like 'ocp-*' } | Sort-Object | ForEach-Object { "${_}:$($h[$_])`n" })
    $resource = "/$fakeAccount$($Request.Path)"
    foreach ($pair in $Request.Query.GetEnumerator()) { $resource += "`n$($pair.Key.ToLowerInvariant()):$($pair.Value)" }
    $wire = [string]$h['content-length']
    $hmac = [Security.Cryptography.HMACSHA256]::new($fakeKey)
    try {
        foreach ($length in $wire,'') {
            $fields = $Request.Method, $h['content-encoding'], $h['content-language'], $length, $h['content-md5'],
                $h['content-type'], '', $h['if-modified-since'], $h['if-match'], $h['if-none-match'], $h['if-unmodified-since'], $h['range']
            $text = ($fields -join "`n") + "`n" + $ocp + $resource
            $signature = [Convert]::ToBase64String($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)))
            if ($h.authorization -ceq "SharedKey ${fakeAccount}:$signature") {
                if ($length -ceq $wire) { return 'key' }
                if ($wire -ceq '0') { return 'signed-blank' }
            }
        }
        return 'wrong'
    } finally { $hmac.Dispose() }
}

function Test-SameJson([string]$Left, [string]$Right) {
    $options = [Text.Json.JsonDocumentOptions]::new()
    $a = [Text.Json.Nodes.JsonNode]::Parse($Left, $null, $options)
    $b = [Text.Json.Nodes.JsonNode]::Parse($Right, $null, $options)
    return [Text.Json.Nodes.JsonNode]::DeepEquals($a, $b)
}

function Assert-Request($Request, $Expected, [int]$Port) {
    $h = $Request.Headers
    if ($Request.Method -cne $Expected.Method -or $Request.Path -cne $Expected.Path -or $h.host -cne "127.0.0.1:$Port") {
        throw "Expected $($Expected.Method) $($Expected.Path) on loopback"
    }
    $query = @("api-version=$($Expected.Api)")
    if ($Expected.Query) { $query += $Expected.Query.Split('&') }
    $actual = @($Request.Query.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
    if (Compare-Object $query $actual -CaseSensitive) { throw "Expected query: $($query -join '&')" }
    if ($Expected.Body) {
        if ($h['content-type'] -notmatch '^application/json; *odata=minimalmetadata(; *charset=utf-8)?$' -or
            !(Test-SameJson $Expected.Body $Request.Body)) {
            throw "Wrong Content-Type or JSON: $($h['content-type']) $($Request.Body); expected $($Expected.Body)"
        }
    } elseif ($Request.Body -or $h.ContainsKey('content-type')) { throw 'Expected no body or Content-Type' }
    elseif ($Expected.Method -eq 'POST' -and $h['content-length'] -cne '0') { throw 'Expected Content-Length: 0' }
    if ($h.Keys -match '^(if-|range$|content-(encoding|language|md5)$|ocp-(?!date$|range$))' -or
        [string]$h['ocp-range'] -cne [string]$Expected.Range) { throw 'Unexpected conditional, range or content header' }
    if (!$h['client-request-id'] -or $h['user-agent'] -notmatch 'AzurePowerShell/') { throw 'Missing client request ID or PowerShell user agent' }
    $accept = if ($Expected.Path -like '*/files/*') { 'application/octet-stream' } else { 'application/json' }
    if ($Expected.Old -or $Expected.Method -eq 'HEAD') {
        if ($h['accept-language'] -cne 'en-US' -or $h.ContainsKey('return-client-request-id')) { throw 'Wrong language or return-client-request-id' }
    } elseif ($h['return-client-request-id'] -cne 'true' -or ($Expected.Method -eq 'GET' -and $h.accept -ne $accept)) {
        throw 'Missing SDK return-client-request-id or wrong Accept'
    }
    $track1 = $h['user-agent'] -like '*Microsoft.Azure.Batch.Protocol.BatchServiceClient/*'
    $track2 = $h['user-agent'] -like '*azsdk-net-Compute.Batch/*'
    if ($track1 -eq $track2 -or $track1 -ne $Expected.Old) { throw "Wrong or ambiguous SDK for $($Expected.Command)" }
    if ($track2 -and $h['user-agent'] -notmatch "azsdk-net-Compute\.Batch/$([regex]::Escape($sdk))[ -]") { throw "Expected Track 2 SDK $sdk" } # A test build has a suffix
}

function Send-Reply($Stream, $Request, $Expected, [bool]$Denied, [int]$Port, [bool]$BreakBody, [bool]$Large) {
    $status = if ($Denied) { 403 } else { $Expected.Status }
    $reason = @{ 200 = 'OK'; 201 = 'Created'; 202 = 'Accepted'; 204 = 'No Content'; 403 = 'Forbidden' }[$status]
    $body = $Expected.Answer.Replace('{port}', "$Port")
    $headers = @("HTTP/1.1 $status $reason", "Request-Id: $requestId", 'DataServiceVersion: 3.0', 'Connection: close')
    # Batch returns the client's ID on demand. Only the new SDK asks, but its errors must still show an empty ClientRequestId.
    if ($Request.Headers['return-client-request-id'] -ceq 'true') { $headers += "client-request-id: $($Request.Headers['client-request-id'])" }
    if ($Denied) {
        $body = '{"code":"AuthenticationFailed","message":{"lang":"en-US","value":"Offline denial."},"values":[{"key":"Reason","value":"Test."}]}'
        if ($Expected.Method -eq 'HEAD') { $body = '' }
    } elseif ($Large) {
        $headers += 'Content-Type: application/octet-stream', "Content-Length: $($largeBody.Length)"
        Send-Text $Stream (($headers -join "`r`n") + "`r`n`r`n")
        $count = if ($BreakBody) { $largeBody.Length / 2 } else { $largeBody.Length }
        $Stream.Write($largeBody, 0, $count)
        return "$status ($count bytes)"
    }
    if (!$Denied -and $Expected.Method -eq 'HEAD') {
        $headers += 'ocp-creation-time: Mon, 30 Nov 2026 07:00:00 GMT', 'Last-Modified: Mon, 30 Nov 2026 08:00:00 GMT',
            'ocp-batch-file-isdirectory: False', 'ocp-batch-file-mode: 0100644', 'Content-Type: text/plain',
            'ocp-batch-file-url: https%3A%2F%2F127.0.0.1%2Fjobs%2Fjob1%2Ftasks%2Ftask1%2Ffiles%2Fwd%2Fstdout.txt',
            "Content-Length: $($Expected.Fields['Properties.ContentLength'])"
    } elseif ($status -ne 204) {
        $headers += "Content-Length: $([Text.Encoding]::UTF8.GetByteCount([string]$body))"
        if (!$Denied -and $Expected.Range) { $headers += 'Content-Type: text/plain' }
        elseif ($body) { $headers += 'Content-Type: application/json;odata=minimalmetadata; charset=utf-8' }
    }
    # Close the first GET halfway through the range, keeping the full Content-Length.
    if ($BreakBody -and !$Denied) { $body = $body.Substring(0, $body.Length / 2) }
    Send-Text $Stream (($headers -join "`r`n") + "`r`n`r`n" + $body)
    return $status
}

function New-Plan([bool]$Released, [int]$Major, [string]$Auth) {
    $cases = @{}
    foreach ($case in Get-BatchCases $(if ($Released) { @() } else { $moved })) { $cases.Add($case.Id, $case) }
    $plan = @{}
    foreach ($case in $cases.Values) {
        $failure = $expectations[$case.Command]
        $bad = !$case.Old -and $Auth -eq 'key' -and ($failure -eq 'both' -or ($failure -eq 'desktop' -and $Major -eq 5))
        # Known bug of the released module: with a key on 5.1, the old SDK fails while it signs and sends nothing.
        $unsent = $case.Old -and $Auth -eq 'key' -and $Major -eq 5
        $before = if ($case.Before -is [string]) { $cases[$case.Before] } else { $case.Before }
        if ($case.Before -and !$before) { throw "Unknown case: $($case.Before)" }
        foreach ($phase in Get-Phases $case (!$case.Old)) {
            $route = @(if (!$unsent) { if ($before) { $before }; $case; if ($phase -like 'retry-*') { $case } })
            $plan["$($case.Id):$phase"] = [pscustomobject]@{
                Case = $case; Route = $route; Phase = $phase; BadSignature = $bad; Unsent = $unsent; Seen = 0; Row = $null
                Problems = [Collections.Generic.List[string]]::new()
            }
        }
    }
    return $plan
}

function Invoke-Exchange($Client, $Plan, [string]$Run, [string]$Auth, [int]$Port) {
    $Client.ReceiveTimeout = $Client.SendTimeout = 10000
    # Before the first command there's only the client's own HTTPS check. The client reports its result.
    $started = Test-Path -LiteralPath "$work\$Run.current"
    $stream = [Net.Security.SslStream]::new($Client.GetStream())
    try {
        try { $stream.AuthenticateAsServer($certificate, $false, [Security.Authentication.SslProtocols]::Tls12, $false) }
        catch {
            if ($started) { throw }
            Write-Host "HTTPS check of $Run, server side: $($_.Exception.GetBaseException().Message)"
        }
        if (!$started) { return }
        $id = [IO.File]::ReadAllText("$work\$Run.current")
        $entry = $Plan[$id]
        if (!$entry) { throw "Unknown case: $id" }
        try { $request = Read-Request $stream }
        catch {
            # One strange request must not hide the results of the other commands. Unlike a lost connection, 400 isn't retried.
            $entry.Seen++
            $entry.Problems.Add("Unreadable request: $($_.Exception.GetBaseException().Message)")
            Send-Text $stream "HTTP/1.1 400 Bad Request`r`nContent-Length: 0`r`nConnection: close`r`n`r`n"
            return
        }
        $entry.Seen++
        if ($entry.Seen -gt $entry.Route.Count) { $entry.Problems.Add("Extra request: $($request.First)") }
        $last = $entry.Seen -ge $entry.Route.Count
        $expected = if ($last) { $entry.Case } else { $entry.Route[$entry.Seen - 1] }
        $large = Test-LargeDownload $expected $entry.Phase
        if ($large) {
            $expected = $expected.PSObject.Copy()
            $expected.Range = ''
            if ($last -and $entry.Phase -eq 'retry-file' -and [IO.File]::ReadAllText("$work\$Run.download") -cne $previousText) {
                $entry.Problems.Add('Destination changed before retry')
            }
        }
        $want = if ($last -and $entry.BadSignature) { 'signed-blank' } else { $Auth }
        try { $actual = Get-Authentication $request }
        catch { $actual = 'invalid'; $entry.Problems.Add($_.Exception.Message) }
        if ($actual -cne $want) { $entry.Problems.Add("Expected $want, got $actual") }
        try { Assert-Request $request $expected $Port }
        catch { $entry.Problems.Add("$($request.First): $($_.Exception.Message)") }
        # The normal call enforces authentication. A second call injects the same denial
        # even for valid credentials. Setup requests must succeed on both passes.
        $denied = $actual -ne $Auth -or ($last -and $entry.Phase -eq 'denied')
        $breakBody = $entry.Phase -like 'retry-*' -and !$last -and $expected.Method -eq 'GET'
        $status = Send-Reply $stream $request $expected $denied $Port $breakBody $large
        if ($breakBody) { $status = "$status (half body)" }
        $length = $request.Headers['content-length']
        $range = $request.Headers['ocp-range']
        $media = $request.Headers['content-type']
        Add-Content -LiteralPath "$logs\$Run-wire.log" -Value "$id $($request.First) length=[$length] type=[$media] range=[$range] auth=$actual -> $status"
    } finally { $stream.Dispose() }
}

function Assert-Result($Entry) {
    $row = $Entry.Row
    $old = $Entry.Case.Old
    if (!$row) { throw 'No command result' }
    if ($Entry.Unsent) {
        # A save cannot start if its parameter factory's Get failed. Don't count a harness failure as a command error.
        $setup = $Entry.Case.Before -and $Entry.Case.Command -like 'Set-*'
        $known = '*Microsoft.Extensions.Primitives, Version=2.2.0.0*'
        if ($Entry.Seen -or $row.OutputCount -or
            ($setup -and ($row.Invoked -or $row.Error -or $row.Problem -notlike $known)) -or
            (!$setup -and (!$row.Invoked -or $row.Problem -or $row.Error.Cause -notlike $known))) {
            throw "Expected no request and the known error. Saw $($Entry.Seen) request(s). $($row.Problem) $($row.Error.Message)"
        }
        return
    }
    if ($row.Problem) { throw $row.Problem }
    $denied = $Entry.BadSignature -or $Entry.Phase -eq 'denied'
    if ($Entry.Seen -ne $Entry.Route.Count) {
        throw "Saw $($Entry.Seen) of $($Entry.Route.Count) requests. $($row.Error.Message)"
    }
    if ($denied) {
        if ($row.OutputCount -or $row.Error.Type -cne 'Microsoft.Azure.Batch.Common.BatchException' -or !$row.Error.Id) {
            throw "Expected only a BatchException. Got $($row.Error.Type): $($row.Error.Message)"
        }
        # The old SDK may miss the mixed-case Request-Id header. A moved command must show it.
        $expected = "HttpStatusCode: Forbidden`r`nStatusMessage: Forbidden`r`nClientRequestId: `r`nRequestId: $requestId`r`n"
        if ($Entry.Case.Method -ne 'HEAD') {
            $expected += "`r`nError code: AuthenticationFailed`r`nMessage: Offline denial.`r`nError details:`r`nReason: Test.`r`n"
        }
        if ($row.Error.Message -cne $expected -and (!$old -or $row.Error.Message -cne $expected.Replace($requestId,''))) {
            throw "Wrong error text: $($row.Error.Message)"
        }
        foreach ($field in 'Message','Details') {
            $row.Error.$field = $row.Error.$field.Replace("`r`nRequestId: $requestId`r`n", "`r`nRequestId: `r`n")
        }
    } elseif ($row.Error) { throw "$($row.Error.Type): $($row.Error.Message)" }
    if ($Entry.Case.Command -eq 'Get-AzBatchNodeFileContent') {
        if (Test-LargeDownload $Entry.Case $Entry.Phase) {
            if ($row.Bytes -ne $largeSize -or $row.SHA256 -cne $largeHash) {
                throw "Wrong large download: $($row.Bytes) bytes, SHA256 $($row.SHA256)"
            }
            return
        }
        $text = if (!$denied) { $fileText } elseif ($old) { '' } else { $previousText }
        if ($Entry.Phase -eq 'retry-stream') { $text = "X$fileText" }
        if ($null -eq $row.File -or $row.File -cne [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($text))) {
            throw 'Wrong bytes in destination file or stream'
        }
    }
}

function Invoke-Session([string]$Source, [int]$Major, [string]$Auth) {
    $run = "$Source-$Major-$Auth"
    $plan = New-Plan ($Source -eq 'release') $Major $Auth
    $sessions[$run] = $plan
    $server = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $child = $null
    Write-Host "Starting $run"
    try {
        $server.Start()
        $port = $server.LocalEndpoint.Port
        $env:BATCH_PACKAGE_RUN = $run
        $arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File `"$PSScriptRoot\client.ps1`" " +
            "-Work `"$work`" -AccountsFolder $(if ($Source -eq 'release') { 'accounts' } else { 'accounts-new' }) -Source $Source -Major $Major -Auth $Auth -Port $port -Core $Core"
        if ($Source -eq 'stack' -and $moved.Count) { $arguments += ' -ExpectTrack2' }
        if ($Source -eq 'stack' -and 'Get-AzBatchNodeFileContent' -in $moved) { $arguments += ' -RetryDownloads' }
        $child = Start-Process $engines[$Major] -ArgumentList $arguments -WorkingDirectory $work -PassThru -NoNewWindow `
            -RedirectStandardOutput "$logs\$run.log" -RedirectStandardError "$logs\$run.err"
        $null = $child.Handle
        $deadline = [DateTime]::UtcNow.AddSeconds(150)
        while (!$child.HasExited) {
            if ([DateTime]::UtcNow -gt $deadline) { throw "Timeout waiting for $run; see its last wire log entry." }
            if (!$server.Pending()) { Start-Sleep -Milliseconds 5; continue }
            $client = $server.AcceptTcpClient()
            try { Invoke-Exchange $client $plan $run $Auth $port }
            finally { $client.Dispose() }
        }
        $child.WaitForExit()
        Get-Content "$logs\$run.log","$logs\$run.err" | Out-Host
        # A failed check at the end of the client fails the run, but must not hide the results of its commands.
        if ($child.ExitCode -ne 0) { $runProblems.Add("$run exited $($child.ExitCode); see $run.err") }
        if (!(Test-Path -LiteralPath "$logs\$run.jsonl")) { throw "No results; see $run.err" }
        foreach ($line in [IO.File]::ReadLines("$logs\$run.jsonl")) {
            $row = ConvertFrom-Json -InputObject $line
            $entry = $plan[$row.Id]
            if (!$entry -or $entry.Row) { throw "Unexpected or duplicate result: $($row.Id)" }
            $entry.Row = $row
        }
        foreach ($entry in $plan.Values) {
            try { Assert-Result $entry }
            catch { $entry.Problems.Add($_.Exception.Message) }
        }
    } catch {
        $failure = "Line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.GetBaseException().Message)"
        Write-Host "FAILED: $run $failure"
        foreach ($entry in $plan.Values) { $entry.Problems.Add($failure) }
    } finally {
        $server.Stop()
        if ($child -and !$child.HasExited) { Stop-Process -Id $child.Id -Force }
        $env:BATCH_PACKAGE_RUN = $null
    }
}

function Compare-Results($Current, $Baseline) {
    if ($Current.Problems.Count -or $Baseline.Problems.Count) { return }
    $a = $Current.Row
    $b = $Baseline.Row
    foreach ($field in 'Type','Id','Category','Message','Details') {
        if ($a.Error.$field -cne $b.Error.$field) { $Current.Problems.Add("PowerShell error $field differs from release") }
    }
    if ($a.OutputCount -ne $b.OutputCount -or
        ($a.View -cne $b.View -and (!$a.View -or !$b.View -or !(Test-SameJson $a.View $b.View)))) {
        $Current.Problems.Add('Output differs from release; compare the matching .jsonl rows')
    }
}

function Show-Results {
    $failures = [Collections.Generic.List[string]]::new($runProblems)
    $right = 0
    Report ''
    Report 'OK includes the forced denial. SIG = expected 403 (sent 0, signed blank). KEY = old signing failure, nothing sent. GET = that failure stopped setup before the save. Yes = same output/errors for the same replies, allowing the request ID and preserved file.'
    Report ''
    Report '| Command | SDK | 5.1 key | 5.1 token | 7 key | 7 token | Same as released |'
    Report '|---|---|---|---|---|---|---|'
    foreach ($grouping in $specs | Group-Object Command | Sort-Object Name) {
        $cells = @()
        $parity = 'yes'
        foreach ($run in 'stack-5-key','stack-5-token','stack-7-key','stack-7-token') {
            $baseline = $sessions['release-7-' + $run.Split('-')[-1]]
            $cell = 'OK'
            foreach ($spec in $grouping.Group) {
                foreach ($phase in Get-Phases $spec (!$spec.Old)) {
                    $id = "$($spec.Id):$phase"
                    $entry = $sessions[$run][$id]
                    $ref = $baseline[$id]
                    if ($entry.BadSignature) {
                        if ($cell -ne 'FAIL') { $cell = 'SIG' }
                        if ($parity -ne 'FAIL') { $parity = 'except SIG' }
                        # The release key works. Compare the actual 403 with the release's injected 403.
                        $ref = $baseline["$($spec.Id):denied"]
                    }
                    # The release has the same bug on 5.1, but it runs on 7 only, where a key works. Nothing to compare.
                    if ($entry.Unsent) {
                        if ($cell -ne 'FAIL') { $cell = if ($entry.Row.Invoked) { 'KEY' } else { 'GET' } }
                        if ($parity -ne 'FAIL') { $parity = "except $cell" }
                    }
                    elseif ($phase -notlike 'retry-*') { Compare-Results $entry $ref }
                    if ($entry.Problems.Count) {
                        $failures.Add("$run $id : $($entry.Problems -join '; ')")
                        $cell = 'FAIL'
                        $parity = 'FAIL'
                    }
                    if ($baseline[$id] -and $baseline[$id].Problems.Count) {
                        $failures.Add("release-7-$($run.Split('-')[-1]) $id : $($baseline[$id].Problems -join '; ')")
                        $parity = 'FAIL'
                    }
                }
            }
            $cells += $cell
        }
        $new = $grouping.Name -in $moved
        if ($new -and $parity -eq 'yes' -and !($cells -ne 'OK')) { $right++ }
        Report "| $($grouping.Name) | $(if ($new) { 'new' } else { 'old' }) | $($cells -join ' | ') | $parity |"
    }
    Report ''
    Report "$right of $($moved.Count) moved commands work with a key and a token on both PowerShells."
    if ($Branch -eq '31' -and ($right -ne 31 -or $moved.Count -ne 31)) { $failures.Add('Branch 31 requires 31 of 31 on both PowerShells and both credentials.') }
    if ($failures.Count) {
        $failures | Sort-Object -Unique | Set-Content -LiteralPath "$logs\failures.txt"
        Get-Content "$logs\failures.txt" -TotalCount 12 | Out-Host
        throw 'Unexpected results; see failures.txt and the per-process logs.'
    }
    if ('Get-AzBatchNodeFileContent' -in $moved) {
        Report "Interrupted downloads passed on 5.1 and 7 with key and token: 20-byte range and $largeSize-byte file, both destinations, exactly two GETs. Large file SHA256 $largeHash."
    }
}

# What a customer sees who has this Az.Batch, but still the released Az.Accounts 5.5.5 with Azure.Core 1.64.0. Only for the record.
function Show-OldAccounts {
    Report "`nThis Az.Batch with the released Az.Accounts 5.5.5 (Azure.Core 1.64.0):"
    foreach ($major in 5, 7) {
        $lines = @(& $engines[$major] -NoLogo -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\old-accounts.ps1" -Work $work 2>&1 | ForEach-Object { "$_" })
        $lines | Set-Content -LiteralPath "$logs\old-accounts-$major.txt"
        $lines -match '^(PowerShell|OK|FAILS)' | ForEach-Object { Report "- $_" }
    }
}

$group = "Batch-Package-$([guid]::NewGuid())"
$engines = @{ 5 = (Get-Command powershell.exe -CommandType Application).Source; 7 = "$PSHOME\pwsh.exe" }
$sessions = @{}
$runProblems = [Collections.Generic.List[string]]::new()
$certificate = $public = $store = $null
$trusted = $false
try {
    $sdk = New-Package
    if ('Get-AzBatchNodeFileContent' -in $moved) {
        $largeBody = [byte[]]::new($largeSize)
        [Random]::new(42).NextBytes($largeBody)
        $largeHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($largeBody))
    }
    $specs = @(Get-BatchCases $moved)
    $expectations = @{}
    foreach ($row in $keyFailures) {
        if ($row.$sdk -notin 'both','desktop','ok') { throw "Unknown signing expectation for $($row.Command)" }
        $expectations.Add($row.Command, $row.$sdk)
    }
    $empty = @($specs | Where-Object { $_.Method -in 'POST','DELETE' -and !$_.Body } | ForEach-Object Command | Sort-Object -Unique)
    if ($specs.Count -ne 54 -or $empty.Count -ne 19 -or (Compare-Object $empty $keyFailures.Command)) {
        throw 'The empty POST/DELETE cases and signing table are out of sync'
    }
    if ($moved.Count -ne @($moved | Sort-Object -Unique).Count -or ($moved | Where-Object { $_ -notin $specs.Command })) {
        throw 'branches.psd1 names a duplicate command or a command without a case'
    }

    Block-Egress
    $certificate = New-LoopbackCertificate
    $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate.Export('Cert'))
    $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root','LocalMachine')
    $store.Open('ReadWrite')
    $store.Add($public)
    $trusted = $true
    foreach ($auth in 'key','token') {
        Invoke-Session release 7 $auth
        Invoke-Session stack 5 $auth
        Invoke-Session stack 7 $auth
    }
    Show-Results
    Show-OldAccounts
} catch {
    Report "`nFAILED: $($_.Exception.Message)"
    throw
} finally {
    try {
        if ($trusted) { $store.Remove($public) }
    } finally {
        if ($store) { $store.Dispose() }
        if ($public) { $public.Dispose() }
        if ($certificate) { $certificate.Dispose() }
        Get-NetFirewallRule -Group $group -ErrorAction SilentlyContinue | Remove-NetFirewallRule
        Report "`nElapsed: $($clock.Elapsed)"
    }
}
