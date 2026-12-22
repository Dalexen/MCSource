using System.Diagnostics;
using System.Text;

namespace MCSource.Core;

public sealed record JavaToolchain(string Home, int Major)
{
    string Tool(string name) => Path.Combine(Home, "bin", OperatingSystem.IsWindows() ? name + ".exe" : name);

    /// <summary>Every JDK (not a bare JRE) in the places Windows installers use, newest first.</summary>
    public static List<JavaToolchain> Installed()
    {
        var homes = new List<string?> { Environment.GetEnvironmentVariable("JAVA_HOME") };
        foreach (var folder in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
            if (folder.Length > 0) homes.Add(Path.GetDirectoryName(folder.TrimEnd('/', '\\')));
        var programs = new[]
        {
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs"),
        };
        var vendors = new[] { "Java", "Eclipse Adoptium", "Microsoft", "Zulu", "Amazon Corretto", "BellSoft", "OpenJDK" };
        var parents = programs.SelectMany(_ => vendors, Path.Combine)
            .Append(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".jdks"));
        foreach (var parent in parents)
            if (Directory.Exists(parent)) homes.AddRange(Directory.GetDirectories(parent));

        return homes.Where(home => !string.IsNullOrEmpty(home)).Select(home => Path.GetFullPath(home!))
            .Distinct(StringComparer.OrdinalIgnoreCase).Select(Read).OfType<JavaToolchain>()
            .OrderByDescending(jdk => jdk.Major).ToList();
    }

    static JavaToolchain? Read(string home)
    {
        try
        {
            var jdk = new JavaToolchain(home, 0);
            if (!File.Exists(jdk.Tool("javac")) || !File.Exists(Path.Combine(home, "release"))) return null;
            return ParseMajor(File.ReadAllText(Path.Combine(home, "release"))) is { } major ? jdk with { Major = major } : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }

    internal static int? ParseMajor(string release)
    {
        var line = release.Split('\n').FirstOrDefault(text => text.StartsWith("JAVA_VERSION="));
        var parts = line?["JAVA_VERSION=".Length..].Trim().Trim('"').Split('.', '-', '+', '_');
        if (parts is null || !int.TryParse(parts[0], out var first)) return null;
        return first == 1 && parts.Length > 1 && int.TryParse(parts[1], out var old) ? old : first;
    }

    /// <summary>The closest JDK that is new enough. Vineflower and Tiny Remapper need at least Java 17 themselves.</summary>
    public static JavaToolchain Best(int gameMajor, List<JavaToolchain>? installed = null)
    {
        installed ??= Installed();
        var needed = Math.Max(17, gameMajor);
        if (installed.Where(jdk => jdk.Major >= needed).MinBy(jdk => jdk.Major) is { } match) return match;
        var have = installed.Count == 0 ? "none was found" : "found only Java " + string.Join(", ", installed.Select(jdk => jdk.Major));
        throw new SourceException($"This version needs a Java Development Kit, version {needed} or newer ({have}). Install one from adoptium.net, then try again.");
    }

    /// <summary>
    /// Runs java or javac and passes on each output line. Arguments go through a file, because
    /// a Windows command line is too short for the game's library list. Paths inside the folder are made
    /// relative to it: Java on Windows misreads arguments with letters outside the system code page, which
    /// the folder may contain as part of the user's name. Cancelling stops the tool.
    /// </summary>
    internal async Task<int> RunAsync(string tool, string folder, IEnumerable<string> arguments, Action<string> onLine, CancellationToken cancel)
    {
        cancel.ThrowIfCancellationRequested();
        var argumentFile = $"arguments-{Guid.NewGuid():N}.txt";
        try
        {
            var quoted = arguments.Select(text => "\"" + text.Replace(folder + Path.DirectorySeparatorChar, "").Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"");
            await File.WriteAllLinesAsync(Path.Combine(folder, argumentFile), quoted, new UTF8Encoding(false), cancel);
            var start = new ProcessStartInfo(Tool(tool))
            {
                RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = folder,
                StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
            };
            // JVM options are not allowed inside javac's argument file, so these are passed directly.
            var jvm = tool == "javac" ? "-J" : "";
            foreach (var option in new[] { "stdout.encoding=UTF-8", "stderr.encoding=UTF-8", "user.language=en" })
                start.ArgumentList.Add($"{jvm}-D{option}");
            if (tool == "javac") start.ArgumentList.Add($"-J-Xmx{CompileHeap}m");
            start.ArgumentList.Add("@" + argumentFile);
            using var process = new Process { StartInfo = start };
            var gate = new object();
            void Receive(object _, DataReceivedEventArgs e) { if (e.Data is { } line) lock (gate) onLine(line); }
            process.OutputDataReceived += Receive;
            process.ErrorDataReceived += Receive;
            process.Start();
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            try { await process.WaitForExitAsync(cancel); }
            catch (OperationCanceledException)
            {
                process.Kill(entireProcessTree: true);
                await process.WaitForExitAsync(CancellationToken.None);
                throw;
            }
            return process.ExitCode;
        }
        finally { File.Delete(Path.Combine(folder, argumentFile)); }
    }

    const int CompileHeap = 1536;

    /// <summary>Enough for the largest versions without pushing an 8 GB PC into swapping.</summary>
    internal static int DecompileHeap =>
        (int)Math.Clamp(GC.GetGCMemoryInfo().TotalAvailableMemoryBytes / (1 << 20) * 3 / 8, 1536, 4096);
}
