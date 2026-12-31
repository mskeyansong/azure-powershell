#Requires -Version 7.4
# Test only, never to be merged. Each system builds Az.Accounts, Az.Batch and Az.Network from three sources and runs
# Batch's tests. The last job makes sure that no result is missing. The load checks (-Step Load) and the Accounts tests
# ran with the commit before this one and aren't repeated.
param([Parameter(Mandatory)][ValidateSet('Build', 'Load', 'Test', 'Verdict')][string]$Step)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$PSNativeCommandUseErrorActionPreference = $true
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'mskeyansong/azure-powershell' -or
    $env:GITHUB_REF -ne 'refs/heads/ci/sdk-core-platforms') { throw 'Runs only on a GitHub machine, for its own branch.' }

$root = $env:GITHUB_WORKSPACE
$results = Join-Path $root results
$systems = 'Windows', 'Linux', 'macOS'
$kinds = 'Build', 'Test'
$system = if ($IsWindows) { 'Windows' } elseif ($IsMacOS) { 'macOS' } else { 'Linux' }
$env:NUGET_PACKAGES = Join-Path $root packages
$env:RestoreConfigFile = Join-Path $root feeds.config

$change = '965da31654007a0ad54d3f704089e500fc85b4e4'
$variants = [ordered]@{
    'main'         = @{ Commit = '17421d17749f1ed7c9fff1c69d94e805ecfc7f04'; Core = '1.64.0'; Batch = '1.0.0'; Async = 'netstandard2.0'; Tests = 715 }
    'change'       = @{ Commit = $change; Core = '1.65.1'; Batch = '1.0.0'; Async = 'netstandard2.1'; Tests = 715 }
    'change-1.1.0' = @{ Commit = $change; Core = '1.65.1'; Batch = '1.1.0'; Async = 'netstandard2.1'; Tests = 719; BatchFrom = 'a6b5ffd2bba72b20cdfebe5bddcea9c3a9164d44' }
}
$testProjects = 'Batch.Test'

# The newest release of each version that the repo's release and live tests use, with the SHA256 from the official release.
# 7.6.7 is the control: async paging is known to fail there on main. If it doesn't, these checks can't see the problem.
$control = '7.6.7'
$shells = [ordered]@{
    '7.4.22' = @{
        Windows = '5f89f51860a1a3b07937945663afd7cbd44387361ff9985f5758939cb9bd6359'
        Linux   = '9de443bef974f219c98a33b0f4096aace7f30b42188f37a1b14c5da7e82c8a6a'
        macOS   = '09a7af0ec9ecac489725e9c22343c6ca33ee35d02a448f6ee20f596fdd2e2446'
    }
    '7.5.13' = @{
        Windows = '120b8f0b04f3b3f6e8c351ddbe568bf596cdca15eeb2ecb7e724060051a36d65'
        Linux   = 'e9256bfc6ac98fcbec97270e8a986577a7346a587837cc80d30595eef3c2546b'
        macOS   = '57b18193fb4038b115d2b0bfe284c275e471027cde1ad202e777febf2c7da58f'
    }
    '7.6.7'  = @{
        Windows = 'd2f952ebdbf24386cb8923553aa58e41a846db35a6155ea04c58142a4b16dbb7'
        Linux   = '6896f9e3a6b0a354bf470835a96da76d2f801cd50dcf047ad7c4563bf93bf431'
        macOS   = 'c354ca845cb81f9239bc0c6fbfd14256056400e4b269bd7a6373d113ad94c1e3'
    }
    '7.6.11' = @{
        Windows = '6be9b24d7675e053209e4c7a388f01524d95c8eb083523b45ee40523d91a463a'
        Linux   = '8c0150127a24e1d2058b725d205fde9c64217934f9ff7bb1b5e14ccc68a2d798'
        macOS   = '8d6eece785c833d39c28460c782dbf144b32036d408da5d9c763dca3b85d2a6c'
    }
    '7.7.1'  = @{
        Windows = '8f4c3878c8da9a5a599c23294fd585ab3c4269a4ec140cf18b7904cdca132a48'
        Linux   = 'a65a8c81e51dbc4d4f492c737b0a0c635444107748bfb470b04819932dde79eb'
        macOS   = 'd81d48109194f69b072c2bb518d6adabb5d9b5e7e29df81f1356ab426fb84d90'
    }
}
function Get-Shells($On) { $shells.Keys; if ($On -eq 'Windows') { '5.1' } }

