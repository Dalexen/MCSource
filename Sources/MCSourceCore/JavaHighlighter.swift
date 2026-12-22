import Foundation

public enum JavaToken: Sendable {
    case keyword, type, string, number, comment, annotation, method
}

public struct JavaSpan: Sendable, Equatable {
    public let range: NSRange
    public let token: JavaToken
}

/// A single-pass scanner. Offsets are UTF-16 so they can be used directly with NSTextView.
public enum JavaHighlighter {
    private static let keywords: Set<String> = [
        "abstract", "assert", "boolean", "break", "byte", "case", "catch", "char", "class", "const", "continue",
        "default", "do", "double", "else", "enum", "extends", "final", "finally", "float", "for", "goto", "if",
        "implements", "import", "instanceof", "int", "interface", "long", "native", "new", "package", "private",
        "protected", "public", "record", "return", "sealed", "permits", "short", "static", "strictfp", "super",
        "switch", "synchronized", "this", "throw", "throws", "transient", "try", "var", "void", "volatile",
        "while", "yield", "true", "false", "null",
    ]

    public static func spans(in text: String) -> [JavaSpan] {
        let units = Array(text.utf16)
        let count = units.count
        var result: [JavaSpan] = []
        var i = 0
        func at(_ index: Int) -> UInt16 { index < count ? units[index] : 0 }
        func add(_ start: Int, _ end: Int, _ token: JavaToken) {
            result.append(JavaSpan(range: NSRange(location: start, length: end - start), token: token))
        }
        while i < count {
            let unit = units[i], start = i
            if unit == 47, at(i + 1) == 47 {  // line comment
                while i < count, units[i] != 10 { i += 1 }
                add(start, i, .comment)
            } else if unit == 47, at(i + 1) == 42 {  // block comment
                i += 2
                while i < count, !(units[i] == 42 && at(i + 1) == 47) { i += 1 }
                i = min(count, i + 2)
                add(start, i, .comment)
            } else if unit == 34, at(i + 1) == 34, at(i + 2) == 34 {  // text block
                i += 3
                while i < count, !(units[i] == 34 && at(i + 1) == 34 && at(i + 2) == 34) { i += units[i] == 92 ? 2 : 1 }
                i = min(count, i + 3)
                add(start, i, .string)
            } else if unit == 34 || unit == 39 {
                i += 1
                while i < count, units[i] != unit, units[i] != 10 { i += units[i] == 92 ? 2 : 1 }
                i = min(count, i + 1)
                add(start, i, .string)
            } else if isDigit(unit) {
                while i < count, isWord(units[i]) || (units[i] == 46 && isDigit(at(i + 1))) { i += 1 }
                add(start, i, .number)
            } else if unit == 64, isWord(at(i + 1)) {
                i += 1
                while i < count, isWord(units[i]) { i += 1 }
                add(start, i, String(decoding: units[start..<i], as: UTF16.self) == "@interface" ? .keyword : .annotation)
            } else if isWord(unit) {
                while i < count, isWord(units[i]) { i += 1 }
                if keywords.contains(String(decoding: units[start..<i], as: UTF16.self)) {
                    add(start, i, .keyword)
                } else if at(i) == 40 {
                    add(start, i, .method)
                } else if unit >= 65, unit <= 90, i - start == 1 || units[start..<i].contains(where: { $0 >= 97 && $0 <= 122 }) {
                    add(start, i, .type)
                }
            } else {
                i += 1
            }
        }
        return result
    }

    private static func isDigit(_ unit: UInt16) -> Bool { unit >= 48 && unit <= 57 }
    private static func isWord(_ unit: UInt16) -> Bool {
        isDigit(unit) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit == 95 || unit == 36 || unit > 127
    }
}

public enum JavaNavigation {
    /// Finds the file declaring `type` as seen from `path`: imports first, then the same package,
    /// then a name that is unique in the whole game.
    public static func file(for type: String, from path: String, text: String, among paths: Set<String>) -> String? {
        for line in text.split(separator: "\n") where line.hasPrefix("import ") && line.hasSuffix(".\(type);") {
            var parts = line.dropFirst("import ".count).dropLast().split(separator: ".")
            // An imported nested class lives in the file of its outer class.
            while !parts.isEmpty {
                let candidate = parts.joined(separator: "/") + ".java"
                if paths.contains(candidate) { return candidate }
                parts.removeLast()
            }
            return nil
        }
        let folder = (path as NSString).deletingLastPathComponent
        let sibling = folder.isEmpty ? "\(type).java" : "\(folder)/\(type).java"
        if paths.contains(sibling) { return sibling }
        let matches = paths.filter { $0.hasSuffix("/\(type).java") }
        return matches.count == 1 ? matches.first : nil
    }
}
