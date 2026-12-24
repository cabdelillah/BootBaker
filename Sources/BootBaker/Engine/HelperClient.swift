import Foundation
import ServiceManagement
import Observation

/// Registers the root helper with SMAppService and talks to it over XPC.
@MainActor
@Observable
final class HelperClient {
    enum Status: Equatable {
        case notInstalled, needsApproval, enabled, unavailable(String)

        var label: String {
            switch self {
            case .notInstalled: return "Not installed"
            case .needsApproval: return "Waiting for approval in System Settings"
            case .enabled: return "Installed"
            case .unavailable(let why): return why
            }
        }
    }

    private(set) var status: Status = .notInstalled
    @ObservationIgnored private let service = SMAppService.daemon(plistName: HelperConstants.plistName)

    init() { refreshStatus() }

    func refreshStatus() {
        switch service.status {
        case .notRegistered: status = .notInstalled
        case .enabled: status = .enabled
        case .requiresApproval: status = .needsApproval
        case .notFound: status = .unavailable("Helper missing from the app bundle")
        @unknown default: status = .unavailable("Unknown helper state")
        }
    }

    func install() {
        do {
            try service.register()
        } catch {
            refreshStatus()
            if status != .needsApproval {
                status = .unavailable("Could not install the helper: \(error.localizedDescription)")
                return
            }
        }
        refreshStatus()
        if status == .needsApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func uninstall() async {
        try? await service.unregister()
        refreshStatus()
    }

    func openApprovalSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Writes an image raw to a disk through the helper. Re-registers the helper if it is out of date.
    nonisolated func writeImage(_ url: URL, toDisk bsd: String, registryID: UInt64, verify: Bool, cancel: CancelToken,
                                progress: @escaping @Sendable (String, Int64, Int64) -> Void) async throws {
        var version = try await connectAndGetVersion()
        if version != HelperConstants.protocolVersion {
            await MainActor.run {
                try? service.unregister()
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try await MainActor.run { try service.register() }
            version = try await connectAndGetVersion()
            guard version == HelperConstants.protocolVersion else {
                throw BakeError.failed("The privileged helper is out of date. Reinstall it in Settings.")
            }
        }

        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        let connection = makeConnection(progress: progress)
        defer { connection.invalidate() }
        cancel.onCancel {
            (connection.remoteObjectProxy as? BootBakerHelperProtocol)?.cancel()
        }
        let message: String? = try await withCheckedThrowingContinuation { cont in
            let once = OnceContinuation(cont)
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                once.resume(.failure(BakeError.failed("Lost contact with the helper: \(error.localizedDescription)")))
            } as! BootBakerHelperProtocol
            proxy.writeImage(source, toDisk: bsd, registryID: registryID, verify: verify) { msg in
                once.resume(.success(msg))
            }
        }
        if let message {
            throw cancel.isCancelled ? BakeError.cancelled : BakeError.failed(message)
        }
    }

    nonisolated private func connectAndGetVersion() async throws -> Int {
        let connection = makeConnection(progress: nil)
        defer { connection.invalidate() }
        return try await withCheckedThrowingContinuation { cont in
            let once = OnceContinuation(cont)
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                once.resume(.failure(BakeError.failed("Cannot reach the privileged helper (\(error.localizedDescription)). Install or approve it in Settings.")))
            } as! BootBakerHelperProtocol
            proxy.protocolVersion { once.resume(.success($0)) }
        }
    }

    nonisolated private func makeConnection(progress: (@Sendable (String, Int64, Int64) -> Void)?) -> NSXPCConnection {
        let c = NSXPCConnection(machServiceName: HelperConstants.machServiceName, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: BootBakerHelperProtocol.self)
        c.exportedInterface = NSXPCInterface(with: BootBakerHelperClientProtocol.self)
        c.exportedObject = ProgressSink(progress ?? { _, _, _ in })
        // Only talk to our own helper, signed by the same team.
        c.setCodeSigningRequirement(HelperConstants.signingRequirement(identifier: HelperConstants.helperIdentifier))
        c.resume()
        return c
    }
}

private final class ProgressSink: NSObject, BootBakerHelperClientProtocol {
    let handler: @Sendable (String, Int64, Int64) -> Void
    init(_ h: @escaping @Sendable (String, Int64, Int64) -> Void) { handler = h }
    func progress(phase: String, done: Int64, total: Int64) { handler(phase, done, total) }
}

/// XPC can call both the reply and the error handler; resume the continuation only once.
private final class OnceContinuation<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Error>?
    init(_ c: CheckedContinuation<T, Error>) { cont = c }
    func resume(_ r: Result<T, Error>) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(with: r)
    }
}
