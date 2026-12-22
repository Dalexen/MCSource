using System.Security.Cryptography;

namespace MCSource.Core;

static class Downloader
{
    static readonly HttpClient Client = new() { Timeout = TimeSpan.FromMinutes(30) };

    public static Task<string> TextAsync(string url, CancellationToken cancel = default) =>
        RetryAsync(() => Client.GetStringAsync(url, cancel), cancel);

    /// <summary>Downloads unless a file with the right checksum is already there. Checksums are SHA-1 or SHA-256 hex.</summary>
    public static async Task FetchAsync(string url, string target, string? checksum, Action<double>? progress, CancellationToken cancel)
    {
        if (File.Exists(target) && (checksum is null || await MatchesAsync(target, checksum, cancel))) return;
        Directory.CreateDirectory(Path.GetDirectoryName(target)!);
        var partial = target + ".part";
        await RetryAsync(async () =>
        {
            using (var response = await Client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancel))
            {
                response.EnsureSuccessStatusCode();
                var total = response.Content.Headers.ContentLength;
                await using var input = await response.Content.ReadAsStreamAsync(cancel);
                await using var output = File.Create(partial);
                var buffer = new byte[1 << 17];
                long done = 0;
                for (int count; (count = await input.ReadAsync(buffer, cancel)) > 0;)
                {
                    await output.WriteAsync(buffer.AsMemory(0, count), cancel);
                    done += count;
                    if (total > 0) progress?.Invoke((double)done / total.Value);
                }
            }
            if (checksum is not null && !await MatchesAsync(partial, checksum, cancel))
                throw new SourceException($"{Path.GetFileName(target)} did not match its published checksum.");
            File.Move(partial, target, overwrite: true);
            return true;
        }, cancel);
    }

    internal static async Task<bool> MatchesAsync(string file, string checksum, CancellationToken cancel)
    {
        await using var stream = File.OpenRead(file);
        var hash = checksum.Length == 64 ? await SHA256.HashDataAsync(stream, cancel) : await SHA1.HashDataAsync(stream, cancel);
        return Convert.ToHexString(hash).Equals(checksum, StringComparison.OrdinalIgnoreCase);
    }

    static async Task<T> RetryAsync<T>(Func<Task<T>> work, CancellationToken cancel)
    {
        for (var attempt = 1; ; attempt++)
        {
            try { return await work(); }
            catch (Exception) when (attempt < 4 && !cancel.IsCancellationRequested)
            {
                await Task.Delay(400 * attempt * attempt, cancel);
            }
        }
    }
}
