using System.IO.Compression;
using System.Text;

namespace MCSource.Core;

public enum BuildMode
{
    /// <summary>Compile only edited files and put them into a copy of the game jar.</summary>
    Changes,
    /// <summary>Compile everything. Files the decompiler could not restore keep Mojang's original bytecode.</summary>
    Everything,
}

public sealed record Diagnostic(string Path, int Line, string Message);

/// <summary>Jar is null when the build failed. OriginalFiles never compiled and kept their original classes.</summary>
public sealed record BuildReport(string? Jar, int CompiledFiles, List<string> OriginalFiles, List<Diagnostic> Diagnostics);

public sealed class SourceCompiler(Workspace workspace)
{
    const int BatchSize = 800;
    static int ParallelBatches => (int)Math.Clamp(GC.GetGCMemoryInfo().TotalAvailableMemoryBytes >> 33, 1, 4); // one per 8 GB

    string Work => Path.Combine(workspace.Build, "work");

    public async Task<BuildReport> BuildAsync(BuildMode mode, Action<string> log, CancellationToken cancel = default)
    {
        var info = workspace.ReadInfo();
        var jdk = JavaToolchain.Best(info.JavaMajor);
        var changes = workspace.FindChanges();
        var untouched = mode == BuildMode.Everything ? workspace.SourcePaths().Where(path => !changes.Modified.Contains(path)).ToList() : [];
        if (untouched.Count == 0 && changes.IsEmpty)
            throw new SourceException("Nothing has been edited yet, so there is nothing to compile. Use Compile Everything to rebuild the whole game.");
        log($"Compiling {changes.Modified.Count + untouched.Count} files with JDK {jdk.Major} for Java {info.JavaMajor}…");
        Workspace.DeleteFolder(Work);
        var edited = Path.Combine(Work, "edited");
        Directory.CreateDirectory(edited);
        try
        {
            // Edits first: they have to compile, and everything else is then compiled against them.
            if (changes.Modified.Count > 0)
            {
                var errors = await CompileAsync(changes.Modified.Order().ToList(), [], info, jdk, edited, cancel);
                if (errors.Count > 0) return Failed(errors, log);
            }

            // The original jar supplies every type, so the rest can be compiled in independent batches.
            var batches = untouched.Chunk(BatchSize).ToList();
            var results = new (string Classes, List<Diagnostic> Errors)[batches.Count];
            var finished = 0;
            await Parallel.ForEachAsync(Enumerable.Range(0, batches.Count),
                new ParallelOptions { MaxDegreeOfParallelism = ParallelBatches, CancellationToken = cancel }, async (index, token) =>
                {
                    results[index] = await CompileBatchAsync(batches[index], index, [edited], info, jdk, token);
                    log($"Batch {Interlocked.Increment(ref finished)} of {batches.Count} done.");
                });
            var diagnostics = results.SelectMany(result => result.Errors).OrderBy(item => item.Path, StringComparer.Ordinal).ThenBy(item => item.Line).ToList();
            var original = diagnostics.Select(item => item.Path).ToHashSet();

            // An untouched file may fail because of an edit elsewhere. Keeping its original class would then
            // produce a jar that crashes, so only files that also fail against the original game may fall back.
            if (!changes.IsEmpty && original.Count > 0)
            {
                var baseline = await CompileBatchAsync(original.Order().ToArray(), batches.Count, [], info, jdk, cancel);
                var known = baseline.Errors.Select(item => item.Path).ToHashSet();
                var broken = diagnostics.Where(item => !known.Contains(item.Path)).ToList();
                if (broken.Count > 0) return Failed(broken, log);
            }

            log("Packaging the jar…");
            var compiled = changes.Modified.Concat(untouched.Where(path => !original.Contains(path))).ToList();
            var jar = await Task.Run(() => Package([edited, .. results.Select(result => result.Classes)], compiled, changes.Deleted), cancel);
            log($"Built {Path.GetFileName(jar)}: {compiled.Count} files compiled, {original.Count} kept as original classes.");
            return new BuildReport(jar, compiled.Count, original.Order().ToList(), diagnostics);
        }
        finally { Workspace.DeleteFolder(Work); }
    }

    static BuildReport Failed(List<Diagnostic> errors, Action<string> log)
    {
        log($"Build failed. Errors: {errors.Count}, files: {errors.Select(item => item.Path).Distinct().Count()}.");
        return new BuildReport(null, 0, [], errors);
    }

