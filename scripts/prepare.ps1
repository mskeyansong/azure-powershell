# On the VM, once, before the day: checks and unpacks what fetch.ps1 collected in C:\day\in, loads every module in both PowerShells, and plays one recording back per state.
# Nothing is built, and nothing here needs the network or a sign-in. About 10 minutes. It can run again at any time: it starts from C:\day\in.
#Requires -Version 7.4
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'; $PSNativeCommandUseErrorActionPreference = $true
$root = 'C:\day'; $in = "$root\in"; $src = "$root\src"; $modules = "$root\modules"
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'CI only' }
if ($PSScriptRoot -ne "$root\scripts") { throw "The scripts have to be in $root\scripts" }
if (Test-Path "$HOME\.Azure\testcredentials.json") { throw 'The recordings would use this file: .Azure\testcredentials.json' }
foreach ($p in 'dotnet', 'powershell') { if (-not (Get-Command "$p.exe" -ErrorAction Ignore)) { throw "Missing: $p" } }
if (-not (@(dotnet --list-sdks) -match '^8\.0\.')) { throw 'Missing: the .NET 8 SDK' }
Get-ChildItem $PSScriptRoot | Unblock-File; . "$PSScriptRoot\lib.ps1"
$null = Register-ScheduledTask 'azps-track2 try' -Force -Action (New-ScheduledTaskAction -Execute "$PSHOME\pwsh.exe") -Trigger (New-ScheduledTaskTrigger -Once -At (Get-Date).AddDays(9)); Unregister-ScheduledTask 'azps-track2 try' -Confirm:$false        # day.ps1 needs one for the clean-up
foreach ($d in $src, $modules, "$root\prepared.json") { if (Test-Path $d) { Remove-Item $d -Recurse -Force } }; $null = New-Item -ItemType Directory -Force $src, $modules, "$root\private"
Set-Content "$src\global.json" '{"sdk":{"version":"8.0.100","rollForward":"latestFeature","allowPrerelease":false}}'

$info = Get-Content "$in\in.json" -Raw | ConvertFrom-Json -AsHashtable; $states = @('first31', 'all50' | Where-Object { $info.states.ContainsKey($_) })
foreach ($f in $info.files.Keys) { if ((Get-FileHash "$in\$f").Hash -ne $info.files[$f]) { throw "This isn't the file that fetch.ps1 got: $f. Copy it again" } }
foreach ($m in @('Az.Accounts', '5.5.5'), @('Az.Batch', '4.1.3')) {
    $to = "$modules\released\$($m -join '\')"; [IO.Compression.ZipFile]::ExtractToDirectory("$in\$($m -join '.').nupkg", $to)
    foreach ($x in '_rels', 'package', '[Content_Types].xml', "$($m[0]).nuspec", '.signature.p7s') { if (Test-Path -LiteralPath "$to\$x") { Remove-Item -LiteralPath "$to\$x" -Recurse -Force } }
}

$b = "$modules\released\Az.Batch\4.1.3"        # compare.ps1 knows each Az.Batch by the hash of its DLL. fetch.ps1 has saved those of our builds
$ready = [ordered]@{ released = @{ sdk = ((Get-Item "$b\Azure.Compute.Batch.dll").VersionInfo.ProductVersion -split '\+')[0]; dll = (Get-FileHash "$b\Microsoft.Azure.PowerShell.Cmdlets.Batch.dll").Hash } }
foreach ($s in $states) {
    $null = New-Item -ItemType Directory "$modules\$s"; Copy-Item "$modules\released\Az.Accounts" "$modules\$s" -Recurse
    [IO.Compression.ZipFile]::ExtractToDirectory("$in\$s-package.zip", "$modules\$s")
    # The test project only works in the folder that's built into it: C:\day\src\<branch>. Its DLL says which one.
    $zip = [IO.Compression.ZipFile]::OpenRead("$in\$s-recordings.zip"); $dll = [IO.MemoryStream]::new(); $bin = 'src\Batch\Batch.Test\bin\Debug\net8.0'
    $x = ($zip.Entries | Where-Object { $_.FullName.Replace('/', '\') -eq "$bin\Microsoft.Azure.PowerShell.Cmdlets.Batch.Test.dll" }).Open(); $x.CopyTo($dll); $x.Dispose(); $zip.Dispose(); $text = [Text.Encoding]::Latin1.GetString($dll.ToArray())
    $m = [regex]::Match($text, '\x01\x00\x0fTestProjectPath([\x01-\x7f])'); $path = if ($m.Success) { $text.Substring($m.Index + $m.Length, [int]$m.Groups[1].Value[0]) }
    if ($path -notmatch '^(C:\\day\\src\\[\w.-]+)\\src\\Batch\\Batch\.Test\\?$') { throw "The test project of $s was built for another folder: $path" }
    $tree = $Matches[1]; [IO.Compression.ZipFile]::ExtractToDirectory("$in\$s-recordings.zip", $tree)
    $sdk = $info.states[$s].sdk
    foreach ($f in "$modules\$s\Az.Batch\4.1.3", "$tree\artifacts\Debug\Az.Batch", "$tree\$bin") {
        $v = (Get-Item "$f\Azure.Compute.Batch.dll").VersionInfo.ProductVersion; if ($v -notmatch "^$([regex]::Escape($sdk))(\+|$)") { throw "$s needs SDK $sdk, but $f has $v" }
    }
    $ready[$s] = $info.states[$s] + @{ tree = $tree }
}

foreach ($m in @('released') + $states) { foreach ($exe in "$PSHOME\pwsh.exe", 'powershell.exe') { Write-Host "$m, $(Split-Path $exe -LeafBase)"; & $exe -NoProfile -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\calls.ps1" -Module "$modules\$m" -Part load } }
& "$PSHOME\pwsh.exe" -NoProfile -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\compare.ps1" -SelfTest
$PSNativeCommandUseErrorActionPreference = $false
foreach ($s in $states) {
    Write-Host "$s, one recording"; $why = Invoke-Test $ready[$s].tree 'PoolTests.TestPoolCRUD' Playback "$root\private\$s-prepare" (Get-Date).AddMinutes(10)
    if ($why) { throw "The test project of $s doesn't work here: $why" }
}
[IO.File]::WriteAllText("$root\prepared.json", (ConvertTo-Json $ready -Depth 4))
Write-Host "Ready: $(($states | ForEach-Object { "$_ at $($ready[$_].commit.Substring(0, 11)) with SDK $($ready[$_].sdk)" }) -join ', '). Next: day.ps1" -ForegroundColor Green
