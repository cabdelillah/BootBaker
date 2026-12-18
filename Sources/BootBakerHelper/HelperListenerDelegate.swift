import Foundation
import os

enum HelperLog {
    static let logger = Logger(subsystem: HelperConstants.helperIdentifier, category: "helper")
    static func write(_ s: String) { logger.log("\(s, privacy: .public)") }
}

final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private var activeConnections = 0
    private let lock = NSLock()
    private var idleTimer: DispatchSourceTimer?

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(HelperConstants.signingRequirement(identifier: HelperConstants.appIdentifier))
        connection.exportedInterface = NSXPCInterface(with: BootBakerHelperProtocol.self)
        connection.remoteObjectInterface = NSXPCInterface(with: BootBakerHelperClientProtocol.self)
        let service = HelperService(connection: connection)
        connection.exportedObject = service
        connection.invalidationHandler = { [weak self, weak service] in
            service?.cancel()
            self?.connectionEnded()
        }
        lock.lock(); activeConnections += 1; idleTimer?.cancel(); idleTimer = nil; lock.unlock()
        connection.resume()
        return true
    }

    /// Exit when idle so the root process does not linger; launchd restarts it on demand.
    private func connectionEnded() {
        lock.lock(); defer { lock.unlock() }
        activeConnections -= 1
        guard activeConnections <= 0 else { return }
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now() + 30)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock(); let idle = self.activeConnections <= 0; self.lock.unlock()
            if idle { HelperLog.write("idle, exiting"); exit(0) }
        }
        idleTimer = t
        t.resume()
    }
}
