import Foundation

/// Writes an image byte-for-byte through the privileged helper (Linux ISOs and other hybrid images).
struct RawBaker {
    static let steps: [(String, String)] = [
        ("check", "Safety checks"),
        ("write", "Write image"),
        ("verify", "Verify"),
        ("eject", "Eject"),
    ]

    let image: SourceImage
    let drive: Drive
    let verify: Bool
    let helper: HelperClient
    let r: JobReporter

    func run() async throws {
        let bsd = drive.bsdName
        await r.start("check")
        if let reason = DiskUtil.refusalReason(forErasing: bsd, sourcePaths: [image.url.path]) {
            throw BakeError.failed("Refusing to write \(bsd): \(reason)")
        }
        guard drive.size >= image.fileSize else {
            throw BakeError.failed("The drive is smaller than the image.")
        }
        // An image mounted for inspection would keep the file busy; release it.
        if let mp = image.mountPoint { ImageInspector.detach(mp) }

        await r.start("write")
        if !verify { await r.skip("verify", note: "Turned off") }
        let phase = PhaseTracker()
        try await helper.writeImage(image.url.path, toDisk: bsd, verify: verify, cancel: r.cancel) { [r] name, done, total in
            if phase.changed(to: name), name == "Verifying" {
                Task { await r.start("verify") }
            }
            r.progress(done: done, total: total)
        }
        await r.start("eject")
        try await WindowsBaker.eject(bsd: bsd, mountPoint: nil, reporter: r)
    }
}

private final class PhaseTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var current = ""
    func changed(to name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if name == current { return false }
        current = name
        return true
    }
}
