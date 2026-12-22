import Foundation

enum Archive {
    static func entries(of zip: URL) async throws -> [String] {
        let lines = LineCollector()
        let status = try await ProcessRunner.run(URL(filePath: "/usr/bin/unzip"), ["-Z1", zip.path], onLine: lines.add)
        guard status == 0 else { throw SourceError("\(zip.lastPathComponent) is not a readable archive.") }
        return lines.all
    }

    /// `unzip` drops leading "../" components itself, so entries stay inside `folder`.
    static func extract(_ zip: URL, _ patterns: [String] = [], to folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let status = try await ProcessRunner.run(
            URL(filePath: "/usr/bin/unzip"), ["-qo", zip.path] + patterns + ["-d", folder.path])
        guard status == 0 else { throw SourceError("Could not unpack \(zip.lastPathComponent) (unzip exit code \(status)).") }
    }
}

final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
    func tail(_ count: Int) -> String { all.suffix(count).joined(separator: "\n") }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int { lock.withLock { value += 1; return value } }
}
