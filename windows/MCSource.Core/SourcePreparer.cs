using System.IO.Compression;
using System.Text;

namespace MCSource.Core;

public enum PrepareStage { Metadata, Game, Libraries, Remap, Decompile }

/// <summary>Fraction is 0 to 1, or null while the amount of work is unknown.</summary>
public sealed record PrepareProgress(PrepareStage Stage, double? Fraction);

/// <summary>Downloads a version and turns it into editable Java source.</summary>
public sealed class SourcePreparer(Storage storage)
{
    // Same decompiler version as mcsrc. Tiny Remapper is FabricMC's own remapper.
    const string VineflowerUrl = "https://repo1.maven.org/maven2/org/vineflower/vineflower/1.12.0/vineflower-1.12.0.jar";
    const string VineflowerSha256 = "1dfcfe974395734fa467ce620661c7623d05ba83670de0529b1fbd63ff548b9d";
    const string RemapperUrl = "https://maven.fabricmc.net/net/fabricmc/tiny-remapper/0.15.0/tiny-remapper-0.15.0-fat.jar";
    const string RemapperSha256 = "ca93f562ab05daea928c7b89a355188c068d6154c9f7f485e8704dbaf35bfd44";

    string VineflowerJar => Path.Combine(storage.Tools, "vineflower-1.12.0.jar");
    string RemapperJar => Path.Combine(storage.Tools, "tiny-remapper-0.15.0-fat.jar");

    public async Task<Workspace> PrepareAsync(GameVersion version, GameSide side, Action<PrepareProgress> progress, CancellationToken cancel = default)
    {
        var workspace = storage.Workspace(version.Id, side);
        if (workspace.IsReady) return workspace;
        Directory.CreateDirectory(workspace.Root);
        var sideName = side == GameSide.Client ? "client" : "server";

        progress(new(PrepareStage.Metadata, null));
        var detailsFile = Path.Combine(workspace.Root, "version.json");
        // Mirrored experimental versions are listed with the original file's hash, so only official ones are checked.
        var official = new Uri(version.Url).Host.EndsWith(".mojang.com");
        await Downloader.FetchAsync(version.Url, detailsFile, official ? version.Sha1 : null, null, cancel);
        var details = Json.Parse<VersionDetails>(await File.ReadAllTextAsync(detailsFile, cancel));
        if (!details.Downloads.TryGetValue(sideName, out var download))
            throw new SourceException($"Mojang does not provide a {sideName} jar for {version.Id}.");
        var mappings = version.IsUnobfuscated ? null : details.Downloads.GetValueOrDefault(sideName + "_mappings");
        if (mappings is null && !version.IsUnobfuscated)
            throw new SourceException($"Mojang has not published {sideName} mappings for {version.Id}.");
        var jdk = JavaToolchain.Best(details.JavaMajor);

        progress(new(PrepareStage.Game, 0));
        await Downloader.FetchAsync(download.Url, workspace.DownloadedJar, download.Sha1, value => progress(new(PrepareStage.Game, value)), cancel);
        var mappingFile = Path.Combine(workspace.Root, "mappings.txt");
        if (mappings is not null) await Downloader.FetchAsync(mappings.Url, mappingFile, mappings.Sha1, null, cancel);

        progress(new(PrepareStage.Libraries, 0));
        var game = workspace.DownloadedJar;
        List<string> classpath;
        var bundlesLibraries = false;
        if (side == GameSide.Server) (game, classpath, bundlesLibraries) = UnpackServer(workspace);
        else classpath = await FetchLibrariesAsync(details.ClasspathFiles(VersionDetails.CurrentOs), value => progress(new(PrepareStage.Libraries, value)), cancel);
        await Downloader.FetchAsync(VineflowerUrl, VineflowerJar, VineflowerSha256, null, cancel);

        progress(new(PrepareStage.Remap, null));
        File.Delete(workspace.NamedJar);
        if (mappings is null) File.Copy(game, workspace.NamedJar);
        else await RemapAsync(game, mappingFile, classpath, jdk, workspace, cancel);

        progress(new(PrepareStage.Decompile, 0));
        await DecompileAsync(workspace, classpath, jdk, bundlesLibraries, value => progress(new(PrepareStage.Decompile, value)), cancel);

        // Written last, so an interrupted run is never mistaken for a finished one.
        workspace.WriteInfo(new(details.JavaMajor, classpath.ToArray()));
        return workspace;
    }

    async Task<List<string>> FetchLibrariesAsync(List<RemoteFile> files, Action<double> progress, CancellationToken cancel)
    {
        if (files.Any(file => file.Path!.Split('/', '\\').Contains("..") || Path.IsPathRooted(file.Path)))
            throw new SourceException("The version file lists a library with an unsafe path.");
        var done = 0;
        string Target(RemoteFile file) => Path.Combine(storage.Libraries, file.Path!.Replace('/', Path.DirectorySeparatorChar));
        await Parallel.ForEachAsync(files, new ParallelOptions { MaxDegreeOfParallelism = 6, CancellationToken = cancel }, async (file, token) =>
        {
            await Downloader.FetchAsync(file.Url, Target(file), file.Sha1, null, token);
            progress((double)Interlocked.Increment(ref done) / files.Count);
        });
        return files.Select(Target).ToList();
    }

