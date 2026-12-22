using System.IO.Compression;
using MCSource.Core;

using Xunit;

namespace MCSource.Tests;

/// <summary>A tiny made-up game, so no test needs Minecraft itself.</summary>
static class Fixture
{
    public static readonly Dictionary<string, string> Sources = new()
    {
        ["net/minecraft/Block.java"] = "package net.minecraft;\n\npublic class Block {\n   public int size() {\n      return 1;\n   }\n\n   static class Inner {\n   }\n}\n",
        ["net/minecraft/World.java"] = "package net.minecraft;\n\npublic class World {\n   public int total() {\n      return new Block().size() * 2;\n   }\n}\n",
    };

    /// <summary>A folder with letters that no single Windows code page covers, as user names can have.</summary>
    public static Storage NewStorage() =>
        new(Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "MCSource tést 名前 " + Guid.NewGuid().ToString("N"))).FullName);

    public static void Write(string folder, Dictionary<string, string> files)
    {
        foreach (var (path, text) in files)
        {
            var file = Path.Combine(folder, path);
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllText(file, text);
        }
    }

    public static async Task CompileJarAsync(Dictionary<string, string> sources, string jar)
    {
        var temp = Directory.CreateTempSubdirectory().FullName;
        Write(Path.Combine(temp, "in"), sources);
        var output = new List<string>();
        var status = await JavaToolchain.Best(17).RunAsync("javac", temp,
            ["--release", "17", "-d", Path.Combine(temp, "out"), .. sources.Keys.Select(path => Path.Combine(temp, "in", path))], output.Add, default);
        Assert.True(status == 0, string.Join('\n', output));
        Directory.CreateDirectory(Path.GetDirectoryName(jar)!);
        ZipFile.CreateFromDirectory(Path.Combine(temp, "out"), jar);
        using (var zip = ZipFile.Open(jar, ZipArchiveMode.Update))
        {
            using (var writer = new StreamWriter(zip.CreateEntry("META-INF/MANIFEST.MF").Open()))
                writer.Write("Manifest-Version: 1.0\r\nMain-Class: net.minecraft.World\r\n\r\nName: x.class\r\nSHA-256-Digest: abc\r\n\r\n");
            zip.CreateEntry("META-INF/MOJANGCS.RSA");
        }
        Directory.Delete(temp, true);
    }

    public static async Task<Workspace> ReadyWorkspaceAsync(Storage storage, string id, Dictionary<string, string>? sources = null)
    {
        var workspace = storage.Workspace(id, GameSide.Client);
        await CompileJarAsync(Sources, workspace.NamedJar);
        Write(workspace.Sources, sources ?? Sources);
        Workspace.CopyFolder(workspace.Sources, workspace.Pristine);
        workspace.WriteInfo(new(17, []));
        return workspace;
    }
}
