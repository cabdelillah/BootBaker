import Foundation
import CryptoKit

/// Streams files with a large buffer so progress can be reported by the byte.
enum FileCopier {
    static let bufferSize = 8 * 1024 * 1024

    struct Item {
        let source: URL
        let relativePath: String
        let size: Int64
        let isDirectory: Bool
    }

    /// Lists everything under `root`, skipping `excluding` (relative paths, case-insensitive).
    static func plan(root: URL, excluding: Set<String>) throws -> [Item] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]
        // Without a handler, unreadable folders would be skipped silently and leave an incomplete drive.
        var failure: Error?
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                    errorHandler: { _, error in failure = error; return false }) else {
            throw BakeError.failed("Cannot read the image contents.")
        }
        let rootPath = root.standardizedFileURL.path
        var items: [Item] = []
        for case let url as URL in e {
            let full = url.standardizedFileURL.path
            guard full.hasPrefix(rootPath) else { continue }
            var rel = String(full.dropFirst(rootPath.count))
            if rel.hasPrefix("/") { rel.removeFirst() }
            if excluding.contains(rel.lowercased()) { continue }
            let v = try url.resourceValues(forKeys: Set(keys))
            if v.isSymbolicLink == true { continue }
            items.append(Item(source: url, relativePath: rel, size: Int64(v.fileSize ?? 0), isDirectory: v.isDirectory == true))
        }
        if let failure { throw failure }
        return items
    }

    /// Copies `items` into `destination`. `progress` gets the running byte total.
    static func copy(_ items: [Item], to destination: URL, cancel: CancelToken,
                     progress: (Int64) -> Void) throws {
        let fm = FileManager.default
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 4096)
        defer { buffer.deallocate() }
        var done: Int64 = 0
        for item in items {
            try cancel.check()
            let target = destination.appendingPathComponent(item.relativePath)
            if item.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            if item.size > FAT32.maxFileSize {
                throw BakeError.failed("\(item.relativePath) is larger than FAT32 allows (4 GB).")
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try copyFile(from: item.source.path, to: target.path, buffer: buffer, cancel: cancel) { n in
                done += Int64(n)
                progress(done)
            }
        }
    }

    private static func copyFile(from src: String, to dst: String, buffer: UnsafeMutableRawPointer,
                                 cancel: CancelToken, wrote: (Int) -> Void) throws {
        let input = open(src, O_RDONLY)
        guard input >= 0 else { throw posixError("open \(src)") }
        defer { close(input) }
        let output = open(dst, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard output >= 0 else { throw posixError("create \(dst)") }
        defer { close(output) }
        _ = fcntl(input, F_NOCACHE, 1)
        _ = fcntl(output, F_NOCACHE, 1)
        while true {
            try cancel.check()
            let n = read(input, buffer, bufferSize)
            if n < 0 { if errno == EINTR { continue }; throw posixError("read \(src)") }
            if n == 0 { break }
            var off = 0
            while off < n {
                let w = write(output, buffer + off, n - off)
                if w < 0 { if errno == EINTR { continue }; throw posixError("write \(dst)") }
                off += w
            }
            wrote(n)
        }
    }

    /// SHA-256 of a file read with caching disabled, reporting bytes as they are read.
    static func sha256(_ path: String, cancel: CancelToken, read progress: (Int) -> Void) throws -> SHA256.Digest {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw posixError("open \(path)") }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 4096)
        defer { buffer.deallocate() }
        var h = SHA256()
        while true {
            try cancel.check()
            let n = read(fd, buffer, bufferSize)
            if n < 0 { if errno == EINTR { continue }; throw posixError("read \(path)") }
            if n == 0 { break }
            h.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            progress(n)
        }
        return h.finalize()
    }

    static func posixError(_ what: String) -> BakeError {
        let code = errno
        if code == ENOSPC { return .failed("The drive is full.") }
        return .failed("Could not \(what): \(String(cString: strerror(code)))")
    }
}
