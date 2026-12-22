import Foundation

/// Where everything lives on disk. Libraries and tools are shared between versions.
public struct Storage: Sendable {
    public let root: URL

    public init(root: URL = .applicationSupportDirectory.appending(path: "MCSource")) { self.root = root }

    public var manifestCache: URL { root.appending(path: "versions.json") }
    var tools: URL { root.appending(path: "tools") }
    var libraries: URL { root.appending(path: "libraries") }

    public func workspace(_ versionID: String, _ side: GameSide) -> Workspace {
        let folder = versionID.replacingOccurrences(of: "/", with: "_") + "-" + side.rawValue
        return Workspace(root: root.appending(path: "versions/\(folder)"))
    }

    public func readyVersions(_ side: GameSide) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "versions").path)) ?? []
        return Set(names.compactMap { name in
            let suffix = "-" + side.rawValue
            guard name.hasSuffix(suffix) else { return nil }
            let id = String(name.dropLast(suffix.count))
            return workspace(id, side).isReady ? id : nil
        })
    }
}

/// The files for one version and side.
public struct Workspace: Sendable, Equatable {
    public let root: URL

    struct Info: Codable {
        let javaMajor: Int
        let classpath: [String]
    }

    /// Sources the user can edit.
    public var sources: URL { root.appending(path: "src") }
    /// Untouched decompiler output, used to find and revert edits.
    public var pristine: URL { root.appending(path: "pristine") }
    public var build: URL { root.appending(path: "build") }
    var downloadedJar: URL { root.appending(path: "original.jar") }
    /// The game jar with readable names; also the compile classpath.
    var namedJar: URL { root.appending(path: "named.jar") }
    var infoFile: URL { root.appending(path: "ready.json") }

    public var isReady: Bool { FileManager.default.fileExists(atPath: infoFile.path) }

    func info() throws -> Info { try JSONDecoder().decode(Info.self, from: Data(contentsOf: infoFile)) }

    public func sourcePaths() -> [String] { Self.javaFiles(in: sources).keys.sorted() }

    /// Relative path to modification date.
    private static func javaFiles(in folder: URL) -> [String: Date] {
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
            options: .producesRelativePathURLs) else { return [:] }
        var result: [String: Date] = [:]
        for case let file as URL in walker where file.pathExtension == "java" {
            let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            result[file.relativePath] = date ?? .distantFuture
        }
        return result
    }

    public struct Changes: Sendable, Equatable {
        /// Edited or added files.
        public var modified: Set<String> = []
        public var deleted: Set<String> = []
        public init() {}
        public var isEmpty: Bool { modified.isEmpty && deleted.isEmpty }
    }

    public func changes() -> Changes {
        let current = Self.javaFiles(in: sources), original = Self.javaFiles(in: pristine)
        var changes = Changes()
        for (path, date) in current where original[path] != date {
            // The copy keeps modification dates, so contents are only read when the dates differ.
            let same = original[path] != nil && FileManager.default.contentsEqual(
                atPath: sources.appending(path: path).path, andPath: pristine.appending(path: path).path)
            if !same { changes.modified.insert(path) }
        }
        changes.deleted = Set(original.keys).subtracting(current.keys)
        return changes
    }

    public func revert(_ path: String) throws {
        let target = sources.appending(path: path), original = pristine.appending(path: path)
        let files = FileManager.default
        guard files.fileExists(atPath: original.path) else { throw SourceError("This file was not part of the original source.") }
        if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
        try files.copyItem(at: original, to: target)
    }

    /// Copies the current source, edits included, into a new folder inside `parent` and returns that folder.
    /// Nothing that already exists there is replaced.
    public func export(to parent: URL, name: String) throws -> URL {
        let files = FileManager.default
        var target = parent.appending(path: name), number = 2
        while files.fileExists(atPath: target.path) {
            target = parent.appending(path: "\(name) \(number)")
            number += 1
        }
        try files.copyItem(at: sources, to: target)
        return target
    }

    public func remove() throws { try FileManager.default.removeItem(at: root) }
}
