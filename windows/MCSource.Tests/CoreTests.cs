using System.IO.Compression;
using MCSource.Core;

using Xunit;

namespace MCSource.Tests;

public class CoreTests
{
    static GameVersion Version(string id, string type, string date) => new(id, type, "https://example.com", DateTimeOffset.Parse(date), null);

    [Fact]
    public void KnowsWhichVersionsHaveReadableSource()
    {
        Assert.True(Version("1.14.4", "release", "2019-07-19T00:00:00Z").IsSupported);
        Assert.False(Version("1.14.3", "release", "2019-06-24T00:00:00Z").IsSupported);
        Assert.False(Version("1.14_combat-3", "snapshot", "2019-11-01T00:00:00Z").IsSupported);
        Assert.True(Version("rd-132211", "old_alpha", "2009-05-13T00:00:00Z").IsUnobfuscated);
        Assert.False(Version("rd-132211", "old_alpha", "2009-05-13T00:00:00Z").IsSnapshot);
        Assert.False(Version("1.21.11", "release", "2025-12-09T00:00:00Z").IsUnobfuscated);
        Assert.True(Version("26.1", "release", "2026-03-24T00:00:00Z").IsUnobfuscated);
    }

    [Fact]
    public void AddsExperimentalVersionsToTheManifest()
    {
        var versions = VersionCatalog.Parse("""{"versions":[{"id":"1.20","type":"release","url":"u","releaseTime":"2023-06-02T08:36:17+00:00","sha1":"s"}]}""");
        Assert.Equal(32, VersionCatalog.Experimental.Length);
        Assert.Contains(versions, version => version.Id == "1.20" && version.IsRelease);
        Assert.True(versions.Count > 1);
        Assert.Equal(versions.OrderByDescending(version => version.ReleaseTime), versions);
    }

    [Fact]
    public void AppliesLibraryRulesInOrder()
    {
        var library = new Library("a:b:1", null, [new("allow", null), new("disallow", new("osx"))]);
        Assert.True(library.AppliesTo("windows"));
        Assert.False(library.AppliesTo("osx"));
        Assert.False(new Library("a:b:1", null, [new("allow", new("linux"))]).AppliesTo("windows"));
    }

    [Fact]
    public void ConvertsMojangMappings()
    {
        var tiny = MappingConverter.ToTiny("# comment\r\nnet.minecraft.A$B -> abc:\r\n    int[][] grid -> a\r\n"
            + "    12:14:void tick(int,java.lang.String) -> b\r\n    1:1:void <init>() -> <init>\r\n");
        Assert.Equal("tiny\t2\t0\tnamed\tofficial\nc\tnet/minecraft/A$B\tabc\n\tf\t[[I\tgrid\ta\n\tm\t(ILjava/lang/String;)V\ttick\tb\n", tiny);
    }

    [Theory]
    [InlineData("JAVA_VERSION=\"21.0.4\"\r\n", 21)]
    [InlineData("X=1\nJAVA_VERSION=\"1.8.0_402\"\n", 8)]
    [InlineData("JAVA_VERSION=\"27\"\n", 27)]
    [InlineData("nothing", null)]
    public void ReadsJavaVersions(string release, int? major) => Assert.Equal(major, JavaToolchain.ParseMajor(release));

    [Fact]
    public void PicksTheClosestJdkThatIsNewEnough()
    {
        List<JavaToolchain> jdks = [new("a", 27), new("b", 21), new("c", 11)];
        Assert.Equal(21, JavaToolchain.Best(8, jdks).Major);
        Assert.Equal(27, JavaToolchain.Best(25, jdks).Major);
        Assert.Contains("adoptium.net", Assert.Throws<SourceException>(() => JavaToolchain.Best(30, jdks)).Message);
    }

    [Fact]
    public void ReadsCompilerErrorsWithWindowsPaths()
    {
        var error = Assert.Single(SourceCompiler.Parse([@"versions\1.0-client\src\net\X.java:12: error: ';' expected", "  int a", "1 error"], @"versions\1.0-client\src"));
        Assert.Equal(new Diagnostic("net/X.java", 12, "';' expected"), error);
    }

