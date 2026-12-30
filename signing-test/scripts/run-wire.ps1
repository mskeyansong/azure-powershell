# Driver (PowerShell 7). For each SDK version, edition and variant: starts a loopback listener and a fresh child process,
# saves the raw requests, and recomputes every signature from them. Copy this folder before you run it: it writes ..\logs.
# When a child process fails or the number of requests is wrong, it saves the log of that run and stops.
param([string[]]$Sdks = @('old', 'fixed'), [string[]]$Editions = @('5.1', '7'), [string[]]$Variants = @('sdk'))
. "$PSScriptRoot\common.ps1"
. "$PSScriptRoot\recorder.ps1"
. "$PSScriptRoot\signature.ps1"
$null = New-Item -ItemType Directory -Force $Logs
$account = 'offlinetest'
# Keep even the logged base64 far shorter than a real key.
$key = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('test-only'))
$token = 'not-a-real-token-' + [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(12))
$rules = @(Import-Csv "$PSScriptRoot\requests.csv")
$ascii = [Text.Encoding]::ASCII
# A request without the parts that differ on every call: the request ids and the listener's port.
function Get-Stable([byte[]]$Raw) { ($ascii.GetString($Raw) -split "`r`n" | Where-Object { $_ -notmatch '^(client-request-id|x-ms-client-request-id|Host):' }) -join "`n" }

"account $account, fake key: $key"
$rows = foreach ($sdk in $Sdks) {
    foreach ($edition in $Editions) {
        $tokenAsIs = $null
        foreach ($variant in $Variants) {
            $rec = [OfflineSigning.Recorder]::new([string[]]$rules.Method, [string[]]$rules.Path, [string[]]$rules.Answers)
            try {
                $r = Invoke-Isolated -Edition $edition -Script "$PSScriptRoot\child-wire.ps1" -ExtraEnv @{
                    OFFLINE_KEY = $key; OFFLINE_ACCOUNT = $account; OFFLINE_TOKEN = $token; OFFLINE_URL = "http://127.0.0.1:$($rec.Port)"; OFFLINE_SDK = "$Work\sdk\$sdk"; OFFLINE_VARIANT = $variant }
                $raw = $rec.Requests; $notes = $rec.Notes
            }
            finally { $rec.Dispose() }
            $n = 0
            $log = "$Logs\wire-$sdk-ps$edition-$variant.txt"
            @("=== SDK $sdk, PowerShell $edition, variant $variant : exit $($r.ExitCode)$(if ($r.TimedOut) { ' TIMED OUT' })", $r.Output.TrimEnd(), $(if ($r.Error.Trim()) { "stderr: $($r.Error.Trim())" }),
                "listener: 127.0.0.1:$($rec.Port); remote addresses seen: $(if ($r.Remote) { $r.Remote -join ', ' } else { 'none' }); files left in the test home: $(if ($r.Files) { $r.Files -join ', ' } else { 'none' })",
                '', "--- $($raw.Count) raw requests, as received (account $account, fake key $key)") +
                @($raw | ForEach-Object { "##### $($notes[$n])"; $n++; $ascii.GetString($_).TrimEnd("`r", "`n") -replace "`r`n", "`n" }) | Out-File $log -Encoding utf8
            # What the child process really used: the transport of its clients, and every Azure.Core that it loaded.
            $used = @($r.Output -split '\r?\n' | Where-Object { $_ -match '^transport: |^ +Azure\.Core ' } | ForEach-Object { ($_ -replace '^transport: | <- .*').Trim() } | Select-Object -Unique) -join ', '
            Write-Host "$sdk, PowerShell $edition, $variant : exit $($r.ExitCode), $($raw.Count) requests, $used"
            if ($r.ExitCode -or $r.TimedOut) { throw "$sdk, PowerShell $edition, $variant : the child process failed. See $log" }
            if ($raw.Count -ne 31 -or ($r.Remote | Where-Object { $_ -notmatch '^(?:127\.0\.0\.1|::1|::ffff:127\.0\.0\.1):' })) { throw "Unexpected request count or non-loopback connection. See $log" }
            $wrong = @(foreach ($rule in $rules) {
                $want = ($rule.Answers -split ' ').Count
                $got = @($raw | Where-Object { $l = ($ascii.GetString($_) -split "`r`n")[0] -split ' '; $l[0] -eq $rule.Method -and ($l[1] -split '\?')[0] -match $rule.Path }).Count
                if ($got -ne $want) { "$($rule.Operation) ($($rule.Kind)) was sent $got times, expected $want" }
            })
            if ($wrong) { throw "$sdk, PowerShell $edition, $variant : $($wrong -join '; '). See $log" }
            $seen = @{}
            for ($i = 0; $i -lt $raw.Count; $i++) {
                $s = Get-SignedLength -Raw $raw[$i] -Account $account -Key $key
                $rule = $rules | Where-Object { $_.Method -eq $s.Method -and $s.Path -match $_.Path } | Select-Object -First 1
                $attempt = ++$seen["$($s.Method) $($s.Path)"]
                $right = $s.Right; $signed = $s.Signed
                if ($rule.Kind -eq 'token') {
                    # Right means left alone: the token is untouched, nothing of the key signing was added, and the request is the
                    # one that the SDK sends by itself. For the variant "sdk" that last part is always true, because it's compared
                    # with itself. Whether two SDK builds send the same request is in token.txt of run-fix.ps1.
                    $stable = Get-Stable $raw[$i]
                    if ($variant -eq 'sdk') { $tokenAsIs = $stable }
                    $signed = '(token)'
                    $right = $s.Authorization -ceq "Bearer $token" -and -not $s.Date -and $stable -ceq $tokenAsIs
                }
                [pscustomobject]@{ Sdk = $sdk; Edition = $edition; Variant = $variant; Kind = $rule.Kind; Command = $rule.Command; Operation = $rule.Operation; Attempt = $attempt; Answer = ($notes[$i] -split ' ')[-1]
                    Sent = $s.Wire; Signed = $signed; Right = $right; Body = $s.BodyBytes; ContentType = $s.ContentType; TransferEncoding = $s.TransferEncoding; Date = $s.Date; Request = "$($s.Method) $($s.Path)$(if ($s.Query) { "?$($s.Query)" })" }
            }
        }
    }
}
$rows | Export-Csv "$Logs\results.csv" -NoTypeInformation

