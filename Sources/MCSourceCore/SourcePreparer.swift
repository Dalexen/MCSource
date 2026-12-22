import Foundation

public enum PrepareStage: Int, CaseIterable, Sendable {
    case metadata, game, libraries, remap, decompile
}

public struct PrepareProgress: Sendable, Equatable {
    public let stage: PrepareStage
    /// 0...1, or nil while the amount of work is unknown.
    public let fraction: Double?

    public init(stage: PrepareStage, fraction: Double?) {
        self.stage = stage
        self.fraction = fraction
    }
}

/// Downloads a version and turns it into editable Java source.
public struct SourcePreparer: Sendable {
    let storage: Storage

    public init(storage: Storage) { self.storage = storage }

    // Same decompiler version as mcsrc. Tiny Remapper is FabricMC's own remapper.
    private static let vineflower = (
        url: URL(string: "https://repo1.maven.org/maven2/org/vineflower/vineflower/1.12.0/vineflower-1.12.0.jar")!,
        sha256: "1dfcfe974395734fa467ce620661c7623d05ba83670de0529b1fbd63ff548b9d")
    private static let remapper = (
        url: URL(string: "https://maven.fabricmc.net/net/fabricmc/tiny-remapper/0.15.0/tiny-remapper-0.15.0-fat.jar")!,
        sha256: "ca93f562ab05daea928c7b89a355188c068d6154c9f7f485e8704dbaf35bfd44")

    public func prepare(
        _ version: GameVersion, side: GameSide,
        progress: @escaping @Sendable (PrepareProgress) -> Void
    ) async throws -> Workspace {
        let workspace = storage.workspace(version.id, side)
        if workspace.isReady { return workspace }
        let files = FileManager.default
        try files.createDirectory(at: workspace.root, withIntermediateDirectories: true)

        progress(.init(stage: .metadata, fraction: nil))
        let detailsFile = workspace.root.appending(path: "version.json")
        // Mirrored experimental versions are listed with the original file's hash, so only official ones are checked.
        let official = version.url.host()?.hasSuffix("mojang.com") == true
        try await Downloader.fetch(version.url, to: detailsFile, checksum: official ? version.sha1.map(Checksum.sha1) : nil)
        let details = try VersionCatalog.decoder().decode(VersionDetails.self, from: Data(contentsOf: detailsFile))
        guard let download = details.downloads[side.rawValue] else {
            throw SourceError("Mojang does not provide a \(side.rawValue) jar for \(version.id).")
        }
        let mappings = version.isUnobfuscated ? nil : details.downloads["\(side.rawValue)_mappings"]
        if mappings == nil, !version.isUnobfuscated {
            throw SourceError("Mojang has not published \(side.rawValue) mappings for \(version.id).")
        }
        let jdk = try JavaToolchain.best(for: details.javaMajor)

        progress(.init(stage: .game, fraction: 0))
        try await Downloader.fetch(download.url, to: workspace.downloadedJar, checksum: download.sha1.map(Checksum.sha1)) {
            progress(.init(stage: .game, fraction: $0))
        }
        let mappingFile = workspace.root.appending(path: "mappings.txt")
        if let mappings {
            try await Downloader.fetch(mappings.url, to: mappingFile, checksum: mappings.sha1.map(Checksum.sha1))
        }

        progress(.init(stage: .libraries, fraction: 0))
        let game: URL
        let classpath: [URL]
        var bundlesLibraries = false
        if side == .server {
            (game, classpath, bundlesLibraries) = try await unpackServer(workspace)
        } else {
            game = workspace.downloadedJar
            classpath = try await fetchLibraries(details.classpathFiles) { progress(.init(stage: .libraries, fraction: $0)) }
        }
        try await Downloader.fetch(Self.vineflower.url, to: vineflowerJar, checksum: .sha256(Self.vineflower.sha256))

        progress(.init(stage: .remap, fraction: nil))
        try? files.removeItem(at: workspace.namedJar)
        if mappings != nil {
            try await remap(game, with: mappingFile, classpath: classpath, jdk: jdk, workspace: workspace)
        } else {
            try files.copyItem(at: game, to: workspace.namedJar)
        }

        progress(.init(stage: .decompile, fraction: 0))
        try await decompile(workspace, classpath: classpath, jdk: jdk, gameOnly: bundlesLibraries) {
            progress(.init(stage: .decompile, fraction: $0))
        }

        // Written last, so an interrupted run is never mistaken for a finished one.
        let info = Workspace.Info(javaMajor: details.javaMajor, classpath: classpath.map(\.path))
        try JSONEncoder().encode(info).write(to: workspace.infoFile, options: .atomic)
        return workspace
    }

    private var vineflowerJar: URL { storage.tools.appending(path: "vineflower-1.12.0.jar") }
    private var remapperJar: URL { storage.tools.appending(path: "tiny-remapper-0.15.0-fat.jar") }

