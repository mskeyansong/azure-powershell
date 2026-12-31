# Dot-sourced by the driver. Recomputes the Batch shared-key signature of a recorded request, from the bytes on the wire
# only and from the public docs (https://learn.microsoft.com/rest/api/batchservice/authenticate-requests-to-the-azure-batch-service).
# It shares no code with the SDKs or with our policies. From signature.ps1 of the first test.
#   Right  : the signature matches when the length is taken from the request as it arrived (no header = a blank).
#   Signed : the length that was really signed. HMAC-SHA256 makes a match conclusive: only the signed text can match.
function Get-SignedLength {
    param([Parameter(Mandatory)][byte[]]$Raw, [Parameter(Mandatory)][string]$Account, [Parameter(Mandatory)][string]$Key)
    $text = [Text.Encoding]::ASCII.GetString($Raw)
    $split = $text.IndexOf("`r`n`r`n")
    $lines = $text.Substring(0, $split) -split "`r`n"
    $verb, $target, $null = $lines[0] -split ' '
    $h = [ordered]@{}
    foreach ($l in $lines | Select-Object -Skip 1) { $i = $l.IndexOf(':'); $n = $l.Substring(0, $i).Trim().ToLowerInvariant(); if ($h.Contains($n)) { throw "header sent twice: $n" }; $h[$n] = $l.Substring($i + 1).Trim() }
    $path, $query = $target -split '\?', 2
    $canonHeaders = -join ($h.Keys | Where-Object { $_ -like 'ocp-*' } | Sort-Object | ForEach-Object { "${_}:$($h[$_])`n" })
    $params = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($q in ($query -split '&' | Where-Object { $_ })) { $n, $v = $q -split '=', 2; $params[[Uri]::UnescapeDataString($n).ToLowerInvariant()] = [Uri]::UnescapeDataString($v) }
    $canonResource = "/$Account$path" + (-join ($params.GetEnumerator() | ForEach-Object { "`n$($_.Key):$($_.Value)" }))
    $hmac = [Security.Cryptography.HMACSHA256]::new([Convert]::FromBase64String($Key))
    $date = if ($h.Contains('ocp-date')) { '' } else { $h['date'] }
    $sign = { param($length)
        $toSign = (@($verb, $h['content-encoding'], $h['content-language'], $length, $h['content-md5'], $h['content-type'], $date,
                $h['if-modified-since'], $h['if-match'], $h['if-none-match'], $h['if-unmodified-since'], $h['range']) -join "`n") + "`n" + $canonHeaders + $canonResource
        "SharedKey ${Account}:" + [Convert]::ToBase64String($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($toSign)))
    }
    $wire = $h['content-length']
    $candidates = @('', '0') + @($wire | Where-Object { $_ -and $_ -ne '0' })
    $signed = @($candidates | Where-Object { (& $sign $_) -ceq $h['authorization'] } | ForEach-Object { if ($_ -eq '') { 'blank' } else { $_ } })
    [pscustomobject]@{
        Method = $verb; Path = $path; Query = $query; Wire = $(if ($null -eq $wire) { 'not sent' } else { $wire }); Signed = $(if ($signed) { $signed -join ' and ' } else { 'nothing matches' })
        Right = (& $sign "$wire") -ceq $h['authorization']; BodyBytes = $Raw.Length - $split - 4; TransferEncoding = $h['transfer-encoding']
        Date = $h['ocp-date']; Authorization = $h['authorization']; ContentType = $h['content-type']; Headers = $h
    }
}
