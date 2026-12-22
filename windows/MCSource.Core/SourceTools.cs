using System.Text;

namespace MCSource.Core;

public sealed record SearchHit(string Path, int Line, string Preview);

public static class SourceSearch
{
    public const int Limit = 1000;

    /// <summary>Finds lines containing the query, ignoring case. Stops at <see cref="Limit"/> hits.</summary>
    public static List<SearchHit> Find(string query, Workspace workspace, IReadOnlyList<string> paths, CancellationToken cancel = default)
    {
        if (query.Length == 0) return [];
        return paths.AsParallel().AsOrdered().WithCancellation(cancel).SelectMany(path =>
        {
            var text = File.ReadAllText(workspace.SourceFile(path));
            if (!text.Contains(query, StringComparison.OrdinalIgnoreCase)) return [];
            return text.Split('\n').Select((line, index) => (line, index))
                .Where(item => item.line.Contains(query, StringComparison.OrdinalIgnoreCase))
                .Select(item => new SearchHit(path, item.index + 1, item.line.Trim() is { Length: > 200 } text ? text[..200] : item.line.Trim()));
        }).Take(Limit).ToList();
    }
}

public enum JavaToken { Keyword, Type, String, Number, Comment, Annotation, Method }

public readonly record struct JavaSpan(int Start, int Length, JavaToken Token);

/// <summary>A single-pass scanner for syntax colours.</summary>
public static class JavaHighlighter
{
    static readonly HashSet<string> Keywords = [.. """
        abstract assert boolean break byte case catch char class const continue default do double else enum extends final
        finally float for goto if implements import instanceof int interface long native new package private protected public
        record return sealed permits short static strictfp super switch synchronized this throw throws transient try var void
        volatile while yield true false null
        """.Split((char[])[' ', '\n', '\r'], StringSplitOptions.RemoveEmptyEntries)];

    public static List<JavaSpan> Spans(string text)
    {
        var result = new List<JavaSpan>();
        var i = 0;
        char At(int index) => index < text.Length ? text[index] : '\0';
        bool Next(string part) => string.CompareOrdinal(text, i, part, 0, part.Length) == 0;
        while (i < text.Length)
        {
            var start = i;
            JavaToken? token = null;
            if (Next("//")) { while (i < text.Length && text[i] != '\n') i++; token = JavaToken.Comment; }
            else if (Next("/*")) { i += 2; while (i < text.Length && !Next("*/")) i++; i += 2; token = JavaToken.Comment; }
            else if (Next("\"\"\"")) { i += 3; while (i < text.Length && !Next("\"\"\"")) i += text[i] == '\\' ? 2 : 1; i += 3; token = JavaToken.String; }
            else if (text[i] is '"' or '\'')
            {
                i++;
                while (i < text.Length && text[i] != text[start] && text[i] != '\n') i += text[i] == '\\' ? 2 : 1;
                i++;
                token = JavaToken.String;
            }
            else if (char.IsAsciiDigit(text[i])) { while (IsWord(At(i)) || (At(i) == '.' && char.IsAsciiDigit(At(i + 1)))) i++; token = JavaToken.Number; }
            else if (text[i] == '@' && IsWord(At(i + 1)))
            {
                i++;
                while (IsWord(At(i))) i++;
                token = text[start..i] == "@interface" ? JavaToken.Keyword : JavaToken.Annotation;
            }
            else if (IsWord(text[i]))
            {
                while (IsWord(At(i))) i++;
                var word = text[start..i];
                if (Keywords.Contains(word)) token = JavaToken.Keyword;
                else if (At(i) == '(') token = JavaToken.Method;
                // Constants such as MAX_SIZE are not types.
                else if (char.IsAsciiLetterUpper(word[0]) && (word.Length == 1 || word.Any(char.IsAsciiLetterLower))) token = JavaToken.Type;
            }
            else i++;
            i = Math.Min(i, text.Length);
            if (token is { } kind) result.Add(new(start, i - start, kind));
        }
        return result;
    }

    static bool IsWord(char c) => char.IsAsciiLetterOrDigit(c) || c is '_' or '$' || c > 127;
}

public static class JavaNavigation
{
    /// <summary>
    /// Finds the file declaring a type as seen from another file: imports first, then the same package,
    /// then a name that is unique in the whole game.
    /// </summary>
    public static string? FindFile(string type, string from, string text, IReadOnlySet<string> paths)
    {
        foreach (var line in text.Split('\n').Select(line => line.Trim()))
        {
            if (!line.StartsWith("import ") || !line.EndsWith($".{type};")) continue;
            // An imported nested class lives in the file of its outer class.
            for (var name = line["import ".Length..^1].Replace('.', '/'); name.Contains('/'); name = name[..name.LastIndexOf('/')])
                if (paths.Contains(name + ".java")) return name + ".java";
            return null;
        }
        var slash = from.LastIndexOf('/');
        var sibling = from[..(slash + 1)] + type + ".java";
        if (paths.Contains(sibling)) return sibling;
        var matches = paths.Where(path => path.EndsWith($"/{type}.java")).Take(2).ToList();
        return matches.Count == 1 ? matches[0] : null;
    }
}