# Results: one row for each check. "known" means that main fails too, in the same way. It gets reported, but it isn't caused by the change.
function Get-Expected($On, $Kind) {
    foreach ($name in $variants.Keys) {
        $items = switch ($Kind) {
            'Build' { 'modules', 'test projects' }
            'Load' { Get-Shells $On }
            'Test' { $testProjects }
        }
        foreach ($item in $items) { "$On | $Kind | $name | $item" }
    }
}
function Add-Row($Variant, $Item, $State, $Detail, $More) {
    $row = [ordered]@{ Key = "$system | $Step | $Variant | $Item"; State = $State; Detail = $Detail -replace '\s+', ' '; More = $More }
    ConvertTo-Json $row -Compress -Depth 5 | Add-Content (Join-Path $results "$system.jsonl")
    Write-Host "$($State.ToUpper()) | $($row.Key) | $($row.Detail)"
    if ($State -ne 'passed') { Write-Host "::$($State -eq 'known' ? 'warning' : 'error') title=$($row.Key)::$($row.Detail)" }
}
function Read-Rows { Get-ChildItem $results -Recurse -Filter *.jsonl | Get-Content | ForEach-Object { ConvertFrom-Json $_ } }
function Get-Problems($Rows, $Expected) {
    foreach ($key in $Expected) {
        $found = @($Rows | Where-Object Key -eq $key)
        if ($found.Count -ne 1) { "$key | $($found.Count) results instead of one" }
        elseif ($found[0].State -notin 'passed', 'known') { "$key | $($found[0].Detail)" }
    }
}
function Test-Built($Name, $Item) { [bool](Read-Rows | Where-Object { $_.Key -eq "$system | Build | $Name | $Item" -and $_.State -eq 'passed' }) }
function Show-Errors($Log) {
    if (!(Test-Path $Log)) { return }
    $lines = @(Select-String $Log -Pattern ':\s*error\b|Exception|Unhandled|aborted' | Select-Object -ExpandProperty Line -Unique -First 15)
    if (!$lines) { $lines = Get-Content $Log -Tail 25 }
    $lines | Out-Host
}
# Every case starts without the settings of the one before. This is a machine that is thrown away.
function Clear-AzProfile {
    foreach ($path in (Join-Path $HOME .Azure), (Join-Path ([Environment]::GetFolderPath('LocalApplicationData', 'DoNotVerify')) .IdentityService)) {
        if (Test-Path $path) { Remove-Item $path -Recurse -Force }
    }
}

function Get-Source($Name) {
    $variant = $variants[$Name]
    git init --quiet (Join-Path $root $Name)
    Set-Location (Join-Path $root $Name)
    git remote add origin "https://github.com/$env:GITHUB_REPOSITORY.git"
    git config remote.origin.promisor true
    git config remote.origin.partialclonefilter blob:none
    git config core.longpaths true
    git sparse-checkout set --cone src/Accounts src/Batch src/Network/Network src/Network/Network.Management.Sdk `
        src/Network/NetworkSecurityPerimeter.Autorest/custom src/Network/NetworkSecurityPerimeter.Autorest/utils generated/Network `
        src/lib src/shared tools/Az tools/AzPreview tools/BuildScripts tools/LocalFeed tools/StaticAnalysis tools/TestFx tools/Tools.Common tools/VersionController
    # The Batch commit gets checked out first, because git restore can't use files that it has to fetch itself.
    foreach ($commit in $variant.BatchFrom, $variant.Commit | Where-Object { $_ }) {
        git fetch --quiet --no-tags --depth 1 --filter=blob:none origin $commit
        git checkout --quiet --detach $commit
    }
    if ($variant.BatchFrom) {
        git restore "--source=$($variant.BatchFrom)" --staged --worktree -- src/Batch
        git diff --quiet --cached $variant.BatchFrom -- src/Batch
    }
}

