import Foundation
import MCSourceCore

// Runs the app's pipeline from a terminal.
setvbuf(stdout, nil, _IOLBF, 0)  // show progress at once when piped
let usage = """
usage: mcsource-cli list
       mcsource-cli prepare <version> [client|server]
       mcsource-cli build <version> [client|server] [changes|everything]
Set MCSOURCE_HOME to use another data folder.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let storage = ProcessInfo.processInfo.environment["MCSOURCE_HOME"].map { Storage(root: URL(filePath: $0)) } ?? Storage()
let side = arguments.count > 2 ? GameSide(rawValue: arguments[2]) : .client
guard let side else { fail(usage) }

do {
    switch arguments.first {
    case "list":
        for version in try await VersionCatalog.load(cache: storage.manifestCache) { print(version.id, version.type) }
    case "prepare" where arguments.count > 1:
        guard let version = try await VersionCatalog.load(cache: storage.manifestCache).first(where: { $0.id == arguments[1] })
        else { fail("Unknown or unsupported version \(arguments[1])") }
        let started = Date()
        let workspace = try await SourcePreparer(storage: storage).prepare(version, side: side) { progress in
            let percent = Int((progress.fraction ?? 0) * 100)
            if percent % 25 == 0 { print("\(progress.stage) \(percent)%") }
        }
        print("ready: \(workspace.sourcePaths().count) files in \(Int(Date().timeIntervalSince(started)))s")
    case "build" where arguments.count > 1:
        let mode: BuildMode = arguments.last == "everything" ? .everything : .changes
        let report = try await SourceCompiler(workspace: storage.workspace(arguments[1], side)).build(mode) { print($0) }
        for item in report.diagnostics.prefix(40) { print("\(item.path):\(item.line): \(item.message)") }
        print("\(report.jar?.path ?? "FAILED") compiled=\(report.compiledFiles) original=\(report.originalFiles.count) seconds=\(Int(report.duration))")
        if report.jar == nil { exit(1) }
    default:
        fail(usage)
    }
} catch {
    fail(error.localizedDescription)
}
