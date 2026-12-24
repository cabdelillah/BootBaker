import Foundation
import CryptoKit

struct RawCopyError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Copies an open image file onto an open raw device, optionally reading it back to compare SHA-256.
/// Kept apart from the helper so it can be tested without root.
enum RawCopy {
    static let chunk = 4 * 1024 * 1024
    /// `DKIOCSYNCHRONIZECACHE`, i.e. _IO('d', 22), which Swift cannot import from <sys/disk.h>.
    private static let synchronizeCache: UInt = 0x2000_6416

    /// Raw devices only accept whole blocks, so the image is zero-padded up to the next one.
    static func paddedSize(_ size: Int64, blockSize: Int) -> Int64 {
        let b = Int64(blockSize)
        return (size + b - 1) / b * b
    }

    static func run(source: Int32, device: Int32, size: Int64, blockSize: Int, verify: Bool,
                    isCancelled: () -> Bool, progress: (String, Int64, Int64) -> Void) throws {
        guard size > 0 else { throw RawCopyError("The image is empty.") }
        guard blockSize > 0, chunk % blockSize == 0 else {
            throw RawCopyError("Unsupported drive block size (\(blockSize) bytes).")
        }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16384)
        defer { buffer.deallocate() }

        guard lseek(source, 0, SEEK_SET) == 0, lseek(device, 0, SEEK_SET) == 0 else {
            throw RawCopyError("Seek failed: \(posix(errno))")
        }
        var hasher = SHA256()
        var done: Int64 = 0
        while done < size {
            if isCancelled() { throw RawCopyError("Cancelled.") }
            let want = Int(min(Int64(chunk), size - done))
            // Fill the whole request: a short read mid-file must not be padded with zeros.
            guard try readFully(source, buffer, want, "Read failed") == want else {
                throw RawCopyError("The image ended early; it changed while it was being written.")
            }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: want))
            let padded = Int(paddedSize(Int64(want), blockSize: blockSize))
            if padded > want { memset(buffer + want, 0, padded - want) }
            try writeFully(device, buffer, padded)
            done += Int64(want)
            progress("Writing", done, size)
        }
        try flush(device)
        let expected = hasher.finalize()
        guard verify else { return }

        guard lseek(device, 0, SEEK_SET) == 0 else { throw RawCopyError("Seek failed: \(posix(errno))") }
        var check = SHA256()
        done = 0
        while done < size {
            if isCancelled() { throw RawCopyError("Cancelled.") }
            let useful = Int(min(Int64(chunk), size - done))
            let want = Int(paddedSize(Int64(useful), blockSize: blockSize))
            guard try readFully(device, buffer, want, "Read-back failed") == want else {
                throw RawCopyError("Read-back failed: the drive returned less data than was written.")
            }
            check.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: useful))
            done += Int64(useful)
            progress("Verifying", done, size)
        }
        guard check.finalize() == expected else {
            throw RawCopyError("Verification failed: the data on the drive does not match the image.")
        }
    }

    /// Reads until `count` bytes or end of file; returns how many were read.
    private static func readFully(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ count: Int, _ what: String) throws -> Int {
        var off = 0
        while off < count {
            let n = read(fd, buf + off, count - off)
            if n < 0 {
                if errno == EINTR { continue }
                throw RawCopyError("\(what): \(posix(errno))")
            }
            if n == 0 { break }
            off += n
        }
        return off
    }

    private static func writeFully(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ count: Int) throws {
        var off = 0
        while off < count {
            let n = write(fd, buf + off, count - off)
            if n < 0 {
                if errno == EINTR { continue }
                throw RawCopyError("Write failed: \(posix(errno))")
            }
            guard n > 0 else { throw RawCopyError("Write failed: the drive accepted no data.") }
            off += n
        }
    }

    /// Asks the drive to commit its own cache. Many USB sticks do not implement this, which is fine;
    /// an I/O error or a vanished drive is not.
    private static func flush(_ fd: Int32) throws {
        if ioctl(fd, synchronizeCache) != 0 {
            let code = errno
            if code == EIO || code == ENXIO || code == ENODEV {
                throw RawCopyError("The drive failed to save the data: \(posix(code))")
            }
        }
    }

    private static func posix(_ code: Int32) -> String { String(cString: strerror(code)) }
}
