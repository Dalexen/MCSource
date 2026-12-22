using System.Text;

namespace MCSource.Core;

/// <summary>Turns Mojang's ProGuard mapping file into the Tiny v2 format that Tiny Remapper reads.</summary>
static class MappingConverter
{
    public static string ToTiny(string proguard)
    {
        var output = new StringBuilder("tiny\t2\t0\tnamed\tofficial\n");
        foreach (var raw in proguard.Split('\n'))
        {
            var line = raw.TrimEnd('\r');
            var arrow = line.IndexOf(" -> ", StringComparison.Ordinal);
            if (line.StartsWith('#') || arrow < 0) continue;
            var target = line[(arrow + 4)..];
            if (line[0] != ' ')
                output.Append($"c\t{Internal(line[..arrow])}\t{Internal(target.TrimEnd(':'))}\n");
            else if (Member(line[..arrow].TrimStart()) is { } member)
                output.Append($"\t{member.Kind}\t{member.Descriptor}\t{member.Name}\t{target}\n");
        }
        return output.ToString();
    }

    static (char Kind, string Descriptor, string Name)? Member(string declaration)
    {
        // Methods look like "12:14:void tick(int,java.lang.String)"; fields like "int count".
        while (char.IsAsciiDigit(declaration[0])) declaration = declaration[(declaration.IndexOf(':') + 1)..];
        var space = declaration.IndexOf(' ');
        if (space < 0) return null;
        var type = declaration[..space];
        var rest = declaration[(space + 1)..];
        var open = rest.IndexOf('(');
        if (open < 0) return ('f', Descriptor(type), rest);
        var name = rest[..open];
        // Constructors keep their name; dotted names are inlined code from other classes.
        if (name.StartsWith('<') || name.Contains('.')) return null;
        var arguments = rest[(open + 1)..rest.IndexOf(')')].Split(',', StringSplitOptions.RemoveEmptyEntries).Select(Descriptor);
        return ('m', $"({string.Concat(arguments)}){Descriptor(type)}", name);
    }

    static string Descriptor(string type) => type.EndsWith("[]") ? "[" + Descriptor(type[..^2]) : type switch
    {
        "void" => "V", "boolean" => "Z", "byte" => "B", "char" => "C", "short" => "S",
        "int" => "I", "long" => "J", "float" => "F", "double" => "D", _ => $"L{Internal(type)};",
    };

    static string Internal(string name) => name.Replace('.', '/');
}