# The script that the repo's CI builds with. Then the same cleaning as before a release.
function Build-Modules($Name, $Log) {
    # It ignores exit codes, so they are kept here. It also builds a release tool that the modules don't need.
    $PSNativeCommandUseErrorActionPreference = $false
    $exe = (Get-Command dotnet -CommandType Application -TotalCount 1).Source
    $failed = [Collections.Generic.List[string]]::new()
    function dotnet { & $exe @args; if ($LASTEXITCODE) { $failed.Add("dotnet $args") } }
    & ./tools/BuildScripts/BuildModules.ps1 -RepoRoot $PWD.Path -Configuration Debug -TargetModule Batch, Network *> $Log
    if ($failed -match 'Azure\.PowerShell\.sln' -or (Select-String ./artifacts/Build.log -Pattern ':\s*error\s' -Quiet)) { throw 'The build failed.' }

    $modules = (New-Item -ItemType Directory ./artifacts/Smoke).FullName
    Copy-Item ./artifacts/Debug/Az.Accounts, ./artifacts/Debug/Az.Batch $modules -Recurse
    & ./tools/CleanupBuild.ps1 -BuildConfig Smoke *>> $Log
    Import-Module ./tools/PublishModules.psm1 -Function Add-PSM1Dependency, Remove-ModuleDependencies -Force
    foreach ($module in 'Az.Accounts', 'Az.Batch') {
        $manifest = Join-Path $modules $module "$module.psd1"
        Add-PSM1Dependency -Path $manifest
        Remove-ModuleDependencies -Path $manifest
        if (!(Test-Path (Join-Path $modules $module "$module.psm1"))) { throw "$module.psm1 is missing." }
    }
    Remove-Module PublishModules

    if (Get-ChildItem (Join-Path $modules Az.Batch) -Recurse -Include Azure.Core.dll, Microsoft.Bcl.AsyncInterfaces.dll) { throw 'Az.Batch has its own copy of a shared library.' }
    $shared = @('netstandard2.0', 'netstandard2.1' | ForEach-Object { Join-Path $PWD.Path src lib $_ } | Where-Object { Test-Path $_ } | Get-ChildItem -Filter *.dll)
    foreach ($dll in $shared) {
        $copy = Join-Path $modules Az.Accounts lib $dll.Directory.Name $dll.Name
        if ((Get-FileHash $dll.FullName).Hash -ne (Get-FileHash $copy).Hash) { throw "$copy isn't the file from src/lib." }
    }
    # For the comparison between the systems. Each machine compiles the repo's own libraries, so only their names have to match.
    Get-ChildItem $modules -Recurse -File | ForEach-Object {
        $path = [IO.Path]::GetRelativePath($modules, $_.FullName).Replace('\', '/')
        if ($_.Extension -eq '.dll' -and $_.Name -notlike 'Microsoft.Azure.PowerShell.*') { "$path $((Get-FileHash $_.FullName).Hash)" } else { $path }
    } | Set-Content (Join-Path $results "$system-$Name-files.txt")
    "$(git rev-parse HEAD), .NET SDK $(dotnet --version), $($shared.Count) shared libraries are the files from src/lib$($failed | ForEach-Object { ", failed: $_" })"
}

function Get-File($Uri, $Name, $Sha256) {
    $file = Join-Path $root $Name
    Invoke-WebRequest $Uri -OutFile $file -MaximumRetryCount 4 -RetryIntervalSec 5
    if ($Sha256 -and (Get-FileHash $file).Hash -ne $Sha256) { throw "$Name has the wrong SHA256." }
    $file
}
function Get-PowerShell($Version) {
    $name = switch ($system) {
        'Windows' { "PowerShell-$Version-win-x64.zip" }
        'Linux' { "powershell-$Version-linux-x64.tar.gz" }
        'macOS' { "powershell-$Version-osx-x64.tar.gz" }
    }
    $archive = Get-File "https://github.com/PowerShell/PowerShell/releases/download/v$Version/$name" $name $shells[$Version][$system]
    $folder = (New-Item -ItemType Directory (Join-Path $root shells $Version)).FullName
    if ($IsWindows) {
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $folder)
        return Join-Path $folder pwsh.exe
    }
    tar -xzf $archive -C $folder
    chmod +x (Join-Path $folder pwsh)
    Join-Path $folder pwsh
}
# Windows PowerShell refuses the delay-signed FuzzySharp.dll of a Debug build. The released module has the same file, signed.
function Get-SignedFuzzySharp {
    $package = Get-File 'https://www.powershellgallery.com/api/v2/package/Az.Accounts/5.5.5' Az.Accounts.5.5.5.zip
    $dll = Join-Path $root FuzzySharp.dll
    $zip = [IO.Compression.ZipFile]::OpenRead($package)
    try { [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry('FuzzySharp.dll'), $dll) } finally { $zip.Dispose() }
    if ((Get-FileHash $dll).Hash -ne '1505D5AB2DE9B8981F51C817D62D7A43F18A031155EF0221496CBECDD0650BFE') { throw 'FuzzySharp.dll has the wrong SHA256.' }
    $dll
}

