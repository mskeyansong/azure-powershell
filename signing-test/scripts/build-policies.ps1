# Compiles the calls of Harness.cs into one netstandard2.0 DLL per SDK set, so that the same DLL runs on both editions, as
# Az.Batch's does. Uses the compiler of the .NET SDK $env:SDK_VERSION directly: no project, no restore, no network.
# C# 7.3 is what a netstandard2.0 project gets by default.
param([Parameter(Mandatory)][string]$Sdk, [Parameter(Mandatory)][string]$Cache)
$ErrorActionPreference = 'Stop'
$dotnet = Split-Path (Get-Command dotnet).Source
$csc = Get-Item -LiteralPath "$dotnet\sdk\$env:SDK_VERSION\Roslyn\bincore\csc.dll"
$reference = "$Cache\netstandard.library\2.0.3\build\netstandard2.0\ref"
# netstandard.dll and its facades, then the SDK set. A few packages repeat a type that netstandard2.0 has, so only the ones
# that the public surface of Azure.Core and Azure.Compute.Batch needs are passed.
$refs = @(Get-ChildItem "$reference\*.dll") + @('Azure.Core', 'Azure.Compute.Batch', 'System.ClientModel', 'System.Memory', 'System.Memory.Data', 'Microsoft.Bcl.AsyncInterfaces',
    'Microsoft.Extensions.Configuration.Abstractions', 'System.Text.Json', 'System.Threading.Tasks.Extensions' | ForEach-Object { Get-Item "$Sdk\$_.dll" })
$sources = @("$PSScriptRoot\Harness.cs")
$arguments = @('-nologo', '-noconfig', '-nostdlib+', '-target:library', '-langversion:7.3', '-deterministic+', '-warn:4', '-nowarn:1701;1702', "-out:$Sdk\SigningTest.dll") + @($refs | ForEach-Object { "-reference:$($_.FullName)" }) + $sources
& "$dotnet\dotnet.exe" exec $csc.FullName @arguments
if ($LASTEXITCODE) { throw "csc failed: $LASTEXITCODE" }
"SigningTest.dll for $(Split-Path $Sdk -Leaf): $((Get-Item "$Sdk\SigningTest.dll").Length) bytes"
