import Foundation

public enum GameSide: String, Codable, CaseIterable, Sendable, Identifiable {
    case client, server
    public var id: String { rawValue }
}

/// One entry of Mojang's version manifest.
public struct GameVersion: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let type: String
    public let url: URL
    public let releaseTime: Date
    public let sha1: String?

    public init(id: String, type: String, url: URL, releaseTime: Date, sha1: String?) {
        self.id = id
        self.type = type
        self.url = url
        self.releaseTime = releaseTime
        self.sha1 = sha1
    }

    public var isRelease: Bool { type == "release" }
    /// Snapshots, pre-releases, release candidates and experimental builds.
    public var isSnapshot: Bool { !isRelease && !type.hasPrefix("old_") }

    private static let firstUnobfuscated = Date(timeIntervalSince1970: 1_765_843_200)  // 2025-12-16
    private static let firstOfficialMappings = Date(timeIntervalSince1970: 1_567_555_200)  // 2019-09-04

    /// Mojang ships these jars with real names, so no mappings are needed.
    public var isUnobfuscated: Bool {
        type == "unobfuscated" || releaseTime >= Self.firstUnobfuscated
            || id == "c0.0.13a" || id == "c0.0.11a" || id.hasPrefix("rd-")
    }

    /// Same rule as mcsrc: readable source needs either real names or published Mojang mappings.
    public var isSupported: Bool {
        if isUnobfuscated { return true }
        if id == "1.14_combat-3" { return false }  // mappings were never published
        return releaseTime >= Self.firstOfficialMappings || id == "1.14.4"
    }
}

public struct RemoteFile: Codable, Hashable, Sendable {
    public let url: URL
    public let sha1: String?
    public let size: Int64?
    public let path: String?
}

public struct VersionDetails: Decodable, Sendable {
    public struct Library: Decodable, Sendable {
        struct Downloads: Decodable, Sendable { let artifact: RemoteFile? }
        struct Rule: Decodable, Sendable {
            struct OS: Decodable, Sendable { let name: String? }
            let action: String
            let os: OS?
        }
        let name: String
        let downloads: Downloads?
        let rules: [Rule]?

        /// Mojang's rules are applied in order; the last one that matches wins.
        var appliesToMac: Bool {
            guard let rules, !rules.isEmpty else { return true }
            var allowed = false
            for rule in rules where rule.os?.name == nil || rule.os?.name == "osx" {
                allowed = rule.action == "allow"
            }
            return allowed
        }
    }

    public struct JavaVersion: Decodable, Sendable { public let majorVersion: Int }

    public let id: String
    public let downloads: [String: RemoteFile]
    public let libraries: [Library]
    public let javaVersion: JavaVersion?

    /// Jars needed on the compile classpath. Native bundles hold no classes, so they are skipped.
    public var classpathFiles: [RemoteFile] {
        var seen = Set<String>()
        return libraries.compactMap { library in
            guard library.appliesToMac, !library.name.contains("natives"),
                  let file = library.downloads?.artifact, let path = file.path,
                  seen.insert(path).inserted else { return nil }
            return file
        }
    }

    public var javaMajor: Int { max(8, javaVersion?.majorVersion ?? 8) }
}

public struct SourceError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
