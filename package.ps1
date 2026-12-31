# Packs the SDK as a test version, 1.1.1-alpha.<yyyymmdd>.1, in the folder of the SDK, and checks what's in it.
# It's only for our own tests and never gets released. Everything here is public, so it may not be called just 1.1.1.
$PSNativeCommandUseErrorActionPreference = $true
$env:OfficialBuildId = "$(Get-Date -AsUTC -Format yyyyMMdd).1" # MSBuild reads it for the version.
$version = "1.1.1-alpha.$env:OfficialBuildId"
if ($version -cnotmatch '^1\.1\.1-alpha\.20\d{6}\.1$' -or $env:SkipDevBuildNumber) { throw "Refusing to build version $version" }
# The SDK's own test builds leave out these two as well. The workflow runs the API check in a step of its own.
dotnet pack "$env:PACKAGE_DIR/src/Azure.Compute.Batch.csproj" -c Release '-p:RunApiCompat=false' '-p:InheritDocEnabled=false' 2>&1 | Tee-Object "$env:OUT_DIR/pack.log"

$built = @(Get-ChildItem artifacts/packages/Release/Azure.Compute.Batch -Filter *.nupkg | Where-Object Name -notlike '*.symbols.nupkg')
if ($built.Count -ne 1 -or $built[0].Name -cne "Azure.Compute.Batch.$version.nupkg") { throw "Not the expected package: $($built.Name)" }
$sha256 = (Get-FileHash $built[0].FullName).Hash
$content = (New-Item -ItemType Directory ../package-content).FullName
[IO.Compression.ZipFile]::ExtractToDirectory($built[0].FullName, $content)
$metadata = ([xml](Get-Content "$content/Azure.Compute.Batch.nuspec" -Raw)).package.metadata
$groups = @($metadata.dependencies.group)
$needs = foreach ($framework in @('.NETStandard2.0', 'net8.0', 'net10.0') + @($groups.targetFramework) | Select-Object -Unique) {
    "${framework}: $(@($groups | Where-Object targetFramework -ceq $framework | ForEach-Object dependency | ForEach-Object { "$($_.id) $($_.version)" }) -join ', ')"
}
$needs = $needs -join '; '
$dll = "$content/lib/netstandard2.0/Azure.Compute.Batch.dll"
@{ File = $built[0].Name; Sha256 = $sha256; Commit = $metadata.repository.commit; Needs = $needs; Dll = (Get-FileHash $dll).Hash
    Assembly = "$([Reflection.AssemblyName]::GetAssemblyName($dll).FullName), file version $((Get-Item $dll).VersionInfo.FileVersion)" } |
    ConvertTo-Json | Tee-Object "$env:OUT_DIR/package.json"
if ($metadata.id -cne 'Azure.Compute.Batch' -or $metadata.version -cne $version) { throw 'The package has the wrong name or version.' }

# Our test compares the DLL in the package with the released 1.1.0. The restore downloads that one for the SDK's API check.
$cache = if ($env:NUGET_PACKAGES) { $env:NUGET_PACKAGES } else { "$env:USERPROFILE/.nuget/packages" }
$released = "$cache/azure.compute.batch/1.1.0/lib/netstandard2.0/Azure.Compute.Batch.dll"
if (!(Test-Path $released)) {
    $archive = "$env:RUNNER_TEMP/released.zip"
    Invoke-WebRequest 'https://api.nuget.org/v3-flatcontainer/azure.compute.batch/1.1.0/azure.compute.batch.1.1.0.nupkg' -OutFile $archive -MaximumRetryCount 3 -RetryIntervalSec 5
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, "$env:RUNNER_TEMP/released")
    $released = "$env:RUNNER_TEMP/released/lib/netstandard2.0/Azure.Compute.Batch.dll"
}
if ((Get-FileHash $released).Hash -ne 'E05C95517ED7CE3CB8B0457CBF551DF4BE25BC1A7787A3DE765408DB3F8650A8') { throw "Not the released 1.1.0: $released" }
$null = New-Item -ItemType Directory -Force ../dll/old, ../dll/fixed, ../package
Copy-Item $released ../dll/old
Copy-Item $dll ../dll/fixed

Copy-Item $built[0].FullName ../package
"$sha256  $($built[0].Name)" | Set-Content ../package/SHA256.txt
