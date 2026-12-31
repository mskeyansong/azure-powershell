# Downloads the released package from nuget.org, checks its signature, and shows which commit and which packages it's made from and needs.
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = 'Stop'
$results = (New-Item -ItemType Directory -Force "$PSScriptRoot/../results").FullName
$file = "$PSScriptRoot/../released.nupkg"
Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/azure.compute.batch/$Version/azure.compute.batch.$Version.nupkg" -OutFile $file -MaximumRetryCount 3 -RetryIntervalSec 5
[IO.Compression.ZipFile]::ExtractToDirectory($file, "$PSScriptRoot/../released")
$about = ([xml](Get-Content "$PSScriptRoot/../released/Azure.Compute.Batch.nuspec" -Raw)).package.metadata
$lines = @("Azure.Compute.Batch $($about.version), SHA-256 $((Get-FileHash $file).Hash)", "from commit $($about.repository.commit)",
    "needs $(@($about.dependencies.group.dependency | ForEach-Object { "$($_.id) $($_.version)" } | Sort-Object -Unique) -join ', ')")
dotnet nuget verify --all $file 2>&1 | Tee-Object "$results/signature.txt" | Out-Host
$lines += "signature: $(if ($LASTEXITCODE) { "NOT VALID, exit $LASTEXITCODE" } else { 'valid' })"
$lines | Tee-Object "$results/released.txt" | Out-Host
if ($env:GITHUB_STEP_SUMMARY) { $lines | ForEach-Object { "- $_" } | Add-Content $env:GITHUB_STEP_SUMMARY }
if ($about.version -cne $Version -or $lines[-1] -notlike '*valid' -or $lines[-1] -like '*NOT*') { throw 'Not the right package' }
