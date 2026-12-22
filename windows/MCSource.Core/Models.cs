using System.Text.Json;
using System.Text.Json.Serialization;

namespace MCSource.Core;

public enum GameSide { Client, Server }

public sealed class SourceException(string message) : Exception(message);

/// <summary>One entry of Mojang's version manifest.</summary>
public sealed record GameVersion(string Id, string Type, string Url, DateTimeOffset ReleaseTime, string? Sha1)
{
    static readonly DateTimeOffset FirstUnobfuscated = new(2025, 12, 16, 0, 0, 0, TimeSpan.Zero);
    static readonly DateTimeOffset FirstOfficialMappings = new(2019, 9, 4, 0, 0, 0, TimeSpan.Zero);

    [JsonIgnore] public bool IsRelease => Type == "release";

    /// <summary>Snapshots, pre-releases, release candidates and experimental builds.</summary>
    [JsonIgnore] public bool IsSnapshot => !IsRelease && !Type.StartsWith("old_");

    /// <summary>Mojang ships these jars with real names, so no mappings are needed.</summary>
    [JsonIgnore]
    public bool IsUnobfuscated => Type == "unobfuscated" || ReleaseTime >= FirstUnobfuscated
        || Id is "c0.0.13a" or "c0.0.11a" || Id.StartsWith("rd-");

    /// <summary>Same rule as mcsrc: readable source needs real names or published Mojang mappings.</summary>
    [JsonIgnore]
    public bool IsSupported => IsUnobfuscated
        || (Id != "1.14_combat-3" && (ReleaseTime >= FirstOfficialMappings || Id == "1.14.4"));
}

public sealed record RemoteFile(string Url, string? Sha1, string? Path);

public sealed record LibraryDownloads(RemoteFile? Artifact);
public sealed record RuleOs(string? Name);
public sealed record LibraryRule(string Action, RuleOs? Os);

public sealed record Library(string Name, LibraryDownloads? Downloads, LibraryRule[]? Rules)
{
    /// <summary>Mojang's rules are applied in order; the last one that matches wins.</summary>
    public bool AppliesTo(string os)
    {
        if (Rules is null or { Length: 0 }) return true;
        var allowed = false;
        foreach (var rule in Rules)
            if (rule.Os?.Name is null || rule.Os.Name == os) allowed = rule.Action == "allow";
        return allowed;
    }
}

public sealed record JavaVersion(int MajorVersion);

public sealed record VersionDetails(string Id, Dictionary<string, RemoteFile> Downloads, Library[] Libraries, JavaVersion? JavaVersion)
{
    public int JavaMajor => Math.Max(8, JavaVersion?.MajorVersion ?? 8);

    public static string CurrentOs => OperatingSystem.IsWindows() ? "windows" : OperatingSystem.IsMacOS() ? "osx" : "linux";

    /// <summary>Jars for the compile classpath. Native bundles hold no classes, so they are skipped.</summary>
    public List<RemoteFile> ClasspathFiles(string os) => Libraries
        .Where(library => library.AppliesTo(os) && !library.Name.Contains("natives"))
        .Select(library => library.Downloads?.Artifact)
        .OfType<RemoteFile>().Where(file => file.Path is not null)
        .DistinctBy(file => file.Path).ToList();
}

static class Json
{
    public static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web);
    public static T Parse<T>(string text) =>
        JsonSerializer.Deserialize<T>(text, Options) ?? throw new SourceException("Unexpected empty data.");
}
