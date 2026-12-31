using System.IO.Abstractions;
using System.IO.Abstractions.TestingHelpers;
using System.Text.Json;
using AzDev.Models.Assembly;
using AzDev.Services;
using AzDev.Services.Assembly;
using Moq;
using Xunit.Sdk;

namespace AzDev.Tests;

public class AssemblyServiceTests
{
    [Fact]
    public void DownloadAndInspectAssembly()
    {
        var root = Directory.GetCurrentDirectory();
        var s = Path.DirectorySeparatorChar;
        var manifestPath = $"{root}{s}manifest.json";
        var libPath = $"{root}{s}lib";
        var runtimePath = $"{root}{s}runtime.cs";
        var cgManifestPath = $"{root}{s}CgManifest.json";
        var dllPath = $"{root}{s}lib{s}netstandard2.0{s}Azure.Core.dll";

        IFileSystem mockFs = new MockFileSystem(new Dictionary<string, MockFileData>
        {
            { manifestPath, new MockFileData(@"[
                {
                    ""PackageName"": ""Azure.Core"",
                    ""PackageVersion"": ""1.44.1"",
                    ""TargetFramework"": ""netstandard2.0"",
                    ""WindowsPowerShell"": true,
                    ""PowerShell7Plus"": true
                }
            ]") },
            { dllPath, new MockFileData(@"") },
            { runtimePath, new MockFileData(@"
            #region Generated
            #endregion
            ") },
            { cgManifestPath, new MockFileData(@"{
                ""registrations"": []
            }") }
        });
        var mockNugetService = new Mock<INugetService>();
        mockNugetService.Setup(x => x.DownloadAssembly("Azure.Core", "1.44.1", "netstandard2.0", libPath, false))
            .Returns(dllPath);
        var mockAssemblyMetadataService = new Mock<IAssemblyMetadataService>();
        mockAssemblyMetadataService.Setup(x => x.ParseAssemblyMetadata(dllPath))
            .Returns(new RuntimeAssembly
            {
                Name = "Azure.Core",
                Version = new Version(1, 44, 1),
                TargetFramework = "netstandard2.0"
            });
        var assemblyService = new DefaultAssemblyService(mockFs, mockNugetService.Object, NoopLogger.Instance, mockAssemblyMetadataService.Object);

        assemblyService.UpdateAssembly(manifestPath, libPath, runtimePath, cgManifestPath);
        mockNugetService.Verify(x => x.DownloadAssembly("Azure.Core", "1.44.1", "netstandard2.0", libPath, false), Times.Once);
        mockAssemblyMetadataService.Verify(x => x.ParseAssemblyMetadata(dllPath), Times.Once);
    }

    [Fact]
    public void RegistersOnePackageForTwoHostSpecificAssemblies()
    {
        var lib = Path.Combine(Directory.GetCurrentDirectory(), "lib");
        var manifest = Path.Combine(lib, "manifest.json");
        var provider = Path.Combine(lib, "runtime.cs");
        var inventory = Path.Combine(lib, "cgmanifest.json");
        var fs = new MockFileSystem(new Dictionary<string, MockFileData>
        {
            { manifest, new MockFileData("""
                [
                    {"PackageName":"Example","PackageVersion":"1.0.0","TargetFramework":"netstandard2.0","WindowsPowerShell":true},
                    {"PackageName":"Example","PackageVersion":"1.0.0","TargetFramework":"netstandard2.1","PowerShell7Plus":true}
                ]
                """) },
            { provider, new MockFileData("#region Generated\n#endregion") },
            { inventory, new MockFileData("{}") }
        });
        var nuget = new Mock<INugetService>();
        var metadata = new Mock<IAssemblyMetadataService>();
        foreach (var framework in new[] { "netstandard2.0", "netstandard2.1" })
        {
            var path = Path.Combine(lib, framework, "Example.dll");
            nuget.Setup(x => x.DownloadAssembly("Example", "1.0.0", framework, lib, false)).Returns(path);
            metadata.Setup(x => x.ParseAssemblyMetadata(path)).Returns(new RuntimeAssembly { Version = new Version(1, 0, 0, 0) });
        }

        new DefaultAssemblyService(fs, nuget.Object, NoopLogger.Instance, metadata.Object).UpdateAssembly(manifest, lib, provider, inventory);

        var code = fs.File.ReadAllText(provider);
        Assert.Contains("CreateAssembly(\"netstandard2.0\", \"Example\", \"1.0.0.0\").WithWindowsPowerShell()", code);
        Assert.Contains("CreateAssembly(\"netstandard2.1\", \"Example\", \"1.0.0.0\").WithPowerShellCore()", code);
        using var cg = JsonDocument.Parse(fs.File.ReadAllText(inventory));
        Assert.Single(cg.RootElement.GetProperty("registrations").EnumerateArray());
    }
}