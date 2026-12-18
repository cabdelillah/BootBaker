import Foundation

final class HelperService: NSObject, BootBakerHelperProtocol {
    private weak var connection: NSXPCConnection?
    private let writer = RawImageWriter()
    private let queue = DispatchQueue(label: "com.abdelillah.BootBaker.Helper.write")
    private var busy = false

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    func protocolVersion(reply: @escaping (Int) -> Void) {
        reply(HelperConstants.protocolVersion)
    }

    func writeImage(_ sourcePath: String, toDisk bsdName: String, verify: Bool, reply: @escaping (String?) -> Void) {
        guard !busy else { reply("The helper is already writing a disk."); return }
        busy = true
        let client = connection?.remoteObjectProxyWithErrorHandler { _ in } as? BootBakerHelperClientProtocol
        queue.async { [self] in
            defer { busy = false }
            HelperLog.write("write \(sourcePath) -> \(bsdName) verify=\(verify)")
            do {
                try writer.write(source: sourcePath, bsdName: bsdName, verify: verify) { phase, done, total in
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
