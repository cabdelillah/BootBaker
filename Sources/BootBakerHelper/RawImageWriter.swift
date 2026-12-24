import Foundation

/// Checks the target disk, then writes an already opened image to its raw device.
final class RawImageWriter {
    private let cancelLock = NSLock()
    private var cancelled = false

    /// Sticky on purpose: a cancel that arrives before the write starts must still stop it.
    func cancel() {
        cancelLock.lock(); cancelled = true; cancelLock.unlock()
    }

    private var isCancelled: Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return cancelled
    }

    func write(source: FileHandle, bsdName: String, registryID: UInt64, verify: Bool,
               progress: (String, Int64, Int64) -> Void) throws {
        let src = source.fileDescriptor
        var st = stat()
        guard fstat(src, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0 else {
            throw RawCopyError("The source is not a regular file.")
        }
        let size = Int64(st.st_size)

        // Re-check everything here: the helper never trusts the app's own checks.
        if let reason = DiskUtil.refusalReason(forErasing: bsdName, expectedID: registryID, sourceDescriptor: src) {
            throw RawCopyError("Refusing to write: \(reason)")
        }
        let info = try DiskUtil.info(bsdName)
        let diskSize = (info["TotalSize"] as? NSNumber)?.int64Value ?? 0
        let blockSize = (info["DeviceBlockSize"] as? NSNumber)?.intValue ?? 512
        guard blockSize > 0, diskSize >= RawCopy.paddedSize(size, blockSize: blockSize) else {
            throw RawCopyError("The image (\(size) bytes) is larger than the drive (\(diskSize) bytes).")
        }
        if isCancelled { throw RawCopyError("Cancelled.") }

        progress("Unmounting", 0, size)
        try unmount(bsdName)

        let devPath = "/dev/r\(bsdName)"
        let dst = open(devPath, O_RDWR)
        guard dst >= 0 else { throw RawCopyError("Cannot open \(devPath): \(String(cString: strerror(errno)))") }
        defer { close(dst) }
        // The descriptor is now tied to one device; make sure it is still the drive that was confirmed.
        guard DiskUtil.registryID(of: bsdName) == registryID else {
            throw RawCopyError("Refusing to write: \(bsdName) is no longer the drive you confirmed.")
        }

        _ = fcntl(src, F_NOCACHE, 1)
        try RawCopy.run(source: src, device: dst, size: size, blockSize: blockSize, verify: verify,
                        isCancelled: { self.isCancelled }, progress: progress)
    }

    private func unmount(_ bsdName: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: DiskUtil.path)
        p.arguments = ["unmountDisk", "force", "/dev/\(bsdName)"]
        p.standardOutput = FileHandle.nullDevice
        let err = Pipe()
        p.standardError = err
        try p.run()
        let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw RawCopyError("Could not unmount \(bsdName): \(msg)") }
    }
}
