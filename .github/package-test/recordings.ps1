# Dot-sourced by the workflow after green tests, for the branches under "Recordings" in branches.psd1.
# Makes the built test project work on another Windows machine, in C:\day\src\<branch>, with only the .NET 8 SDK: no source, no packages
# folder. It changes three files, in this checkout only, and nothing here signs in or sends anything.
function Edit-Source([string]$File, [string]$Pattern, [string]$New) {
    $text = [IO.File]::ReadAllText("$PWD\$File")
    if ([regex]::Matches($text, $Pattern).Count -ne 1) { throw "Not exactly once in ${File}: $Pattern" }
    [IO.File]::WriteAllText("$PWD\$File", [regex]::Replace($text, $Pattern, $New.Replace('$', '$$')))
}
$target = "C:\day\src\$branch"
$project = 'src\Batch\Batch.Test'
# Keep the signed upload link of an application package out of a recording.
$mask = 'JsonPathSanitizers.Add("$..accessSAS");'
Edit-Source tools\TestFx\Recorder\RecorderUtilities.cs ([regex]::Escape($mask)) ($mask + ' ' + $mask.Replace('accessSAS', 'storageUrl'))
# The one skipped test has no recording yet.
Edit-Source "$project\ScenarioTests\ComputeNodeTests.cs" '\[Fact\(Skip = "Not recorded yet[^"]*"\)\]' '[Fact]'
# TestFx reads and writes recordings in the folder where the project was built.
Edit-Source src\Az.Test.props ([regex]::Escape('$(MSBuildProjectDirectory)')) "$target\$project"

dotnet build "$project\Batch.Test.csproj" -c Debug --no-restore -m:2 -nr:false -p:UseSharedCompilation=false --nologo --tl:off `
    -p:CopyLocalLockFileAssemblies=true -p:TreatWarningsAsErrors=false '-clp:ErrorsOnly;DisableConsoleColor;ForceNoAlign' `
    2>&1 | Tee-Object -FilePath "$logs\recordings-build.log" | Out-Host
if ($LASTEXITCODE) { throw "build exit $LASTEXITCODE, see recordings-build.log" }
if (Test-Path -LiteralPath $target) { throw "Expected a fresh directory: $target" }
$null = New-Item -ItemType Directory -Path $target -Force
Copy-Item -LiteralPath "$root\global.json" -Destination $target
foreach ($folder in "$project\bin\Debug\net8.0", "$project\SessionRecords", 'artifacts\Debug\Az.Accounts', 'artifacts\Debug\Az.Batch', 'artifacts\Debug\Az.Network') {
    $null = New-Item -ItemType Directory -Path (Split-Path "$target\$folder") -Force
    Copy-Item -LiteralPath $folder -Destination "$target\$folder" -Recurse
}
$modules = "$target\artifacts\Debug"
$bin = "$target\$project\bin\Debug\net8.0"
foreach ($file in $test,'AzureRM.Resources.ps1','ScenarioTests\Common.ps1','ScenarioTests\ComputeNodeTests.ps1',
    'Resources\TestApplicationPackage.zip','Resources\BatchTestCert01.cer') {
    if (!(Test-Path -LiteralPath "$bin\$file" -PathType Leaf)) { throw "Missing test data: $file" }
}
# Without the paths to the packages folder, a missing file shows here and not on the other machine.
Remove-Item "$bin\*.runtimeconfig.dev.json"
Get-ChildItem -LiteralPath "$bin\runtimes" -Directory | Where-Object Name -notlike 'win*' | Remove-Item -Recurse

# Hide the originals: replay must use the relocated TestProjectPath, not the runner's checkout.
Block-TestEgress
$originalPath = $env:PSModulePath
$originalPackages = $env:NUGET_PACKAGES
Rename-Item -LiteralPath "$project\SessionRecords" -NewName SessionRecords.original
Push-Location $bin
try {
    $env:PSModulePath = "$modules;$PSHOME\Modules"
    $env:NUGET_PACKAGES = "$target\empty-packages"
    $version = dotnet --version
    if ($LASTEXITCODE -or $version -notmatch '^8\.0\.') { throw "Relocated SDK: $version" }
    dotnet vstest $test '--TestCaseFilter:FullyQualifiedName~ScenarioTests.PoolTests.' '--Blame:CollectHangDump;HangDumpType=None;TestTimeout=300s' `
        "--ResultsDirectory:$logs\recordings" -- RunConfiguration.TreatNoTestsAsError=true 2>&1 | Tee-Object "$logs\recordings-test.log" | Out-Host
    $status = $LASTEXITCODE
} finally {
    Pop-Location
    $env:NUGET_PACKAGES = $originalPackages
    $env:PSModulePath = $originalPath
    Rename-Item -LiteralPath "$project\SessionRecords.original" -NewName SessionRecords
}
if ($status) { throw "playback exit $status, see recordings-test.log" }
$size = (Get-ChildItem -LiteralPath $target -File -Recurse | Measure-Object Length -Sum).Sum / 1MB
Report ('Test project for recordings: {0:N0} MB, for {1}. The pool recordings play back there.' -f $size, $target)
Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "recordings=$target"