    [Fact]
    public void ColoursJava()
    {
        const string text = "@Override public String a(int b) { return \"x\\\"y\" + 0x1F; } // end";
        var tokens = JavaHighlighter.Spans(text).Select(span => (text.Substring(span.Start, span.Length), span.Token)).ToList();
        Assert.Contains(("@Override", JavaToken.Annotation), tokens);
        Assert.Contains(("String", JavaToken.Type), tokens);
        Assert.Contains(("a", JavaToken.Method), tokens);
        Assert.Contains(("\"x\\\"y\"", JavaToken.String), tokens);
        Assert.Contains(("0x1F", JavaToken.Number), tokens);
        Assert.Contains(("// end", JavaToken.Comment), tokens);
        foreach (var unfinished in new[] { "\"abc\\", "/* a", "'", "\"\"\"\\", "@", "/*" })
            Assert.All(JavaHighlighter.Spans(unfinished), span => Assert.True(span.Start + span.Length <= unfinished.Length));
    }

    [Fact]
    public void FindsDeclaringFiles()
    {
        HashSet<string> paths = ["a/Outer.java", "b/Same.java", "c/Same.java", "c/Only.java"];
        Assert.Equal("a/Outer.java", JavaNavigation.FindFile("Inner", "b/X.java", "import a.Outer.Inner;", paths));
        Assert.Equal("b/Same.java", JavaNavigation.FindFile("Same", "b/X.java", "", paths));
        Assert.Equal("c/Only.java", JavaNavigation.FindFile("Only", "b/X.java", "", paths));
        Assert.Null(JavaNavigation.FindFile("Same", "a/X.java", "", paths));
    }

    [Fact]
    public async Task EditsCompileRevertAndExport()
    {
        var storage = Fixture.NewStorage();
        try
        {
            var workspace = await Fixture.ReadyWorkspaceAsync(storage, "test");
            Assert.Equal(["test"], storage.ReadyVersions(GameSide.Client));
            var compiler = new SourceCompiler(workspace);
            await Assert.ThrowsAsync<SourceException>(() => compiler.BuildAsync(BuildMode.Changes, _ => { }));

            const string block = "net/minecraft/Block.java";
            var original = Fixture.Sources[block];
            File.WriteAllText(workspace.SourceFile(block), original.Replace("return 1;", "return oops;"));
            var broken = await compiler.BuildAsync(BuildMode.Changes, _ => { });
            Assert.Null(broken.Jar);
            Assert.Equal((block, 5), (broken.Diagnostics[0].Path, broken.Diagnostics[0].Line));

            // The nested class is removed too, so its old class file must not stay in the jar.
            File.WriteAllText(workspace.SourceFile(block), original.Replace("return 1;", "return 7;").Replace("   static class Inner {\n   }\n", ""));
            Assert.Equal([block], workspace.FindChanges().Modified);
            var built = await compiler.BuildAsync(BuildMode.Changes, _ => { });
            Assert.Equal(1, built.CompiledFiles);
            using (var zip = ZipFile.OpenRead(built.Jar!))
            {
                Assert.Equal(["META-INF/MANIFEST.MF", "net/minecraft/World.class", "net/minecraft/Block.class"], zip.Entries.Select(entry => entry.FullName));
                using var reader = new StreamReader(zip.Entries[0].Open());
                Assert.Equal("Manifest-Version: 1.0\nMain-Class: net.minecraft.World\n\n", reader.ReadToEnd());
            }

            // An edit that breaks an untouched file must fail the build instead of producing a jar that crashes.
            File.WriteAllText(workspace.SourceFile(block), original.Replace("size()", "length()"));
            var conflict = await compiler.BuildAsync(BuildMode.Everything, _ => { });
            Assert.Null(conflict.Jar);
            Assert.All(conflict.Diagnostics, item => Assert.Equal("net/minecraft/World.java", item.Path));

            workspace.Revert(block);
            Assert.True(workspace.FindChanges().IsEmpty);
            Assert.Equal(2, (await compiler.BuildAsync(BuildMode.Everything, _ => { })).CompiledFiles);

            var hit = Assert.Single(SourceSearch.Find("BLOCK().SIZE", workspace, workspace.SourcePaths()));
            Assert.Equal(("net/minecraft/World.java", 5), (hit.Path, hit.Line));
            var first = workspace.Export(storage.Root, "saved");
            Assert.True(File.Exists(Path.Combine(first, "net", "minecraft", "Block.java")));
            Assert.Equal(first + " 2", workspace.Export(storage.Root, "saved"));
        }
        finally { Directory.Delete(storage.Root, true); }
    }

