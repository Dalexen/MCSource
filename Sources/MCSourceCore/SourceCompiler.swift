import Foundation

public enum BuildMode: Sendable {
    /// Compile only edited files and put them into a copy of the game jar.
    case changes
    /// Compile everything. Files the decompiler could not restore keep Mojang's original bytecode.
    case everything
}

public struct Diagnostic: Identifiable, Hashable, Sendable {
    public let id: Int
    public let path: String
    public let line: Int
    public let message: String
}

public struct BuildReport: Sendable {
    /// Nil when the build failed.
    public let jar: URL?
    public let compiledFiles: Int
    /// Untouched files that did not compile and were taken from the original jar.
    public let originalFiles: [String]
    public let diagnostics: [Diagnostic]
    public let duration: TimeInterval
}

public struct SourceCompiler: Sendable {
    let workspace: Workspace

    public init(workspace: Workspace) { self.workspace = workspace }

    public func build(_ mode: BuildMode, log: @escaping @Sendable (String) -> Void) async throws -> BuildReport {
        let started = Date()
        let info = try workspace.info()
        let jdk = try JavaToolchain.best(for: info.javaMajor)
        let changes = workspace.changes()
        let files = FileManager.default
        try files.createDirectory(at: workspace.build, withIntermediateDirectories: true)

        let untouched = mode == .everything ? workspace.sourcePaths().filter { !changes.modified.contains($0) } : []
        if untouched.isEmpty && changes.isEmpty {
            throw SourceError("Nothing has been edited yet, so there is nothing to compile. Use Compile Everything to rebuild the whole game.")
        }
        log("Compiling \(changes.modified.count + untouched.count) files with JDK \(jdk.major) for Java \(info.javaMajor)…")
        try? files.removeItem(at: work)
        defer { try? files.removeItem(at: work) }

        func failed(_ diagnostics: [Diagnostic]) -> BuildReport {
            let count = Set(diagnostics.map(\.path)).count
            log("Build failed. Errors: \(diagnostics.count), files: \(count).")
            return BuildReport(jar: nil, compiledFiles: 0, originalFiles: [], diagnostics: Self.numbered(diagnostics),
                               duration: Date().timeIntervalSince(started))
        }

        // Edits first: they have to compile, and everything else is then compiled against them.
        let edited = work.appending(path: "edited")
        try files.createDirectory(at: edited, withIntermediateDirectories: true)
        if !changes.modified.isEmpty {
            let errors = try await compile(changes.modified.sorted(), against: [], info: info, jdk: jdk, into: edited, heap: Self.batchHeap)
            if !errors.isEmpty { return failed(errors) }
        }

        // The original jar supplies every type, so the rest can be compiled in independent batches.
        // That keeps memory low, and a file that fails only repeats its own batch.
        let batches = stride(from: 0, to: untouched.count, by: Self.batchSize).map {
            Array(untouched[$0..<min($0 + Self.batchSize, untouched.count)])
        }
        let finished = Counter()
        let results = try await withThrowingTaskGroup(of: BatchResult.self) { group in
            var results: [BatchResult] = []
            for (index, batch) in batches.enumerated() {
                if index >= Self.parallelBatches, let result = try await group.next() { results.append(result) }
                group.addTask {
                    let result = try await compileBatch(batch, index: index, against: [edited], info: info, jdk: jdk)
                    log("Batch \(finished.increment()) of \(batches.count) done.")
                    return result
                }
            }
            for try await result in group { results.append(result) }
            return results
        }
        let diagnostics = results.flatMap(\.diagnostics).sorted { ($0.path, $0.line) < ($1.path, $1.line) }
        let original = Set(diagnostics.map(\.path))

        // An untouched file may fail because of an edit elsewhere. Keeping its original class would then
        // produce a jar that crashes, so only files that also fail against the original game may fall back.
        if !changes.isEmpty && !original.isEmpty {
            let baseline = try await compileBatch(original.sorted(), index: batches.count, against: [], info: info, jdk: jdk)
            let broken = original.subtracting(baseline.diagnostics.map(\.path))
            if !broken.isEmpty { return failed(diagnostics.filter { broken.contains($0.path) }) }
        }

        log("Packaging the jar…")
        let compiled = changes.modified.sorted() + untouched.filter { !original.contains($0) }
        let jar = try await package([edited] + results.map(\.classes), compiled: compiled, deleted: changes.deleted, jdk: jdk)
        log("Built \(jar.lastPathComponent): \(compiled.count) files compiled, \(original.count) kept as original classes.")
        return BuildReport(
            jar: jar, compiledFiles: compiled.count, originalFiles: original.sorted(),
            diagnostics: Self.numbered(diagnostics), duration: Date().timeIntervalSince(started))
    }

    private struct BatchResult: Sendable {
        let classes: URL
        let diagnostics: [Diagnostic]
    }

    private static let batchSize = 800
    private static let batchHeap = 1536
    private static var parallelBatches: Int {
        min(4, max(1, Int(ProcessInfo.processInfo.physicalMemory >> 33)))  // one per 8 GB
    }

    private var work: URL { workspace.build.appending(path: "work") }

    private static func numbered(_ diagnostics: [Diagnostic]) -> [Diagnostic] {
        diagnostics.enumerated().map { Diagnostic(id: $0, path: $1.path, line: $1.line, message: $1.message) }
    }

