import Foundation

/// What the selected image turned out to be.
struct SourceImage: Equatable {
    enum Kind: Equatable {
        case windows(WindowsDetails)
        /// Bootable when copied byte-for-byte (most Linux ISOs, raw .img files).
        case rawBootable
        /// Unrecognised; can still be written raw, at the user's risk.
        case unknown
    }

    struct WindowsDetails: Equatable {
        var installRelativePath: String   // "sources/install.wim" or ".esd"
        var installSize: Int64
        var contentSize: Int64            // all files on the ISO
        var largestOtherFile: Int64       // largest file besides the install image
        var info: Wimlib.ImageInfo
        var hasUEFIBoot: Bool
        var volumeName: String

        var productName: String {
            info.isWindows11 ? "Windows 11" : ((info.build ?? 0) >= 10240 ? "Windows 10" : "Windows")
        }
        /// A 4 GiB file is already one byte too big for FAT32.
        var needsSplit: Bool { installSize > FAT32.maxFileSize }
        /// Solid-compressed ESD files cannot be split, so they become a regular WIM first.
        var needsConversion: Bool { needsSplit && installRelativePath.lowercased().hasSuffix(".esd") }
        /// Everything on the ISO plus file system overhead, with the install image at its final size.
        var requiredDriveSize: Int64 {
            let growth = needsConversion ? WindowsBaker.convertedSize(ofESD: installSize) - installSize : 0
            return contentSize + growth + 64 * 1024 * 1024
        }
        var archLabel: String {
            switch info.architecture?.lowercased() {
            case "x86_64", "amd64", "x64": return "x64"
            case "arm64", "aarch64": return "ARM64"
            case "x86", "i386": return "x86"
            case let a?: return a
            default: return "unknown arch"
            }
        }
    }

    let url: URL
    let fileSize: Int64
    var kind: Kind
    var mountPoint: String?
    /// True when BootBaker mounted the image itself and should unmount it later.
    var ownsMount = false

    var name: String { url.lastPathComponent }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .decimal) }

    var windows: WindowsDetails? {
        if case .windows(let w) = kind { return w }
        return nil
    }

    var summary: String {
        switch kind {
        case .windows(let w):
            var parts = [w.productName]
            if let b = w.info.build { parts.append("build \(b)") }
            parts.append(w.archLabel)
            if !w.info.editions.isEmpty { parts.append("\(w.info.editions.count) edition\(w.info.editions.count == 1 ? "" : "s")") }
            return parts.joined(separator: " · ")
        case .rawBootable: return "Hybrid bootable image (written byte-for-byte)"
        case .unknown: return "Not a recognised bootable image"
        }
    }
}

enum FAT32 {
    /// FAT32 cannot hold a file of 4 GiB or more.
    static let maxFileSize: Int64 = 4 * 1024 * 1024 * 1024 - 1

    /// FAT volume labels: up to 11 characters, uppercase, no punctuation that FAT forbids.
    static func sanitizeLabel(_ s: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let up = s.uppercased().filter { allowed.contains($0) }
        return String(up.prefix(11))
    }
}
