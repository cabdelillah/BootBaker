import Foundation

final class HelperService: NSObject, BootBakerHelperProtocol {
    private weak var connection: NSXPCConnection?
    private let writer = RawImageWriter()
    private let queue = DispatchQueue(label: "com.abdelillah.BootBaker.Helper.write")
    /// Shared by all connections: only one disk is written at a time.
    private static let writeLock = NSLock()

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    func protocolVersion(reply: @escaping (Int) -> Void) {
        reply(HelperConstants.protocolVersion)
    }

    func writeImage(_ source: FileHandle, toDisk bsdName: String, registryID: UInt64, verify: Bool,
                    reply: @escaping (String?) -> Void) {
        let client = connection?.remoteObjectProxyWithErrorHandler { _ in } as? BootBakerHelperClientProtocol
        queue.async { [self] in
            guard Self.writeLock.try() else { reply("The helper is already writing a disk."); return }
            defer { Self.writeLock.unlock() }
            HelperLog.write("write -> \(bsdName) verify=\(verify)")
            do {
                try writer.write(source: source, bsdName: bsdName, registryID: registryID, verify: verify) { phase, done, total in
                    client?.progress(phase: phase, done: done, total: total)
                }
                HelperLog.write("write finished")
                reply(nil)
            } catch {
                HelperLog.write("write failed: \(error.localizedDescription)")
                reply(error.localizedDescription)
            }
        }
    }

    func cancel() {
        writer.cancel()
    }
}
