# One run of the SDK's own tests, in the folder of the SDK. It fails unless exactly the expected cases ran and failed.
param(
    [Parameter(Mandatory)][ValidateSet('signing', 'all')][string]$Set,
    [Parameter(Mandatory)][ValidateSet('net10.0', 'net462')][string]$Framework
)
$PSNativeCommandUseErrorActionPreference = $false # Inspect the expected failing exit ourselves.
$want = (Import-PowerShellDataFile "$PSScriptRoot/expected.psd1").main
$filter = @(if ($Set -eq 'signing') { '--filter', 'FullyQualifiedName~BatchSharedKeySigningTests' })
# CI disables the automatic live re-record on a playback mismatch.
$env:TF_BUILD = 'True'
$env:AZURE_TEST_MODE = 'Playback'
$env:AZURE_DISABLE_AUTO_RECORDING = $env:AZURE_DISABLE_BOOTSTRAPPING = 'true'
$trx = "$env:OUT_DIR/$Set-$Framework.trx"
if (Test-Path $trx) { throw "Stale results: $trx" }
dotnet test "$env:PACKAGE_DIR/tests/Azure.Compute.Batch.Tests.csproj" -c Debug -f $Framework @filter --results-directory $env:OUT_DIR --logger "trx;LogFileName=$Set-$Framework.trx" --blame-hang-timeout 5m --blame-hang-dump-type none 2>&1 |
    Tee-Object "$env:OUT_DIR/$Set-$Framework.log"
$status = $LASTEXITCODE
if (!(Test-Path $trx -PathType Leaf)) { throw "No results (exit $status)." }

$product = if ($Framework -eq 'net462') { 'netstandard2.0' } else { $Framework }
$bin = 'artifacts/bin/Azure.Compute.Batch'
if ((Get-FileHash "$bin/Debug/$product/Azure.Compute.Batch.dll").Hash -ne
    (Get-FileHash "$bin.Tests/Debug/$Framework/Azure.Compute.Batch.dll").Hash) { throw 'Tests used the wrong Batch DLL.' }

$run = ([xml](Get-Content $trx -Raw)).TestRun
$rows = @($run.Results.UnitTestResult)
$old = $env:PART -eq 'old'
$outcomes = if ($old) { 'Failed' } else { 'Completed', 'Passed' }
$executed = if ($Set -eq 'signing') { $want.Signing } else { $want.Executed }
$skips = if ($Set -eq 'signing') { 0 } else { $want.Ignored }
$mustFail = [string[]]@(if ($old) { $want.MustFail })
$failed = @($rows | Where-Object outcome -eq 'Failed')
$failedNames = [string[]]@($failed | ForEach-Object testName)
$ignored = @($rows | Where-Object outcome -eq 'NotExecuted')
$signed = @($rows | Where-Object testName -cmatch '^(SignsContentLength|WireContentLengthMatchesSignature)\(')
# What an expected failure says: a wrong signature, a wrong length on the wire, or no body although there should be one
$reasons = 'SharedKey account:|Unexpected Content-Length on the wire|Expected: True\s+But was:\s+False'
if ($status -ne [int]$old -or $run.ResultSummary.outcome -notin $outcomes -or
    [int]$run.ResultSummary.Counters.executed -ne $executed -or $rows.Count -ne ($executed + $skips) -or
    @($rows.testId | Sort-Object -Unique).Count -ne $rows.Count -or
    @($rows | Where-Object outcome -notin 'Passed', 'Failed', 'NotExecuted').Count -or
    $ignored.Count -ne $skips -or ($ignored | Where-Object testName -cnotlike 'Example_BatchClient_*') -or
    @($signed.testName | Sort-Object -Unique).Count -ne $want.Signing -or
    $failedNames.Count -ne $mustFail.Count -or @($mustFail | Where-Object { $_ -cnotin $failedNames }).Count -or
    ($failed | Where-Object { $_.Output.ErrorInfo.Message -cnotmatch $reasons })) {
    throw "Unexpected exit ($status), run outcome, case, skip or assertion. See $trx"
}
if ($Set -eq 'all') {
    foreach ($name in $want.Played) {
        if (@($rows | Where-Object { $_.testName -ceq $name -and $_.outcome -eq 'Passed' }).Count -ne 2) { throw "Missing sync/async playback: $name" }
    }
}
exit 0
