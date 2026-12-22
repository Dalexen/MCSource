import Foundation

public struct SearchHit: Identifiable, Hashable, Sendable {
    public var id: String { "\(path):\(line)" }
    public let path: String
    public let line: Int
    public let preview: String
}

public enum SourceSearch {
    public static let limit = 1000

    /// Finds lines containing `query`, ignoring the case of ASCII letters. Stops at `limit` hits.
    public static func find(_ query: String, in folder: URL, paths: [String]) async -> [SearchHit] {
        let needle = query.utf8.map(lowercase)
        guard !needle.isEmpty else { return [] }
        let chunk = max(1, paths.count / 32)
        return await withTaskGroup(of: (Int, [SearchHit]).self) { group in
            for start in stride(from: 0, to: paths.count, by: chunk) {
                group.addTask {
                    var hits: [SearchHit] = []
                    for path in paths[start..<min(start + chunk, paths.count)] {
                        if Task.isCancelled || hits.count >= limit { break }
                        guard let data = try? Data(contentsOf: folder.appending(path: path)) else { continue }
                        hits += matches(needle, in: [UInt8](data), path: path)
                    }
                    return (start, hits)
                }
            }
            var parts: [(Int, [SearchHit])] = []
            for await part in group { parts.append(part) }
            return Array(parts.sorted { $0.0 < $1.0 }.flatMap(\.1).prefix(limit))
        }
    }

    private static func matches(_ needle: [UInt8], in bytes: [UInt8], path: String) -> [SearchHit] {
        let folded = bytes.map(lowercase)
        var hits: [SearchHit] = []
        var line = 1, counted = 0, position = 0
        folded.withUnsafeBufferPointer { text in
            while position < text.count,
                  let found = memmem(text.baseAddress! + position, text.count - position, needle, needle.count) {
                let index = UnsafeRawPointer(found) - UnsafeRawPointer(text.baseAddress!)
                while counted < index {
                    if text[counted] == 10 { line += 1 }
                    counted += 1
                }
                let start = (text[..<index].lastIndex(of: 10) ?? -1) + 1
                let end = text[index...].firstIndex(of: 10) ?? text.count
                let preview = String(decoding: bytes[start..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                hits.append(SearchHit(path: path, line: line, preview: String(preview.prefix(200))))
                position = end + 1  // one hit per line
            }
        }
        return hits
    }

    private static func lowercase(_ byte: UInt8) -> UInt8 { byte >= 65 && byte <= 90 ? byte + 32 : byte }
}