    /// Compiles what it can: files with errors are left out and the others are tried again.
    private func compileBatch(
        _ paths: [String], index: Int, against extra: [URL], info: Workspace.Info, jdk: JavaToolchain
    ) async throws -> BatchResult {
        let classes = work.appending(path: "batch\(index)")
        var pending = paths
        var diagnostics: [Diagnostic] = []
        while true {
            try? FileManager.default.removeItem(at: classes)
            try FileManager.default.createDirectory(at: classes, withIntermediateDirectories: true)
            if pending.isEmpty { break }
            let errors = try await compile(pending, against: extra, info: info, jdk: jdk, into: classes, heap: Self.batchHeap)
            if errors.isEmpty { break }
            diagnostics += errors
            let failed = Set(errors.map(\.path))
            pending.removeAll(where: failed.contains)
        }
        return BatchResult(classes: classes, diagnostics: diagnostics)
    }

    private func compile(
        _ paths: [String], against extra: [URL], info: Workspace.Info, jdk: JavaToolchain, into classes: URL, heap: Int
    ) async throws -> [Diagnostic] {
        let base = workspace.sources.path + "/"
        let list = classes.appendingPathExtension("txt")
        let quoted = paths.map { path in
            "\"" + (base + path).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        try quoted.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)

        let output = LineCollector()
        let status = try await ProcessRunner.run(jdk.javac, [
            "-J-Xmx\(heap)m", "-J-Duser.language=en",
            "--release", "\(info.javaMajor)", "-encoding", "UTF-8",
            "-proc:none", "-implicit:none", "-nowarn", "-g", "-Xmaxerrs", "100000",
            "-classpath", (extra.map(\.path) + [workspace.namedJar.path] + info.classpath).joined(separator: ":"),
            "-d", classes.path, "@" + list.path,
        ], onLine: output.add)
        let diagnostics = Self.parse(output.all, base: base)
        if status != 0 && diagnostics.isEmpty {
            throw SourceError("The Java compiler stopped with exit code \(status).\n" + output.tail(15))
        }
        return status == 0 ? [] : diagnostics
    }

    static func parse(_ lines: [String], base: String) -> [Diagnostic] {
        var result: [Diagnostic] = []
        for line in lines where line.hasPrefix(base) {
            guard let marker = line.range(of: ": error: ") else { continue }
            let location = line[..<marker.lowerBound]
            guard let colon = location.lastIndex(of: ":"), let number = Int(location[location.index(after: colon)...]) else { continue }
            result.append(Diagnostic(
                id: result.count, path: String(location[..<colon].dropFirst(base.count)),
                line: number, message: String(line[marker.upperBound...])))
        }
        return result
    }

    private func package(_ classes: [URL], compiled: [String], deleted: Set<String>, jdk: JavaToolchain) async throws -> URL {
        let files = FileManager.default
        let stage = workspace.build.appending(path: "stage")
        try? files.removeItem(at: stage)
        defer { try? files.removeItem(at: stage) }
        try await Archive.extract(workspace.namedJar, to: stage)

        // Drop the old classes of replaced files first, so removed inner classes do not linger.
        let replaced = Set((compiled + deleted).map { String($0.dropLast(".java".count)) })
        for folder in Set(replaced.map { ($0 as NSString).deletingLastPathComponent }) {
            let directory = stage.appending(path: folder)
            for name in (try? files.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".class") {
                let outer = name.dropLast(".class".count).prefix { $0 != "$" }
                if replaced.contains(folder.isEmpty ? String(outer) : "\(folder)/\(outer)") {
                    try files.removeItem(at: directory.appending(path: name))
                }
            }
        }
        guard try await ProcessRunner.run(URL(filePath: "/usr/bin/ditto"), classes.map(\.path) + [stage.path]) == 0 else {
            throw SourceError("Could not copy the compiled classes.")
        }

        // Mojang's signature no longer matches; a jar that kept it would be refused by Java.
        let metadata = stage.appending(path: "META-INF")
        for name in (try? files.contentsOfDirectory(atPath: metadata.path)) ?? []
        where ["SF", "RSA", "DSA", "EC"].contains((name as NSString).pathExtension) {
            try files.removeItem(at: metadata.appending(path: name))
        }
        let manifest = metadata.appending(path: "MANIFEST.MF")
        let text = (try? String(contentsOf: manifest, encoding: .utf8)) ?? "Manifest-Version: 1.0\n"
        try? files.removeItem(at: manifest)
        let header = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")[0]
        let cleanManifest = workspace.build.appending(path: "MANIFEST.MF")
        try (header.trimmingCharacters(in: .newlines) + "\n").write(to: cleanManifest, atomically: true, encoding: .utf8)

        let jar = workspace.build.appending(path: "minecraft-\(workspace.root.lastPathComponent).jar")
        try? files.removeItem(at: jar)
        let output = LineCollector()
        let status = try await ProcessRunner.run(jdk.jar, [
            "--create", "--file", jar.path, "--manifest", cleanManifest.path, "-C", stage.path, ".",
        ], onLine: output.add)
        guard status == 0 else { throw SourceError("Packaging the jar failed.\n" + output.tail(12)) }
        return jar
    }
}