    /// <summary>Servers from 1.18 on wrap the real jar and its libraries; older ones have the libraries mixed in.</summary>
    static (string Game, List<string> Classpath, bool BundlesLibraries) UnpackServer(Workspace workspace)
    {
        using var zip = ZipFile.OpenRead(workspace.DownloadedJar);
        if (zip.GetEntry("META-INF/versions.list") is null) return (workspace.DownloadedJar, [], true);
        var folder = Path.Combine(workspace.Root, "bundle");
        Workspace.DeleteFolder(folder);
        List<string> Extract(string prefix) => zip.Entries
            .Where(entry => entry.FullName.StartsWith(prefix) && entry.FullName.EndsWith(".jar"))
            .Select(entry =>
            {
                var target = Path.GetFullPath(Path.Combine(folder, entry.FullName));
                if (!target.StartsWith(Path.GetFullPath(folder) + Path.DirectorySeparatorChar))
                    throw new SourceException("The server bundle contains an unsafe path.");
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                entry.ExtractToFile(target);
                return target;
            }).ToList();
        var games = Extract("META-INF/versions/");
        if (games.Count != 1) throw new SourceException("Expected one Minecraft jar in the server bundle.");
        return (games[0], Extract("META-INF/libraries/"), false);
    }

    async Task RemapAsync(string game, string mappings, List<string> classpath, JavaToolchain jdk, Workspace workspace, CancellationToken cancel)
    {
        await Downloader.FetchAsync(RemapperUrl, RemapperJar, RemapperSha256, null, cancel);
        var tiny = Path.Combine(workspace.Root, "mappings.tiny");
        await File.WriteAllTextAsync(tiny, MappingConverter.ToTiny(await File.ReadAllTextAsync(mappings, cancel)), new UTF8Encoding(false), cancel);
        var log = new List<string>();
        // Obfuscated jars name their locals "☃" or "$$0"; both are replaced with names based on the type.
        var status = await jdk.RunAsync("java", storage.Root, [
            $"-Xmx{JavaToolchain.DecompileHeap}m", "-jar", RemapperJar, game, workspace.NamedJar, tiny, "official", "named", .. classpath,
            "--renameInvalidLocals", @"--invalidLvNamePattern=\$\$\d+", "--rebuildSourceFilenames", "--ignoreConflicts",
        ], log.Add, cancel);
        if (status != 0 || !File.Exists(workspace.NamedJar))
            throw new SourceException("Applying Mojang's names failed.\n" + string.Join('\n', log.TakeLast(12)));
    }

    async Task DecompileAsync(Workspace workspace, List<string> classpath, JavaToolchain jdk, bool gameOnly, Action<double> progress, CancellationToken cancel)
    {
        string[] prefixes = ["net/minecraft", "com/mojang/math"];
        int total;
        using (var zip = ZipFile.OpenRead(workspace.NamedJar))
            total = zip.Entries.Count(entry => entry.FullName.EndsWith(".class") && !entry.FullName.Contains('$')
                && (!gameOnly || prefixes.Any(prefix => entry.FullName.StartsWith(prefix))));
        if (total == 0) throw new SourceException("The game jar contains no classes.");

        var partial = Path.Combine(workspace.Root, "src.partial");
        Workspace.DeleteFolder(partial);
        Directory.CreateDirectory(partial);
        var log = new List<string>();
        var step = 0;
        var status = await jdk.RunAsync("java", storage.Root, [
            $"-Xmx{JavaToolchain.DecompileHeap}m", "-jar", VineflowerJar, "--skip-extra-files",
            $"--thread-count={Math.Max(1, Environment.ProcessorCount - 2)}",
            .. gameOnly ? prefixes.Select(prefix => "--only=" + prefix) : [],
            .. classpath.Select(path => "-e=" + path),
            "--folder", workspace.NamedJar, partial,
        ], line =>
        {
            // Each class is announced twice: once when it is analysed and once when it is written.
            if (line.Contains("Preprocessing class ") || line.Contains("Decompiling class ")) progress(Math.Min(1, ++step / (total * 2.0)));
            else if (line.Contains("ERROR") || line.Contains("Exception") || line.Contains("OutOfMemory")) log.Add(line);
        }, cancel);
        if (status != 0) throw new SourceException($"The decompiler stopped with exit code {status}.\n" + string.Join('\n', log.TakeLast(12)));
        if (!Directory.EnumerateFiles(partial, "*.java", SearchOption.AllDirectories).Any())
            throw new SourceException("The decompiler produced no source files.\n" + string.Join('\n', log.TakeLast(12)));
        Workspace.DeleteFolder(workspace.Sources);
        Workspace.DeleteFolder(workspace.Pristine);
        Directory.Move(partial, workspace.Sources);
        Workspace.CopyFolder(workspace.Sources, workspace.Pristine);
    }
}
