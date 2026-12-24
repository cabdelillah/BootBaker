import Foundation
import CryptoKit

/// SHA-256, SHA-1 and MD5 of a file in one pass, for checking a download against its published hash.
enum Checksum {
    struct Result: Equatable {
        var sha256 = "", sha1 = "", md5 = ""
        func matches(_ expected: String) -> String? {
            let text = expected.lowercased()
            // Accept whole lines such as "<hash>  file.iso" or "SHA256 (file.iso) = <hash>", and hashes in groups.
            let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            let candidates = Set(words + [words.joined()])
            for (hash, name) in [(sha256, "SHA-256"), (sha1, "SHA-1"), (md5, "MD5")]
            where !hash.isEmpty && candidates.contains(hash) { return name }
            return nil
        }
    }

    static func compute(_ path: String, cancel: CancelToken, progress: @escaping (Double) -> Void) throws -> Result {
        let size = ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.int64Value ?? 0
        var s256 = SHA256(), s1 = Insecure.SHA1(), m5 = Insecure.MD5()
        var done: Int64 = 0
        var last = Date.distantPast
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw FileCopier.posixError("open \(path)") }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        let bufSize = 8 * 1024 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 4096)
        defer { buf.deallocate() }
        while true {
            try cancel.check()
            let n = read(fd, buf, bufSize)
            if n < 0 { if errno == EINTR { continue }; throw FileCopier.posixError("read \(path)") }
            if n == 0 { break }
            let bp = UnsafeRawBufferPointer(start: buf, count: n)
            s256.update(bufferPointer: bp); s1.update(bufferPointer: bp); m5.update(bufferPointer: bp)
            done += Int64(n)
            if Date().timeIntervalSince(last) > 0.1, size > 0 {
                last = Date()
                progress(Double(done) / Double(size))
            }
        }
        progress(1)
        func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
        return Result(sha256: hex(s256.finalize()), sha1: hex(s1.finalize()), md5: hex(m5.finalize()))
    }
}
