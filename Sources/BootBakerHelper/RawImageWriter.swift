import Foundation
import CryptoKit

struct HelperError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Writes an image byte-for-byte to a raw disk device, then optionally reads it back and compares SHA-256.
final class RawImageWriter {
    private let cancelLock = NSLock()
    private var cancelled = false
    private static let chunk = 4 * 1024 * 1024

    func cancel() {
        cancelLock.lock(); cancelled = true; cancelLock.unlock()
    }

    private var isCancelled: Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return cancelled
    }

    func write(source: String, bsdName: String, verify: Bool,
               progress: (String, Int64, Int64) -> Void) throws {
        cancelLock.lock(); cancelled = false; cancelLock.unlock()

        // Re-check everything here: the helper never trusts the app's own checks.
        if let reason = DiskUtil.refusalReason(forErasing: bsdName, sourcePaths: [source]) {
            throw HelperError("Refusing to write: \(reason)")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: source)
        guard (attrs[.type] as? FileAttributeType) == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0 else {
            throw HelperError("The source is not a regular file.")
        }
        let info = try DiskUtil.info(bsdName)
        let diskSize = (info["TotalSize"] as? NSNumber)?.int64Value ?? 0
        guard diskSize >= size else {
            throw HelperError("The image (\(size) bytes) is larger than the drive (\(diskSize) bytes).")
        }

        progress("Unmounting", 0, size)
        try runDiskutil(["unmountDisk", "force", "/dev/\(bsdName)"])

        let src = open(source, O_RDONLY)
        guard src >= 0 else { throw HelperError("Cannot open source: \(String(cString: strerror(errno)))") }
        defer { close(src) }
        _ = fcntl(src, F_NOCACHE, 1)

        let devPath = "/dev/r\(bsdName)"
        let dst = open(devPath, O_RDWR)
        guard dst >= 0 else { throw HelperError("Cannot open \(devPath): \(String(cString: strerror(errno)))") }
        defer { close(dst) }

        guard let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.chunk, alignment: 4096) as UnsafeMutableRawPointer? else {
            throw HelperError("Out of memory")
        }
        defer { buffer.deallocate() }

        var hasher = SHA256()
        var written: Int64 = 0
        while written < size {
            if isCancelled { throw HelperError("Cancelled.") }
            let n = read(src, buffer, Self.chunk)
            if n < 0 { throw HelperError("Read failed: \(String(cString: strerror(errno)))") }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            // Raw devices need whole sectors: pad the final chunk with zeros.
            var toWrite = n
            if n % 512 != 0 {
                let padded = (n + 511) / 512 * 512
                memset(buffer + n, 0, padded - n)
                toWrite = padded
            }
            try writeAll(dst, buffer, toWrite)
            written += Int64(n)
            progress("Writing", written, size)
        }
        _ = fcntl(dst, F_FULLFSYNC)
        guard written == size else { throw HelperError("Short read from the source image.") }
        let expected = hasher.finalize()

        if verify {
            guard lseek(dst, 0, SEEK_SET) == 0 else { throw HelperError("Seek failed on \(devPath).") }
            var check = SHA256()
            var verified: Int64 = 0
            while verified < size {
                if isCancelled { throw HelperError("Cancelled.") }
                let remaining = size - verified
                let want = Int(min(Int64(Self.chunk), (remaining + 511) / 512 * 512))
                let n = read(dst, buffer, want)
                if n <= 0 { throw HelperError("Read-back failed: \(String(cString: strerror(errno)))") }
                let useful = Int(min(Int64(n), remaining))
                check.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: useful))
                verified += Int64(useful)
                progress("Verifying", verified, size)
            }
            guard check.finalize() == expected else {
                throw HelperError("Verification failed: the data on the drive does not match the image.")
            }
        }
    }

    private func writeAll(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ count: Int) throws {
        var off = 0
        while off < count {
            let w = Darwin.write(fd, buf + off, count - off)
            if w < 0 {
                if errno == EINTR { continue }
                throw HelperError("Write failed: \(String(cString: strerror(errno)))")
            }
            off += w
        }
    }

    private func runDiskutil(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: DiskUtil.path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw HelperError("diskutil \(args.joined(separator: " ")) failed: \(msg)")
        }
    }
}
