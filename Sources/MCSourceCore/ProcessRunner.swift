import Foundation

public enum ProcessRunner {
    /// Runs a tool and passes each output line (stdout and stderr together) to `onLine`.
    /// Cancelling the surrounding task terminates the tool.
    @discardableResult
    static func run(
        _ executable: URL, _ arguments: [String], in directory: URL? = nil,
        onLine: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Int32 {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let box = ProcessBox(process)

        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try box.start() } catch {
                        continuation.resume(throwing: error)
                        return
                    }
                    var pending = Data()
                    while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
                        pending.append(chunk)
                        while let newline = pending.firstIndex(of: 10) {
                            onLine(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                            pending.removeSubrange(pending.startIndex...newline)
                        }
                    }
                    if !pending.isEmpty { onLine(String(decoding: pending, as: UTF8.self)) }
                    continuation.resume(returning: box.wait())
                }
            }
        } onCancel: {
            box.cancel()
        }
        try Task.checkCancellation()
        return status
    }
}

/// Guards against cancelling between "created" and "running".
private final class ProcessBox: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var cancelled = false

    init(_ process: Process) { self.process = process }

    func start() throws {
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
        }
    }

    func wait() -> Int32 {
        process.waitUntilExit()
        return process.terminationStatus
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process.isRunning { process.terminate() }
        }
    }
}