    private func fetchLibraries(_ libraries: [RemoteFile], progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let targets = try libraries.map { file -> (RemoteFile, URL) in
            guard let path = file.path, !path.split(separator: "/").contains("..") else {
                throw SourceError("The version file lists a library with an unsafe path.")
            }
            return (file, storage.libraries.appending(path: path))
        }
        let done = Counter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, (file, target)) in targets.enumerated() {
                if index >= 6 { try await group.next() }
                group.addTask {
                    try await Downloader.fetch(file.url, to: target, checksum: file.sha1.map(Checksum.sha1))
                    progress(Double(done.increment()) / Double(targets.count))
                }
            }
            try await group.waitForAll()
        }
        return targets.map(\.1)
    }

    /// Servers from 1.18 on wrap the real jar and its libraries; older ones have the libraries mixed in.
    private func unpackServer(_ workspace: Workspace) async throws -> (game: URL, classpath: [URL], bundlesLibraries: Bool) {
        let entries = try await Archive.entries(of: workspace.downloadedJar)
        guard entries.contains("META-INF/versions.list") else { return (workspace.downloadedJar, [], true) }
        let folder = workspace.root.appending(path: "bundle")
        try? FileManager.default.removeItem(at: folder)
        try await Archive.extract(
            workspace.downloadedJar, ["META-INF/versions.list", "META-INF/versions/*", "META-INF/libraries/*"], to: folder)
        let gameJars = entries.filter { $0.hasPrefix("META-INF/versions/") && $0.hasSuffix(".jar") }
        guard gameJars.count == 1 else { throw SourceError("Expected one Minecraft jar in the server bundle.") }
        let libraries = entries.filter { $0.hasPrefix("META-INF/libraries/") && $0.hasSuffix(".jar") }
        return (folder.appending(path: gameJars[0]), libraries.map { folder.appending(path: $0) }, false)
    }

    private func remap(_ game: URL, with mappings: URL, classpath: [URL], jdk: JavaToolchain, workspace: Workspace) async throws {
        try await Downloader.fetch(Self.remapper.url, to: remapperJar, checksum: .sha256(Self.remapper.sha256))
        let tiny = workspace.root.appending(path: "mappings.tiny")
        try MappingConverter.tiny(fromProGuard: String(contentsOf: mappings, encoding: .utf8))
            .write(to: tiny, atomically: true, encoding: .utf8)
        let log = LineCollector()
        // Obfuscated jars name their locals "☃" or "$$0"; both are replaced with names based on the type.
        let status = try await ProcessRunner.run(jdk.java, [
            "-Xmx\(Self.heapMegabytes)m", "-jar", remapperJar.path,
            game.path, workspace.namedJar.path, tiny.path, "official", "named",
        ] + classpath.map(\.path) + [
            "--renameInvalidLocals", "--invalidLvNamePattern=\\$\\$\\d+", "--rebuildSourceFilenames", "--ignoreConflicts",
        ], onLine: log.add)
        guard status == 0, FileManager.default.fileExists(atPath: workspace.namedJar.path) else {
            throw SourceError("Applying Mojang's names failed.\n" + log.tail(12))
        }
    }

    private func decompile(
        _ workspace: Workspace, classpath: [URL], jdk: JavaToolchain, gameOnly: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let files = FileManager.default
        let prefixes = ["net/minecraft", "com/mojang/math"]
        let total = try await Archive.entries(of: workspace.namedJar).filter { entry in
            entry.hasSuffix(".class") && !entry.contains("$") && (!gameOnly || prefixes.contains { entry.hasPrefix($0) })
        }.count
        guard total > 0 else { throw SourceError("The game jar contains no classes.") }

        let partial = workspace.root.appending(path: "src.partial")
        try? files.removeItem(at: partial)
        try files.createDirectory(at: partial, withIntermediateDirectories: true)

        let log = LineCollector(), step = Counter()
        let threads = max(1, ProcessInfo.processInfo.activeProcessorCount - 2)
        var arguments = ["-Xmx\(Self.heapMegabytes)m", "-jar", vineflowerJar.path, "--skip-extra-files", "--thread-count=\(threads)"]
        if gameOnly { arguments += prefixes.map { "--only=\($0)" } }
        arguments += classpath.map { "-e=\($0.path)" }
        arguments += ["--folder", workspace.namedJar.path, partial.path]
        let status = try await ProcessRunner.run(jdk.java, arguments) { line in
            // Each class is announced twice: once when it is analysed and once when it is written.
            if line.contains("Preprocessing class ") || line.contains("Decompiling class ") {
                progress(min(1, Double(step.increment()) / Double(total * 2)))
            } else if line.contains("ERROR") || line.contains("Exception") || line.contains("OutOfMemory") {
                log.add(line)
            }
        }
        guard status == 0 else {
            throw SourceError("The decompiler stopped with exit code \(status).\n" + log.tail(12))
        }
        try? files.removeItem(at: workspace.sources)
        try? files.removeItem(at: workspace.pristine)
        try files.moveItem(at: partial, to: workspace.sources)
        guard !workspace.sourcePaths().isEmpty else { throw SourceError("The decompiler produced no source files.\n" + log.tail(12)) }
        // APFS clones the files, so this copy takes almost no space.
        try files.copyItem(at: workspace.sources, to: workspace.pristine)
    }

    /// Enough for the largest versions without pushing an 8 GB Mac into swap.
    static var heapMegabytes: Int {
        min(4096, max(1536, Int(ProcessInfo.processInfo.physicalMemory >> 20) * 3 / 8))
    }
}
