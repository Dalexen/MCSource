import Foundation

public struct JavaToolchain: Sendable, Equatable {
    public let home: URL
    public let major: Int

    var java: URL { home.appending(path: "bin/java") }
    var javac: URL { home.appending(path: "bin/javac") }
    var jar: URL { home.appending(path: "bin/jar") }

    /// Every JDK (not a bare JRE) found in the usual macOS and Homebrew places, newest first.
    public static func installed() -> [JavaToolchain] {
        let files = FileManager.default
        var homes: [URL] = []
        if let home = ProcessInfo.processInfo.environment["JAVA_HOME"] { homes.append(URL(filePath: home)) }
        for root in ["/Library/Java/JavaVirtualMachines", NSHomeDirectory() + "/Library/Java/JavaVirtualMachines"] {
            for name in (try? files.contentsOfDirectory(atPath: root)) ?? [] {
                homes.append(URL(filePath: "\(root)/\(name)/Contents/Home"))
            }
        }
        for root in ["/opt/homebrew/opt", "/usr/local/opt"] {
            for name in (try? files.contentsOfDirectory(atPath: root)) ?? [] where name.hasPrefix("openjdk") {
                homes.append(URL(filePath: "\(root)/\(name)/libexec/openjdk.jdk/Contents/Home"))
            }
        }
        var seen = Set<String>()
        return homes.compactMap { home -> JavaToolchain? in
            let resolved = home.resolvingSymlinksInPath()
            guard seen.insert(resolved.path).inserted,
                  files.isExecutableFile(atPath: resolved.appending(path: "bin/javac").path),
                  let release = try? String(contentsOf: resolved.appending(path: "release"), encoding: .utf8),
                  let major = parseMajor(release) else { return nil }
            return JavaToolchain(home: resolved, major: major)
        }
        .sorted { $0.major > $1.major }
    }

    static func parseMajor(_ release: String) -> Int? {
        for line in release.split(separator: "\n") where line.hasPrefix("JAVA_VERSION=") {
            let parts = line.dropFirst("JAVA_VERSION=".count).trimmingCharacters(in: ["\""])
                .split(whereSeparator: { !$0.isNumber })
            guard let first = parts.first.flatMap({ Int($0) }) else { return nil }
            return first == 1 && parts.count > 1 ? Int(parts[1]) : first
        }
        return nil
    }

    /// Prefers the JDK that matches the game's own Java version, then the closest newer one.
    /// Vineflower and Tiny Remapper need at least Java 17 to run.
    public static func best(for gameMajor: Int, from installed: [JavaToolchain] = installed()) throws -> JavaToolchain {
        let needed = max(17, gameMajor)
        guard let match = installed.filter({ $0.major >= needed }).min(by: { $0.major < $1.major }) else {
            let have = installed.isEmpty ? "none was found" : "found only Java " + installed.map { "\($0.major)" }.joined(separator: ", ")
            throw SourceError("This version needs a Java Development Kit, version \(needed) or newer (\(have)). Install one from adoptium.net, then try again.")
        }
        return match
    }
}