function Count($Rows) { "$(@($Rows | Where-Object Right).Count) of $(@($Rows).Count)" }
'', 'Right = the signature matches when it is recomputed from the request as it arrived.'
$rows | Group-Object Variant, Sdk, Edition | ForEach-Object {
    $g = $_.Group
    $dates = @($g | Where-Object Kind -eq 'retry' | Group-Object Operation | ForEach-Object { @($_.Group.Date | Select-Object -Unique).Count })
    [pscustomobject]@{
        Variant = $g[0].Variant; SDK = $g[0].Sdk; PowerShell = $g[0].Edition
        'DELETE' = Count ($g | Where-Object Kind -eq 'DELETE'); 'POST, no body' = Count ($g | Where-Object Kind -eq 'POST')
        'DELETE sent/signed' = ($g | Where-Object Kind -eq 'DELETE' | ForEach-Object { "$($_.Sent)/$($_.Signed)" } | Select-Object -Unique) -join ', '
        'POST sent/signed' = ($g | Where-Object Kind -eq 'POST' | ForEach-Object { "$($_.Sent)/$($_.Signed)" } | Select-Object -Unique) -join ', '
        'Controls' = Count ($g | Where-Object Kind -eq 'control'); 'With conditions' = Count ($g | Where-Object Kind -eq 'conditions'); 'With every header' = Count ($g | Where-Object Kind -eq 'headers')
        '503+retry' = Count ($g | Where-Object Kind -eq 'retry'); 'New date on retry' = -not ($dates | Where-Object { $_ -ne 2 })
        'Token left alone' = -not ($g | Where-Object { $_.Kind -eq 'token' -and -not $_.Right })
    }
} | Format-Table -Property * -AutoSize | Out-String -Width 260
