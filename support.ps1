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
