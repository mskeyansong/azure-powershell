# What has to come out of one run. summary.ps1 compares with it. "Old" is the released 1.1.0, "fixed" is the DLL in our package.
@{
    Rows = @(
        @('Jobs', 'success'),
        @('Package, file', 'Azure.Compute.Batch.1.1.1-alpha.(yyyymmdd).1.nupkg'),
        @('Package, made from commit', '98a5e7957e6053df5f07f1936a2599c2cecf5b7d'),
        @('Package, needs', '.NETStandard2.0: Azure.Core 1.65.1; net8.0: Azure.Core 1.65.1; net10.0: Azure.Core 1.65.1'),
        @('Package, same DLL as in our test', 'yes'),
        @('The SDK''s own API check against 1.1.0', 'passed'),
        # Measured on Dec 30, on the code before the pull request and on its second commit.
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
        @('Our test, checked again in Python, netframework', '60 signatures: 58 right, 2 wrong, 0 with a wrong key')
    )
}
