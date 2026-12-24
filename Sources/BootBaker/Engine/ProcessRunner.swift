import Foundation

/// Cooperative cancellation shared by every step of a job.
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [() -> Void] = []

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func cancel() {
        lock.lock()
        guard !cancelled else { lock.unlock(); return }
        cancelled = true
        let hs = handlers
        handlers = []
        lock.unlock()
        hs.forEach { $0() }
    }

    /// Runs `handler` on cancel (immediately if already cancelled).
    func onCancel(_ handler: @escaping () -> Void) {
        lock.lock()
        if cancelled { lock.unlock(); handler(); return }
        handlers.append(handler)
        lock.unlock()
    }

    func check() throws {
        if isCancelled { throw BakeError.cancelled }
    }
}

enum BakeError: LocalizedError {
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "Cancelled."
        case .failed(let m): return m
        }
    }
}

struct ProcessResult {
    let status: Int32
    let output: String
}

enum ProcessRunner {
    /// Runs a tool, streaming each output line (split on \n and \r, so progress bars come through) to `onLine`.
    static func run(_ executable: String, _ arguments: [String],
                    cancel: CancelToken? = nil,
                    onLine: (@Sendable (String) -> Void)? = nil) async throws -> ProcessResult {
        try cancel?.check()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        let collector = LineCollector(onLine: onLine)
        // Finished means both: the tool has exited and its output was read to the end.
        // (Not `waitUntilExit`, which can miss the exit and hang when called from another thread.)
        let finished = DispatchGroup()
        finished.enter()
        process.terminationHandler = { _ in finished.leave() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            finished.leave()
            throw error
        }
        cancel?.onCancel { if process.isRunning { process.terminate() } }
        // One reader until end of file, so no output is lost or reordered when the tool exits.
        DispatchQueue.global(qos: .userInitiated).async(group: finished) {
            let handle = pipe.fileHandleForReading
            while case let data = handle.availableData, !data.isEmpty { collector.feed(data) }
        }
        return try await withCheckedThrowingContinuation { cont in
            finished.notify(queue: .global(qos: .userInitiated)) {
                collector.flush()
                if cancel?.isCancelled == true {
                    cont.resume(throwing: BakeError.cancelled)
                } else {
                    cont.resume(returning: ProcessResult(status: process.terminationStatus, output: collector.text))
                }
            }
        }
    }

    /// Like `run`, but throws when the tool exits non-zero.
    @discardableResult
    static func check(_ executable: String, _ arguments: [String],
                      cancel: CancelToken? = nil,
                      onLine: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let r = try await run(executable, arguments, cancel: cancel, onLine: onLine)
        guard r.status == 0 else {
            let name = (executable as NSString).lastPathComponent
            let tail = r.output.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " ")
            throw BakeError.failed("\(name) \(arguments.first ?? "") failed (exit \(r.status)): \(tail)")
        }
        return r.output
    }
}

private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var all = Data()
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: all, as: UTF8.self) }

    func feed(_ data: Data) {
        lock.lock()
        all.append(data)
        buffer.append(data)
        var lines: [String] = []
        while let idx = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = buffer[buffer.startIndex..<idx]
            buffer.removeSubrange(buffer.startIndex...idx)
            let s = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { lines.append(s) }
        }
        lock.unlock()
        lines.forEach { onLine?($0) }
    }

    func flush() {
        lock.lock()
        let s = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        buffer.removeAll()
        lock.unlock()
        if !s.isEmpty { onLine?(s) }
    }
}
