import CryptoKit
import Foundation

public enum Checksum: Sendable {
    case sha1(String), sha256(String)

    func matches(_ file: URL) throws -> Bool {
        switch self {
        case .sha1(let expected): return try Self.hash(file, Insecure.SHA1()) == expected.lowercased()
        case .sha256(let expected): return try Self.hash(file, SHA256()) == expected.lowercased()
        }
    }

    private static func hash<H: HashFunction>(_ file: URL, _ initial: H) throws -> String {
        var hasher = initial
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public enum Downloader {
    static func data(from url: URL) async throws -> Data {
        try await retrying(url) {
            let (data, response) = try await URLSession.shared.data(from: url)
            try check(response, url)
            return data
        }
    }

    /// Downloads to `destination` unless a file with the right checksum is already there.
    static func fetch(
        _ url: URL, to destination: URL, checksum: Checksum?,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path), try checksum?.matches(destination) ?? true { return }
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        try await retrying(url) {
            let observer = progress.map(ProgressObserver.init)
            let (temporary, response) = try await URLSession.shared.download(from: url, delegate: observer)
            defer { try? files.removeItem(at: temporary) }
            try check(response, url)
            if let checksum, try !checksum.matches(temporary) {
                throw SourceError("\(url.lastPathComponent) did not match its published checksum.")
            }
            try? files.removeItem(at: destination)
            try files.moveItem(at: temporary, to: destination)
        }
    }

    private static func check(_ response: URLResponse, _ url: URL) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SourceError("The server answered \(http.statusCode) for \(url.absoluteString).")
        }
    }

    private static func retrying<T>(_ url: URL, _ work: () async throws -> T) async throws -> T {
        var attempt = 1
        while true {
            do {
                return try await work()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if attempt == 4 { throw error }
                try await Task.sleep(for: .milliseconds(400 * attempt * attempt))
                attempt += 1
            }
        }
    }
}

private final class ProgressObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in report(progress.fractionCompleted) }
    }
}
