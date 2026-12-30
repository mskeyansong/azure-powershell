# What has to come out of one run. sdk-tests.ps1 and summary.ps1 compare with it. "Old" is the code before the pull request, with
# its new tests. All numbers with the pull request are predictions, except the 266 and 300, which its author measured.
@{
    'main' = @{
        Signing  = 40 # 24 in SignsContentLength, 16 in WireContentLengthMatchesSignature
        Executed = 266 # 246 before the pull request, 16 wire cases, and one recorded test with two transports, each sync and async
        Ignored  = 300 # generated examples
        # The recorded tests that sign with a key
        Played   = 'SharedKeyEmptyPostEnablesJob', 'SharedKeyPostWithBodyCreatesPool', 'SharedKeyEmptyDeleteDeletesJobAndPool(False)', 'SharedKeyEmptyDeleteDeletesJobAndPool(True)'
        # The only cases that may fail on the old code. For POST, only the new check for a body fails: its signature was right.
        MustFail = @(
            'SignsContentLength("DELETE",null,False)', 'SignsContentLength("DELETE",null,True)'
            'SignsContentLength("POST",null,False)', 'SignsContentLength("POST",null,True)'
            'SignsContentLength("PUT",null,False)', 'SignsContentLength("PUT",null,True)'
            'WireContentLengthMatchesSignature("DELETE",False,False)', 'WireContentLengthMatchesSignature("DELETE",False,True)'
            'WireContentLengthMatchesSignature("DELETE",True,False)', 'WireContentLengthMatchesSignature("DELETE",True,True)'
            'WireContentLengthMatchesSignature("PUT",False,False)', 'WireContentLengthMatchesSignature("PUT",False,True)'
            'WireContentLengthMatchesSignature("PUT",True,False)', 'WireContentLengthMatchesSignature("PUT",True,True)'
        )
        Rows     = @(
            @('Jobs', 'success'),
            @('Signing tests, with the fix, net10.0', '40 passed, 0 failed, 0 skipped'),
            @('Signing tests, with the fix, net462', '40 passed, 0 failed, 0 skipped'),
            @('Signing tests, old code, net10.0', '26 passed, 14 failed, 0 skipped: SignsContentLength("DELETE",null,False), SignsContentLength("DELETE",null,True), SignsContentLength("POST",null,False), SignsContentLength("POST",null,True), SignsContentLength("PUT",null,False), ...'),
            @('Signing tests, old code, net462', '26 passed, 14 failed, 0 skipped: SignsContentLength("DELETE",null,False), SignsContentLength("DELETE",null,True), SignsContentLength("POST",null,False), SignsContentLength("POST",null,True), SignsContentLength("PUT",null,False), ...'),
            # Measured before on the old code: the three "old" rows. Now a POST has a body too, so it also keeps every header.
            @('Our test, old, PowerShell 5.1', 'DELETE 0 of 7 (0/blank), POST 13 of 13 (0/0), conditions 1 of 2, every header 0 of 2, 503+retry 2 of 4'),
            @('Our test, fixed, PowerShell 5.1', 'DELETE 7 of 7 (0/0), POST 13 of 13 (0/0), conditions 2 of 2, every header 2 of 2, 503+retry 4 of 4'),
            @('Our test, old, PowerShell 7', 'DELETE 7 of 7 (not sent/blank), POST 13 of 13 (0/0), conditions 2 of 2, every header 0 of 2, 503+retry 4 of 4'),
            @('Our test, fixed, PowerShell 7', 'DELETE 7 of 7 (0/0), POST 13 of 13 (0/0), conditions 2 of 2, every header 2 of 2, 503+retry 4 of 4'),
            @('Our test, old-netframework, PowerShell 5.1', 'DELETE 7 of 7 (not sent/blank), POST 13 of 13 (0/0), conditions 2 of 2, every header 0 of 2, 503+retry 4 of 4'),
            @('Our test, fixed-netframework, PowerShell 5.1', 'DELETE 7 of 7 (0/0), POST 13 of 13 (0/0), conditions 2 of 2, every header 2 of 2, 503+retry 4 of 4'),
            @('Our test, every run', '6 runs: 31 requests, controls 2 of 2, 2 dates for each retry, token left alone 1 of 1'),
            @('Our test, DELETEs and POSTs without a body, fixed SDK', '60 requests: length 0, body 0, no type, no encoding'),
            @('Our test, DELETE with a token is the same with and without the fix', '3 of 3'),
            @('Our test, really used, netstandard', '4 runs: exit 0, 31 requests, Azure.Core.Pipeline.HttpClientTransport, Azure.Core 1.65.1.0 [.NETStandard,Version=v2.0]'),
            @('Our test, really used, netframework', '2 runs: exit 0, 31 requests, Azure.Core.Pipeline.HttpWebRequestTransport, Azure.Core 1.65.1.0 [.NETFramework,Version=v4.7.2]'),
            @('Our test, checked again in Python, netstandard', '120 signatures: 106 right, 14 wrong, 0 with a wrong key'),
            @('Our test, checked again in Python, netframework', '60 signatures: 58 right, 2 wrong, 0 with a wrong key'),
            @('All tests, with the fix, net10.0', '266 passed, 0 failed, 300 skipped'),
            @('All tests, with the fix, net462', '266 passed, 0 failed, 300 skipped'),
            @('All tests, old code, net10.0', '252 passed, 14 failed, 300 skipped: SignsContentLength("DELETE",null,False), SignsContentLength("DELETE",null,True), SignsContentLength("POST",null,False), SignsContentLength("POST",null,True), SignsContentLength("PUT",null,False), ...'),
            @('All tests, old code, net462', '252 passed, 14 failed, 300 skipped: SignsContentLength("DELETE",null,False), SignsContentLength("DELETE",null,True), SignsContentLength("POST",null,False), SignsContentLength("POST",null,True), SignsContentLength("PUT",null,False), ...'),
            @('Tests that fail only with the fix', 'none'),
            @('dotnet format', '0 files changed')
        )
    }
}