function Invoke-Probe($Name, $Version, $Exe) {
    $variant = $variants[$Name]
    $async = if ($Version -eq '5.1') { 'netstandard2.0' } else { $variant.Async }
    Clear-AzProfile
    $info = [Diagnostics.ProcessStartInfo]::new($Exe)
    $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    # Nothing listens on this port, so no request can leave the machine.
    foreach ($proxy in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY') { $info.Environment[$proxy] = 'http://127.0.0.1:9' }
    $options = @('-NoLogo', '-NoProfile', '-NonInteractive') + @(if ($IsWindows) { '-ExecutionPolicy', 'Bypass' }) +
        @('-File', (Join-Path $PSScriptRoot Probe.ps1), (Join-Path $root $Name artifacts Smoke), $Version, $variant.Core, $variant.Batch, $async)
    foreach ($option in $options) { $info.ArgumentList.Add($option) }
    $process = [Diagnostics.Process]::Start($info)
    $output = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    $inTime = $process.WaitForExit(180000)
    if (!$inTime) { $process.Kill($true) }
    $process.WaitForExit()
    $text = $output.GetAwaiter().GetResult() + $errors.GetAwaiter().GetResult()
    Set-Content (Join-Path $results "$system-$Name-$Version.txt") $text
    if (!$inTime) { throw 'Stopped after three minutes.' }
    $lines = @($text -split '\r?\n' -like 'RESULT {*')
    if ($lines.Count -ne 1) { throw "No result, exit code $($process.ExitCode): $($text.Substring(0, [Math]::Min(500, $text.Length)))" }
    $found = ConvertFrom-Json $lines[0].Substring(7)
    if ($found.Ok -ne ($process.ExitCode -eq 0)) { throw "The result and exit code $($process.ExitCode) don't match." }
    $found
}

# What failed, without the ids, numbers and folders that are different in every run.
function Get-Cause($Row) {
    $text = "$($Row.Output.ErrorInfo.Message)".Replace($root, '') -replace '[\\/](main|change(-1\.1\.0)?)[\\/]', '/' -replace '[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}', '<id>' -replace '\d+', '#' -replace '\s+', ' '
    "$($text.Substring(0, [Math]::Min(400, $text.Length))) at $([regex]::Match("$($Row.Output.ErrorInfo.StackTrace)", '[^\\/\s]+\.cs:line \d+').Value)"
}
function Read-Trx($Path) {
    $run = ([xml](Get-Content $Path -Raw)).TestRun
    $rows = @($run.Results.UnitTestResult | Where-Object { $_ })
    $tests = @{}
    foreach ($row in $rows) {
        $outcome = $row.outcome -eq 'Failed' ? "Failed: $(Get-Cause $row)" : $row.outcome
        $tests[$row.testName] = (@($tests[$row.testName]) + $outcome | Where-Object { $_ } | Sort-Object) -join ' + '
    }
    $passed, $failed, $skipped = 'Passed', 'Failed', 'NotExecuted' | ForEach-Object { $outcome = $_; @($rows | Where-Object outcome -eq $outcome).Count }
    [pscustomobject]@{
        Tests = $tests; Total = $rows.Count; Passed = $passed; Failed = $failed; Skipped = $skipped
        Complete = $passed -and $rows.Count -eq [int]$run.ResultSummary.Counters.total -and $rows.Count -eq $passed + $failed + $skipped
        Text = "$($rows.Count) tests: $passed passed, $failed failed, $skipped skipped"
    }
}
# A test that passes on main has to pass with the change. If it fails on both, it has to fail in the same way.
function Compare-Runs($Main, $Change) {
    foreach ($test in @($Main.Keys) + @($Change.Keys) | Sort-Object -Unique) {
        $before, $after = $Main[$test], $Change[$test]
        $verdict = if ($after -eq $before) { if ($after -match 'Failed: ') { 'fails on main too' } }
            elseif (!$after) { 'worse: missing' }
            elseif ($after -match 'Failed: ') { $before -match 'Failed: ' ? 'worse: fails in another way than on main' : 'worse: fails only with the change' }
            elseif ($before -match 'Failed: ') { 'fails only on main' }
            elseif ($before) { 'worse: passed on main' }
        if ($verdict) { [pscustomobject]@{ Test = $test; Verdict = $verdict; Main = $before; Change = $after } }
    }
}
# The command and the filter of the repo's CI, one project at a time.
function Invoke-Tests($Name, $Project) {
    $PSNativeCommandUseErrorActionPreference = $false
    Clear-AzProfile
    Set-Location (Join-Path $root $Name)
    $env:PSModulePath = (Join-Path $PWD.Path artifacts Debug) + [IO.Path]::PathSeparator + (Join-Path $PSHOME Modules)
    $file = "$system-$Name-$Project"
    $log = Join-Path $results "$file.log"
    dotnet test (Join-Path src Batch $Project "$Project.csproj") --no-build --configuration Debug --framework net8.0 `
        --filter 'AcceptanceType=CheckIn&RunType!=DesktopOnly' --results-directory $results --logger "trx;LogFileName=$file.trx" `
        --blame-hang-timeout 5m --blame-hang-dump-type none -- RunConfiguration.TreatNoTestsAsError=true *> $log
    $code = $LASTEXITCODE
    if (!(Test-Path (Join-Path $results "$file.trx"))) { Show-Errors $log; throw "No test results, exit code $code." }
    $run = Read-Trx (Join-Path $results "$file.trx")
    if (!$run.Complete -or $run.Total -ne $variants[$Name].Tests -or ($code -eq 0) -ne ($run.Failed -eq 0) -or
        (Select-String $log -Pattern 'run was aborted|Test Run Aborted|host process crashed' -Quiet)) { Show-Errors $log; throw "Incomplete, exit code ${code}: $($run.Text), expected $($variants[$Name].Tests)" }
    $run
}

switch ($Step) {
    'Build' {
        $null = New-Item -ItemType Directory $results
        Set-Content (Join-Path $root global.json) '{"sdk":{"version":"8.0.100","rollForward":"latestFeature","allowPrerelease":false}}'
        # The repo's feed doesn't have the new versions yet. Only these libraries come from nuget.org.
        $new = 'Azure.Compute.Batch', 'Azure.Core', 'Microsoft.Bcl.AsyncInterfaces', 'Microsoft.Identity.Client', 'Microsoft.Identity.Client.Broker',
            'Microsoft.Identity.Client.Extensions.Msal', 'Microsoft.Identity.Client.NativeInterop', 'System.ClientModel', 'System.IO.Pipelines',
            'System.Text.Encodings.Web', 'System.Text.Json'
        Set-Content $env:RestoreConfigFile @"
<configuration>
  <packageSources><clear />
    <add key="azure-powershell" value="https://pkgs.dev.azure.com/azclitools/public/_packaging/azure-powershell/nuget/v3/index.json" />
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
  </packageSources>
  <packageSourceMapping>
    <packageSource key="azure-powershell"><package pattern="*" /></packageSource>
    <packageSource key="nuget.org">$(-join ($new | ForEach-Object { "<package pattern=`"$_`" />" }))</packageSource>
  </packageSourceMapping>
</configuration>
"@
        foreach ($name in $variants.Keys) {
            $log = Join-Path $results "$system-$name-modules.log"
            try {
                Get-Source $name
                Add-Row $name modules passed (Build-Modules $name $log)
            } catch { Show-Errors $log; Add-Row $name modules failed "$_" }
            $log = Join-Path $results "$system-$name-tests.log"
            try {
                Set-Location (Join-Path $root $name)
                dotnet build ./artifacts/Azure.PowerShell.Test.sln --configuration Debug *> $log
                # Batch's scenario tests import these modules.
                foreach ($file in 'src/Batch/Batch.Test/bin/Debug/net8.0/*.Batch.Test.dll', 'artifacts/Debug/Az.Accounts/Az.Accounts.psd1',
                    'artifacts/Debug/Az.Batch/Az.Batch.psd1', 'artifacts/Debug/Az.Network/Az.Network.psd1',
                    'artifacts/Debug/Az.Network/NetworkSecurityPerimeter.Autorest/bin/Az.NetworkSecurityPerimeter.private.dll') {
                    if (!(Test-Path $file)) { throw "$file is missing." }
                }
                Add-Row $name 'test projects' passed 'Accounts and Batch'
            } catch { Show-Errors $log; Add-Row $name 'test projects' failed "$_" }
        }
    }
    'Load' {
        $ready = @{}
        foreach ($version in Get-Shells $system) {
            try {
                if ($version -eq '5.1') { $signed = Get-SignedFuzzySharp }
                $ready[$version] = if ($version -eq '5.1') { Join-Path $env:SystemRoot System32 WindowsPowerShell v1.0 powershell.exe } else { Get-PowerShell $version }
            } catch { Write-Host "PowerShell $version isn't ready: $_" }
        }
        foreach ($name in $variants.Keys) {
            foreach ($version in Get-Shells $system) {
                try {
                    if (!(Test-Built $name modules)) { throw 'Not run, because the modules were not built.' }
                    if (!$ready[$version]) { throw 'Not run, because this PowerShell could not be prepared.' }
                    if ($version -eq '5.1') {
                        $debug = Join-Path $root $name artifacts Smoke Az.Accounts FuzzySharp.dll
                        if ([Reflection.AssemblyName]::GetAssemblyName($debug).FullName -ne [Reflection.AssemblyName]::GetAssemblyName($signed).FullName) { throw 'Different FuzzySharp.dll.' }
                        Copy-Item $signed $debug -Force
                    }
                    $found = Invoke-Probe $name $version $ready[$version]
                    $known = $name -eq 'main' -and $found.Stage -eq 'GetPoolsAsync' -and $found.Error -like 'TypeLoadException*AsPages*'
                    $state = if ($found.Ok) { 'passed' } elseif ($known) { 'known' } else { 'failed' }
                    $detail = if ($found.Ok) { "AsPages uses the type from $($found.Owner)" } else { "$($found.Stage): $($found.Error)" }
                    if ($name -eq 'main' -and $version -eq $control -and !$known) { $state = 'failed'; $detail = "The control didn't fail as expected. $detail" }
                    Add-Row $name $version $state "$detail [$($found.Copies -join '; ')] $($found.Runtime)$($found.Warnings | ForEach-Object { "; warning: $_" })" $found
                } catch { Add-Row $name $version failed "$_" }
            }
        }
    }
    'Test' {
        $onMain = @{}
        foreach ($name in $variants.Keys) {
            foreach ($project in $testProjects) {
                try {
                    if (!(Test-Built $name 'test projects')) { throw 'Not run, because the test projects were not built.' }
                    $run = Invoke-Tests $name $project
                    if ($name -eq 'main') {
                        $onMain[$project] = $run
                        $failures = @($run.Tests.GetEnumerator() | Where-Object Value -match 'Failed: ' | ForEach-Object { [pscustomobject]@{ Test = $_.Key; Verdict = 'fails on main'; Main = $_.Value } })
                        # Earlier runs of main had no failures on Windows and Linux. One there means that this setup is wrong.
                        $state = if (!$failures) { 'passed' } elseif ($system -eq 'macOS') { 'known' } else { 'failed' }
                        Add-Row $name $project $state $run.Text $failures
                    } else {
                        if (!$onMain[$project]) { throw "$($run.Text). Nothing to compare with, because main has no complete result." }
                        $differences = @(Compare-Runs $onMain[$project].Tests $run.Tests)
                        # Batch SDK 1.1.0 comes with its own tests, so there it's enough that nothing fails.
                        if ($name -eq 'change-1.1.0') { $differences = @($differences | Where-Object Verdict -notin 'worse: missing', 'worse: passed on main') }
                        $state = if ($differences.Verdict -like 'worse*') { 'failed' } elseif ($run.Failed) { 'known' } else { 'passed' }
                        $counts = $differences | Group-Object Verdict | ForEach-Object { ", $($_.Count) $($_.Name)" }
                        Add-Row $name $project $state "$($run.Text)$(-join $counts)" $differences
                    }
                    if ($run.Failed) { (Read-Rows)[-1].More | Format-List | Out-String -Width 1000 | Out-Host }
                } catch { Add-Row $name $project failed "$_" }
            }
        }
    }
    'Verdict' {
        $rows = @(Read-Rows)
        $report = @(
            foreach ($kind in $kinds) {
                "## $kind", '', "| Check | Source | $($systems -join ' | ') |", "|---|---|$('---|' * $systems.Count)"
                $keys = foreach ($on in $systems) { Get-Expected $on $kind }
                foreach ($line in $keys -replace '^\w+ \| ' | Select-Object -Unique) {
                    $null, $name, $item = $line -split ' \| '
                    $cells = foreach ($on in $systems) {
                        $row = @($rows | Where-Object Key -eq "$on | $line")
                        if ($row) { "**$($row.State -join ', ')** $($row.Detail -join ', ')".Replace('|', '/') } elseif ("$on | $line" -in $keys) { '**missing**' } else { '-' }
                    }
                    "| $item | $name | $($cells -join ' | ') |"
                }
                ''
            }
            '## Tests that failed or differ', ''
            foreach ($row in $rows | Where-Object Key -like '* | Test | *') {
                foreach ($entry in $row.More) { "- $($row.Key) | $($entry.Test) | $($entry.Verdict) | main: $($entry.Main) | change: $($entry.Change)" }
            }
            '', '## Files in the cleaned modules', ''
            foreach ($name in $variants.Keys) {
                $lists = foreach ($on in $systems) { , @(Get-ChildItem $results -Recurse -Filter "$on-$name-files.txt" | Get-Content) }
                foreach ($other in 1, 2) {
                    $different = if ($lists[0] -and $lists[$other]) { @(Compare-Object $lists[0] $lists[$other]).InputObject } else { 'a list is missing' }
                    "- $name on $($systems[$other]): $($different ? "different from Windows: $($different -join ', ')" : "the same $($lists[0].Count) files as on Windows")"
                }
            }
        )
        $report | Out-Host
        $report | Set-Content $env:GITHUB_STEP_SUMMARY
    }
}

$rows = @(Read-Rows)
$expected = if ($Step -eq 'Verdict') { foreach ($on in $systems) { foreach ($kind in $kinds) { Get-Expected $on $kind } } } else { Get-Expected $system $Step }
$problems = @(Get-Problems $rows $expected)
"$($expected.Count) results expected, $($problems.Count) missing or failed."
$problems
exit [int]($problems.Count -gt 0)