    [Fact]
    public async Task KeepsOriginalClassesWhereDecompiledSourceDoesNotCompile()
    {
        var storage = Fixture.NewStorage();
        try
        {
            var sources = new Dictionary<string, string>(Fixture.Sources) { ["net/minecraft/World.java"] = "package net.minecraft;\npublic class World { int a = \"bad\"; }\n" };
            var workspace = await Fixture.ReadyWorkspaceAsync(storage, "test", sources);
            var report = await new SourceCompiler(workspace).BuildAsync(BuildMode.Everything, _ => { });
            Assert.Equal(["net/minecraft/World.java"], report.OriginalFiles);
            using var zip = ZipFile.OpenRead(report.Jar!);
            Assert.NotNull(zip.GetEntry("net/minecraft/World.class"));
        }
        finally { Directory.Delete(storage.Root, true); }
    }

    /// <summary>Runs the real remapper and decompiler on an obfuscated jar. Files already on disk are not downloaded.</summary>
    [Fact]
    public async Task RemapsAndDecompiles()
    {
        var storage = Fixture.NewStorage();
        try
        {
            var workspace = storage.Workspace("test", GameSide.Client);
            await Fixture.CompileJarAsync(new() { ["a.java"] = "public class a { int b; public int c(int d) { return b + d; } }" }, workspace.DownloadedJar);
            File.WriteAllText(Path.Combine(workspace.Root, "mappings.txt"), "net.minecraft.Counter -> a:\n    int count -> b\n    1:1:int add(int) -> c\n");
            File.WriteAllText(Path.Combine(workspace.Root, "version.json"),
                """{"id":"test","downloads":{"client":{"url":"x"},"client_mappings":{"url":"x"}},"libraries":[],"javaVersion":{"majorVersion":17}}""");
            var stages = new HashSet<PrepareStage>();
            var version = Version("test", "release", "2021-01-01T00:00:00Z");
            await new SourcePreparer(storage).PrepareAsync(version, GameSide.Client, value => { lock (stages) stages.Add(value.Stage); });
            Assert.True(workspace.IsReady);
            Assert.Equal(5, stages.Count);
            Assert.Equal(["net/minecraft/Counter.java"], workspace.SourcePaths());
            var text = File.ReadAllText(workspace.SourceFile("net/minecraft/Counter.java"));
            Assert.Contains("int count;", text);
            Assert.Contains("add(int", text);
            Assert.Equal(1, (await new SourceCompiler(workspace).BuildAsync(BuildMode.Everything, _ => { })).CompiledFiles);
        }
        finally { Directory.Delete(storage.Root, true); }
    }

    [Fact]
    public async Task CancellingStopsTheTool()
    {
        var folder = Directory.CreateTempSubdirectory().FullName;
        var file = Path.Combine(folder, "Wait.java");
        File.WriteAllText(file, "class Wait { public static void main(String[] a) throws Exception { System.out.println(\"up\"); Thread.sleep(60000); } }");
        using var cancel = new CancellationTokenSource();
        var run = JavaToolchain.Best(17).RunAsync("java", folder, [file], line => { if (line == "up") cancel.Cancel(); }, cancel.Token);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => run.WaitAsync(TimeSpan.FromSeconds(40)));
        Directory.Delete(folder, true);
    }

    /// <summary>CI sets this to give the window's self-test something to open.</summary>
    [Fact]
    public async Task WritesTheSelfTestFixture()
    {
        if (Environment.GetEnvironmentVariable("MCSOURCE_FIXTURE") is { Length: > 0 } root)
            await Fixture.ReadyWorkspaceAsync(new Storage(root), "rd-132211");
    }
}