    /// <summary>Compiles what it can: files with errors are left out and the others are tried again.</summary>
    async Task<(string Classes, List<Diagnostic> Errors)> CompileBatchAsync(
        IEnumerable<string> paths, int index, string[] extra, Workspace.Info info, JavaToolchain jdk, CancellationToken cancel)
    {
        var classes = Path.Combine(Work, "batch" + index);
        var pending = paths.ToList();
        var all = new List<Diagnostic>();
        while (true)
        {
            Workspace.DeleteFolder(classes);
            Directory.CreateDirectory(classes);
            if (pending.Count == 0) break;
            var errors = await CompileAsync(pending, extra, info, jdk, classes, cancel);
            if (errors.Count == 0) break;
            all.AddRange(errors);
            var failed = errors.Select(item => item.Path).ToHashSet();
            pending.RemoveAll(failed.Contains);
        }
        return (classes, all);
    }

    async Task<List<Diagnostic>> CompileAsync(
        List<string> paths, string[] extra, Workspace.Info info, JavaToolchain jdk, string classes, CancellationToken cancel)
    {
        var output = new List<string>();
        var status = await jdk.RunAsync("javac", workspace.Home, [
            "--release", info.JavaMajor.ToString(), "-encoding", "UTF-8", "-proc:none", "-implicit:none", "-nowarn", "-g", "-Xmaxerrs", "100000",
            "-classpath", string.Join(Path.PathSeparator, [.. extra, workspace.NamedJar, .. info.Classpath]),
            "-d", classes, .. paths.Select(workspace.SourceFile),
        ], output.Add, cancel);
        if (status == 0) return [];
        var diagnostics = Parse(output, Path.GetRelativePath(workspace.Home, workspace.Sources));
        if (diagnostics.Count == 0)
            throw new SourceException($"The Java compiler stopped with exit code {status}.\n" + string.Join('\n', output.TakeLast(15)));
        return diagnostics;
    }

    internal static List<Diagnostic> Parse(IEnumerable<string> lines, string sources)
    {
        var result = new List<Diagnostic>();
        foreach (var line in lines)
        {
            var marker = line.IndexOf(": error: ", StringComparison.Ordinal);
            if (marker < 0 || !line.StartsWith(sources, StringComparison.OrdinalIgnoreCase)) continue;
            var colon = line.LastIndexOf(':', marker - 1);
            if (colon <= sources.Length || !int.TryParse(line[(colon + 1)..marker], out var number)) continue;
            result.Add(new(line[(sources.Length + 1)..colon].Replace('\\', '/'), number, line[(marker + 9)..]));
        }
        return result;
    }

    string Package(List<string> classFolders, List<string> compiled, HashSet<string> deleted)
    {
        var replaced = compiled.Concat(deleted).Select(path => path[..^".java".Length]).ToHashSet();
        var jar = Path.Combine(workspace.Build, $"minecraft-{Path.GetFileName(workspace.Root)}.jar");
        using var source = ZipFile.OpenRead(workspace.NamedJar);
        using var output = new ZipArchive(File.Create(jar), ZipArchiveMode.Create);

        // The manifest comes first. Only its main section is kept: the rest are digests of Mojang's signature.
        var manifest = "Manifest-Version: 1.0";
        if (source.GetEntry("META-INF/MANIFEST.MF") is { } entry)
            using (var reader = new StreamReader(entry.Open()))
                manifest = reader.ReadToEnd().Replace("\r\n", "\n").Split("\n\n")[0].Trim('\n');
        using (var writer = new StreamWriter(output.CreateEntry("META-INF/MANIFEST.MF").Open(), new UTF8Encoding(false)))
            writer.Write(manifest + "\n\n");

        foreach (var old in source.Entries)
        {
            if (old.FullName.EndsWith('/') || old.FullName == "META-INF/MANIFEST.MF" || IsSignature(old.FullName)) continue;
            // Every class of a replaced file is dropped, so removed inner classes do not linger.
            if (old.FullName.EndsWith(".class") && replaced.Contains(OuterClass(old.FullName))) continue;
            using var input = old.Open();
            using var target = output.CreateEntry(old.FullName, CompressionLevel.Fastest).Open();
            input.CopyTo(target);
        }
        foreach (var folder in classFolders)
            foreach (var file in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories))
                output.CreateEntryFromFile(file, Path.GetRelativePath(folder, file).Replace('\\', '/'), CompressionLevel.Fastest);
        return jar;
    }

    /// <summary>Mojang's signature no longer matches; a jar that kept it would be refused by Java.</summary>
    static bool IsSignature(string name) => name.StartsWith("META-INF/") && Path.GetExtension(name) is ".SF" or ".RSA" or ".DSA" or ".EC";

    static string OuterClass(string entry)
    {
        var name = entry[..^".class".Length];
        var inner = name.IndexOf('$', name.LastIndexOf('/') + 1);
        return inner < 0 ? name : name[..inner];
    }
}
