# One commit: builds Az.Accounts, Az.Batch and Az.Network with the repo's own build step, and runs its static analysis with the gate
# that turns a pull request red (check-error). From the script that our VM runs for the other branches.
param([Parameter(Mandatory)][ValidateSet('base', 'move', 'all50')][string]$Name)
$root = $PWD.Path
$tree = "$root\tree"
$out = (New-Item -ItemType Directory "$root\results").FullName
$clock = [Diagnostics.Stopwatch]::StartNew()
function Say($Text) { Write-Host $Text; Add-Content -LiteralPath "$out\summary.txt" -Value $Text }
$null = New-Item -ItemType Directory "$out\ci", "$out\by-hand"
Set-Content "$root\global.json" '{"sdk":{"version":"8.0.100","rollForward":"latestFeature","allowPrerelease":false}}'
Set-Location $tree
$sdk = dotnet --version
if ($sdk -notmatch '^8\.0\.') { throw "Expected SDK 8, got $sdk" }
Say "commit $(git rev-parse HEAD), $(@(git status --porcelain).Count) local changes, SDK $sdk, image $env:ImageVersion"

# The packages that the team's feed doesn't have yet come from nuget.org, and the SDK's test package from the branch.
$feed = "$tree\NuGet.Config"
[xml]$config = Get-Content -LiteralPath $feed -Raw
$source = $config.CreateElement('add')
$source.SetAttribute('key', 'nuget.org')
$source.SetAttribute('value', 'https://api.nuget.org/v3/index.json')
$null = $config.configuration.packageSources.AppendChild($source)
$new = -join ('Azure.Core', 'System.ClientModel', 'Microsoft.Identity.Client', 'Microsoft.Identity.Client.Extensions.Msal', 'Microsoft.Identity.Client.Broker',
    'Microsoft.Identity.Client.NativeInterop', 'System.Text.Json', 'System.Text.Encodings.Web', 'System.IO.Pipelines', 'Microsoft.Bcl.AsyncInterfaces' |
    ForEach-Object { "<package pattern=`"$_`"/>" })
$batch = if (Test-Path "$tree\tools\LocalFeed\Azure.Compute.Batch.*.nupkg") { '<packageSource key="local-feed"><package pattern="Azure.Compute.Batch"/></packageSource>' }
if (Test-Path "$tree\.github\package-test\released-sdk.txt") { $new += '<package pattern="Azure.Compute.Batch"/>' } # The released one, before the team's feed has it
$map = $config.CreateDocumentFragment()
$map.InnerXml = "<packageSourceMapping>$batch<packageSource key=`"nuget.org`">$new</packageSource><packageSource key=`"azure-powershell`"><package pattern=`"*`"/></packageSource></packageSourceMapping>"
$null = $config.DocumentElement.AppendChild($map)
$config.Save($feed)

# The variables of .azure-pipelines/powershell-core.yml. MSBuild reads them as properties.
$env:Configuration = 'Debug'; $env:TestFramework = 'net8.0'; $env:TestTarget = 'Test'
$env:DebugLocalBuildTasks = 'true'; $env:BuildAzPredictor = 'false'; $env:IsGenerateBased = 'False'
$env:EnableTestCoverage = 'true'; $env:TestCoverageLocation = "$tree/artifacts"
$env:PowerShellPlatform = 'PowerShell Core'; $env:AZURE_CLIENTS_SHOW_SECRETS_WARNING = 'true'
$env:MSBUILDDISABLENODEREUSE = '1'; $env:DOTNET_CLI_UI_LANGUAGE = 'en-US'; $env:DOTNET_NOLOGO = '1'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'; $env:POWERSHELL_TELEMETRY_OPTOUT = '1'
$null = New-Item -ItemType Directory "$root\modules"
foreach ($module in @('platyPS', '0.14.2'), @('PSScriptAnalyzer', '1.25.0')) { Save-Module -Name $module[0] -RequiredVersion $module[1] -Path "$root\modules" -Repository PSGallery -Force -ErrorAction Stop }
$env:PSModulePath = "$root\modules;$env:PSModulePath"

$artifacts = (New-Item -ItemType Directory "$tree\artifacts" -Force).FullName
Copy-Item "$root\scripts\changed\$Name.txt" "$artifacts\FilesChanged.txt"
$build = @{
    RepoRoot = $tree; Configuration = 'Debug'; PowerShellPlatform = $env:PowerShellPlatform; BuildReason = 'PullRequest'; Trigger = '0'
    FilesChangedOutputPath = "$artifacts\FilesChanged.txt"; SubTasksFilePath = "$artifacts\SubTasksFile.txt"
}
& .\.azure-pipelines\PipelineSteps\build-steps.ps1 @build *> "$out\build.txt"
$log = @(Get-Content "$artifacts\Build.log" -ErrorAction Ignore)
$log | Set-Content "$out\ci\Build.log"
$plan = Get-Content "$artifacts\PipelineResult\CIPlan.json" -Raw | ConvertFrom-Json
Say "changed files $(@(Get-Content "$artifacts\FilesChanged.txt").Count); plan: $(($plan.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value -join '+')" }) -join ' ')"
$built = Test-Path "$artifacts\Debug\Az.Batch\Microsoft.Azure.PowerShell.Cmdlets.Batch.dll"
Say "BUILD: module there $built, $(@($log -match ': error ').Count) errors, $(@($log -match ': warning ').Count) warnings, after $([int]$clock.Elapsed.TotalSeconds) s"
if (!$built) { Get-Content "$out\build.txt" -Tail 60; throw 'No module' }
Say "Az.Batch has Azure.Compute.Batch $((Get-Item "$artifacts\Debug\Az.Batch\Azure.Compute.Batch.dll").VersionInfo.ProductVersion)"

dotnet msbuild build.proj /t:GenerateHelp '/p:Configuration=Debug' *> "$out\help.txt"
$help = $LASTEXITCODE
Say "GENERATE HELP: exit $help, after $([int]$clock.Elapsed.TotalSeconds) s"
dotnet msbuild build.proj /t:StaticAnalysis '/p:Configuration=Debug' *> "$out\analysis.txt"
$gate = $LASTEXITCODE
Say "STATIC ANALYSIS with its gate, check-error: exit $gate, after $([int]$clock.Elapsed.TotalSeconds) s"
$results = "$artifacts\StaticAnalysisResults"
Get-ChildItem $results -File | Copy-Item -Destination "$out\ci"
$status = Get-Content "$artifacts\PipelineResult\PipelineResult.json" -Raw | ConvertFrom-Json
$states = foreach ($p in $status.PSObject.Properties) { foreach ($m in $p.Value.Details.Modules) { if ($m) { "$($p.Name) $($m.Module)=$($m.Status)" } } }
Say "status for the pull request: $($states -join ', ')"

# By hand, also what the plan leaves out
$dll = "$artifacts\StaticAnalysis\StaticAnalysis.Netcore.dll"
Get-ChildItem $results -File | Remove-Item
$codes = foreach ($a in 'dependency', 'signature', 'breaking-change', 'help', 'ux', 'cmdlet-diff') {
    dotnet $dll -p "$artifacts\Debug" -r $results --analyzers $a -u -m Batch *>> "$out\by-hand.txt"
    "$a $LASTEXITCODE"
}
Say "BY HAND: exit $($codes -join ', ')"
Get-ChildItem $results -File | Copy-Item -Destination "$out\by-hand"
Say "done after $([int]$clock.Elapsed.TotalSeconds) s"
if ($help -or $gate) { Get-Content "$out\analysis.txt" -Tail 40; exit 1 }
exit 0
