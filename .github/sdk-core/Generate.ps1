#Requires -Version 7.4
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'mskeyansong/azure-powershell' -or
    $env:GITHUB_REF -ne 'refs/heads/ci/sdk-core' -or !$IsWindows) { throw 'Hosted Windows check only.' }

$root = $env:GITHUB_WORKSPACE
Set-Content "$root\global.json" '{"sdk":{"version":"8.0.100","rollForward":"latestFeature","allowPrerelease":false}}'
if ((dotnet --version) -notmatch '^8\.0\.') { throw 'Expected .NET SDK 8.' }

# The parent is the Accounts change and its parent is unmodified main.
$source = git rev-parse HEAD^
$old = @{}
(git show HEAD~2:src/lib/manifest.json | Out-String | ConvertFrom-Json) | ForEach-Object { $old[$_.PackageName] = $_.PackageVersion }
$packages = Get-Content .\src\lib\manifest.json -Raw | ConvertFrom-Json
$versions = @{}
$packages | ForEach-Object { $versions[$_.PackageName] = $_.PackageVersion }
$updates = @($packages | Where-Object { $_.PackageVersion -ne $old[$_.PackageName] })
$bcl = 'Microsoft.Bcl.AsyncInterfaces'
$variants = @($updates | Where-Object PackageName -eq $bcl)
if ($updates.Count -ne 11 -or $variants.Count -ne 2 -or $packages.Count -ne $old.Count + 1 -or
    (Compare-Object @($versions.Keys) @($old.Keys) -CaseSensitive) -or
    (Compare-Object @('netstandard2.0','netstandard2.1') $variants.TargetFramework -CaseSensitive)) {
    throw 'Review the dependency set.'
}

# Use AzDev's own public source for the tool build on this runner only.
$env:RestoreSources = 'https://api.nuget.org/v3/index.json'
$env:NUGET_PACKAGES = "$root\tool-packages"
& .\tools\AzDev\build.ps1
Import-Module .\artifacts\AzDev\AzDev.psd1
Set-DevContext -RepoRoot $PWD.Path
foreach ($p in $updates) {
    $id = $p.PackageName
    $desktop = $p.TargetFramework -eq 'netstandard2.0'
    $core = $id -ne $bcl -or $p.TargetFramework -eq 'netstandard2.1'
    if ((!$desktop -and $id -ne $bcl) -or $p.PackageVersion -ne $versions[$id] -or
        $p.WindowsPowerShell -ne $desktop -or $p.PowerShell7Plus -ne $core) {
        throw "Review framework and host scope for $id."
    }
    Write-Host "$id $($old[$id]) -> $($p.PackageVersion) $($p.TargetFramework)"
    $changes = @(Compare-DevPackageDep -PackageName $id -OldVersion $old[$id] -NewVersion $p.PackageVersion -TargetFramework $p.TargetFramework)
    $changes | Format-Table
    foreach ($edge in $changes) {
        if (!$edge.NewVersion -or !$versions[$edge.DepName] -or [version]$versions[$edge.DepName] -lt [version]$edge.NewVersion) {
            throw "Review $($edge.ParentDep) -> $($edge.DepName) $($edge.NewVersion) before generating."
        }
    }
}
Update-DevAssembly

$required = @('src/lib/cgmanifest.json', 'src/Accounts/AssemblyLoading/ConditionalAssemblyProvider.cs')
$cg = (Get-Content $required[0] -Raw | ConvertFrom-Json).registrations.component.nuget
$provider = Get-Content $required[1] -Raw
if ((Compare-Object @($versions.Keys) $cg.name -CaseSensitive) -or ($cg | Where-Object { $_.version -ne $versions[$_.name] })) {
    throw 'Component inventory and shared package versions differ.'
}
$required += $updates | ForEach-Object { "src/lib/$($_.TargetFramework)/$($_.PackageName).dll" }
$native = 'msalruntime','msalruntime_arm64','msalruntime_x86' | ForEach-Object { "src/lib/netstandard2.0/$_.dll" }
# The new, ignored DLL would not otherwise appear in git diff.
git add --intent-to-add --force -- "src/lib/netstandard2.1/$bcl.dll"
$changed = @(git diff --no-renames --name-only HEAD)
if ((Compare-Object ($required + $native) $changed -CaseSensitive) -or
    (git ls-files --others -- src/lib src/Accounts/AssemblyLoading)) { throw "Unexpected AzDev output: $changed" }

$out = (New-Item -ItemType Directory "$root\generated-files").FullName
$files = foreach ($path in $changed) {
    $file = Get-Item -LiteralPath $path
    $id = $version = $assembly = $fileVersion = $null
    if ($file.Extension -eq '.dll') {
        if ($path -in $native) {
            $id = 'Microsoft.Identity.Client.NativeInterop'
        } else {
            $id = $file.BaseName
            $tfm = $file.Directory.Name
            $condition = ''
            if ($id -eq $bcl) {
                $condition = if ($tfm -eq 'netstandard2.0') { '.WithWindowsPowerShell()' } else { '.WithPowerShellCore()' }
            }
            $assembly = [Reflection.AssemblyName]::GetAssemblyName($file.FullName).Version.ToString()
            if (!$provider.Contains("CreateAssembly(`"$tfm`", `"$id`", `"$assembly`")$condition,")) {
                throw "Assembly loader metadata does not match $id."
            }
        }
        $version = $versions[$id]
        $fileVersion = $file.VersionInfo.FileVersion
    }
    $dest = Join-Path $out $path
    $null = New-Item -ItemType Directory -Force (Split-Path $dest)
    Copy-Item -LiteralPath $file.FullName -Destination $dest
    [pscustomobject]@{
        Path = $path; Package = $id; PackageVersion = $version; AssemblyVersion = $assembly
        FileVersion = $fileVersion; SHA256 = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
    }
}
[ordered]@{
    Source = $source; Commit = $env:GITHUB_SHA; Run = $env:GITHUB_RUN_ID; Attempt = $env:GITHUB_RUN_ATTEMPT; Files = $files
} | ConvertTo-Json -Depth 4 | Set-Content "$out\inventory.json"
$files | Format-Table Path, PackageVersion, AssemblyVersion, FileVersion
