using System.Text.Json;

namespace MCSource.Core;

/// <summary>Where everything lives on disk. Libraries and tools are shared between versions.</summary>
public sealed class Storage(string? root = null)
{
    public string Root { get; } = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root ?? Environment.GetEnvironmentVariable("MCSOURCE_HOME")
        ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MCSource")));

    internal string ManifestCache => Path.Combine(Root, "versions.json");
    internal string Tools => Path.Combine(Root, "tools");
    internal string Libraries => Path.Combine(Root, "libraries");

    static string Suffix(GameSide side) => side == GameSide.Client ? "-client" : "-server";

    public Workspace Workspace(string id, GameSide side) =>
        new(Path.Combine(Root, "versions", id.Replace('/', '_').Replace('\\', '_') + Suffix(side)));

    public HashSet<string> ReadyVersions(GameSide side)
    {
        var folder = Path.Combine(Root, "versions");
        if (!Directory.Exists(folder)) return [];
        return Directory.GetDirectories(folder).Select(path => Path.GetFileName(path))
            .Where(name => name.EndsWith(Suffix(side))).Select(name => name[..^Suffix(side).Length])
            .Where(id => Workspace(id, side).IsReady).ToHashSet();
    }
}

public sealed record Changes(HashSet<string> Modified, HashSet<string> Deleted)
{
    public bool IsEmpty => Modified.Count == 0 && Deleted.Count == 0;
}

/// <summary>The files of one version and side. Source paths are relative and always use forward slashes.</summary>
public sealed record Workspace(string Root)
{
    /// <summary>The storage folder, which holds everything Java has to read.</summary>
    internal string Home => Path.GetDirectoryName(Path.GetDirectoryName(Root))!;

    internal sealed record Info(int JavaMajor, string[] Classpath);

    /// <summary>Sources the user can edit.</summary>
    public string Sources => Path.Combine(Root, "src");
    /// <summary>Untouched decompiler output, used to find and revert edits.</summary>
    public string Pristine => Path.Combine(Root, "pristine");
    public string Build => Path.Combine(Root, "build");
    internal string DownloadedJar => Path.Combine(Root, "original.jar");
    /// <summary>The game jar with readable names; also the compile classpath.</summary>
    internal string NamedJar => Path.Combine(Root, "named.jar");
    string InfoFile => Path.Combine(Root, "ready.json");

    public bool IsReady => File.Exists(InfoFile);
    internal Info ReadInfo() => Json.Parse<Info>(File.ReadAllText(InfoFile));
    internal void WriteInfo(Info info) => File.WriteAllText(InfoFile, JsonSerializer.Serialize(info, Json.Options));

    public string SourceFile(string path) => Path.Combine(Sources, path.Replace('/', Path.DirectorySeparatorChar));
    public string PristineFile(string path) => Path.Combine(Pristine, path.Replace('/', Path.DirectorySeparatorChar));

    static Dictionary<string, FileInfo> JavaFiles(string folder) => !Directory.Exists(folder) ? [] :
        new DirectoryInfo(folder).EnumerateFiles("*.java", SearchOption.AllDirectories)
            .ToDictionary(file => Path.GetRelativePath(folder, file.FullName).Replace('\\', '/'));

    public List<string> SourcePaths() => JavaFiles(Sources).Keys.Order(StringComparer.Ordinal).ToList();

    public Changes FindChanges()
    {
        var current = JavaFiles(Sources);
        var original = JavaFiles(Pristine);
        // The copy keeps modification dates, so contents are only read when size and date do not settle it.
        var modified = current.Where(pair => !original.TryGetValue(pair.Key, out var old)
            || pair.Value.Length != old.Length
            || (pair.Value.LastWriteTimeUtc != old.LastWriteTimeUtc && !SameContent(pair.Value.FullName, old.FullName)));
        return new Changes(modified.Select(pair => pair.Key).ToHashSet(), original.Keys.Except(current.Keys).ToHashSet());
    }

    public bool IsChanged(string path) =>
        !File.Exists(PristineFile(path)) || !File.Exists(SourceFile(path)) || !SameContent(SourceFile(path), PristineFile(path));

    static bool SameContent(string left, string right) => File.ReadAllBytes(left).AsSpan().SequenceEqual(File.ReadAllBytes(right));

    public void Revert(string path)
    {
        if (!File.Exists(PristineFile(path))) throw new SourceException("This file was not part of the original source.");
        File.Copy(PristineFile(path), SourceFile(path), overwrite: true);
    }

    /// <summary>Copies the current source into a new folder inside <paramref name="parent"/>. Nothing there is replaced.</summary>
    public string Export(string parent, string name)
    {
        var target = Path.Combine(parent, name);
        for (var number = 2; Directory.Exists(target) || File.Exists(target); number++) target = Path.Combine(parent, $"{name} {number}");
        CopyFolder(Sources, target);
        return target;
    }

    public void Remove() => Directory.Delete(Root, recursive: true);

    internal static void CopyFolder(string from, string to)
    {
        Directory.CreateDirectory(to);
        foreach (var folder in Directory.EnumerateDirectories(from, "*", SearchOption.AllDirectories))
            Directory.CreateDirectory(Path.Combine(to, Path.GetRelativePath(from, folder)));
        foreach (var file in Directory.EnumerateFiles(from, "*", SearchOption.AllDirectories))
            File.Copy(file, Path.Combine(to, Path.GetRelativePath(from, file)));
    }

    internal static void DeleteFolder(string folder)
    {
        if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
    }
}
