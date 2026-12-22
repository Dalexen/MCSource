using MCSource.Core;

namespace MCSource.App;

/// <summary>One line in the version list.</summary>
sealed record VersionRow(GameVersion Version, bool IsReady)
{
    public string Title => IsReady ? Version.Id + "  ✓" : Version.Id;
    public string Detail => Version.ReleaseTime.ToString("d") + (IsReady ? ", downloaded" : "");
    public override string ToString() => $"{Version.Id}, {Detail}"; // read by screen readers
}

/// <summary>A row that opens a file, optionally at a line.</summary>
sealed record PathRow(string Path, string Name, string Detail, int Line = 0)
{
    public static PathRow File(string path)
    {
        var slash = path.LastIndexOf('/');
        return new(path, path[(slash + 1)..^".java".Length], slash < 0 ? "" : path[..slash].Replace('/', '.'));
    }

    static string FileName(string path) => path[(path.LastIndexOf('/') + 1)..];
    public static PathRow Hit(SearchHit hit) => new(hit.Path, hit.Preview, $"{FileName(hit.Path)}, line {hit.Line}", hit.Line);
    public static PathRow Error(Diagnostic item) => new(item.Path, item.Message, $"{FileName(item.Path)}, line {item.Line}", item.Line);
    public override string ToString() => $"{Name}, {Detail}";
}

/// <summary>Path is null for packages.</summary>
sealed record FileNode(string Name, string? Path, List<FileNode> Children)
{
    public override string ToString() => Name;

    /// <summary>Builds the package tree; packages that only contain one other package are shown as one row.</summary>
    public static List<FileNode> Tree(IEnumerable<string> paths, int start = 0)
    {
        var groups = paths.ToLookup(path => path.IndexOf('/', start) is >= 0 and var slash ? path[start..slash] : "");
        var packages = groups.Where(group => group.Key != "").OrderBy(group => group.Key, StringComparer.Ordinal).Select(group =>
        {
            var children = Tree(group, start + group.Key.Length + 1);
            return children is [{ Path: null } only]
                ? new FileNode($"{group.Key}.{only.Name}", null, only.Children)
                : new FileNode(group.Key, null, children);
        });
        var files = groups[""].Order(StringComparer.Ordinal).Select(path => new FileNode(path[start..^".java".Length], path, []));
        return [.. packages, .. files];
    }
}
