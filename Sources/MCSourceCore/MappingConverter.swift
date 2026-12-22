import Foundation

/// Turns Mojang's ProGuard mapping file into the Tiny v2 format that Tiny Remapper reads.
enum MappingConverter {
    static func tiny(fromProGuard text: String) -> String {
        var output = "tiny\t2\t0\tnamed\tofficial\n"
        output.reserveCapacity(text.utf8.count)
        text.enumerateLines { line, _ in
            guard !line.hasPrefix("#"), let arrow = line.range(of: " -> ") else { return }
            let target = line[arrow.upperBound...]
            if !line.hasPrefix(" ") {
                output += "c\t\(internalName(line[..<arrow.lowerBound]))\t\(internalName(target.dropLast()))\n"
            } else if let member = member(line[..<arrow.lowerBound].drop(while: { $0 == " " })) {
                output += "\t\(member.kind)\t\(member.descriptor)\t\(member.name)\t\(target)\n"
            }
        }
        return output
    }

    private static func member(_ source: Substring) -> (kind: String, descriptor: String, name: Substring)? {
        // Methods look like "12:14:void tick(int,java.lang.String)"; fields like "int count".
        var declaration = source
        while let first = declaration.first, first.isNumber, let colon = declaration.firstIndex(of: ":") {
            declaration = declaration[declaration.index(after: colon)...]
        }
        guard let space = declaration.firstIndex(of: " ") else { return nil }
        let type = declaration[..<space]
        let rest = declaration[declaration.index(after: space)...]
        guard let open = rest.firstIndex(of: "("), let close = rest.firstIndex(of: ")") else {
            return ("f", descriptor(type), rest)
        }
        let name = rest[..<open]
        // Constructors keep their name; dotted names are inlined code from other classes.
        if name.hasPrefix("<") || name.contains(".") { return nil }
        let arguments = rest[rest.index(after: open)..<close].split(separator: ",").map(descriptor).joined()
        return ("m", "(\(arguments))\(descriptor(type))", name)
    }

    static func descriptor(_ type: Substring) -> String {
        if type.hasSuffix("[]") { return "[" + descriptor(type.dropLast(2)) }
        switch type {
        case "void": return "V"
        case "boolean": return "Z"
        case "byte": return "B"
        case "char": return "C"
        case "short": return "S"
        case "int": return "I"
        case "long": return "J"
        case "float": return "F"
        case "double": return "D"
        default: return "L\(internalName(type));"
        }
    }

    private static func internalName(_ name: Substring) -> String {
        name.replacingOccurrences(of: ".", with: "/")
    }
}
