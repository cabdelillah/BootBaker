import Foundation

/// Mounts an image read-only and works out what it is.
enum ImageInspector {
    static func inspect(_ url: URL, cancel: CancelToken? = nil) async throws -> SourceImage {
        let url = url.resolvingSymlinksInPath()
        let path = url.path
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw BakeError.failed("\(url.lastPathComponent) is not an image file.")
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw BakeError.failed("The file is empty.") }

        let header = readHeader(path)
        let hybrid = header.count >= 512 && header[510] == 0x55 && header[511] == 0xAA

        var image = SourceImage(url: url, fileSize: size, kind: hybrid ? .rawBootable : .unknown)

        // Reuse an existing mount of this image, or mount it read-only. Raw .img files usually don't mount.
        let mount: String
        if let existing = existingMountPoint(for: path) {
            mount = existing
        } else if let attached = try? await attach(path, cancel: cancel) {
            mount = attached
            image.ownsMount = true
        } else {
            return image
        }
        image.mountPoint = mount
        if let details = await windowsDetails(mount: mount, cancel: cancel) { image.kind = .windows(details) }
        return image
    }

    /// What Windows installer the folder `mount` holds, or nil if it is not one.
    static func windowsDetails(mount: String, cancel: CancelToken? = nil) async -> SourceImage.WindowsDetails? {
        let fm = FileManager.default
        let sources = (mount as NSString).appendingPathComponent("sources")
        let candidates = ["install.wim", "install.esd", "install.swm"]
        guard let installName = candidates.first(where: { fm.fileExists(atPath: (sources as NSString).appendingPathComponent($0)) }) else {
            return nil
        }
        let installPath = (sources as NSString).appendingPathComponent(installName)
        let installSize = ((try? fm.attributesOfItem(atPath: installPath)[.size]) as? NSNumber)?.int64Value ?? 0

        var total: Int64 = 0
        var largestOther: Int64 = 0
        if let e = fm.enumerator(at: URL(fileURLWithPath: mount), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let f as URL in e {
                let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard v?.isRegularFile == true else { continue }
                let s = Int64(v?.fileSize ?? 0)
                total += s
                if f.path != installPath { largestOther = max(largestOther, s) }
            }
        }

        var info = Wimlib.ImageInfo()
        if let exe = Wimlib.executable,
           let out = try? await ProcessRunner.run(exe, ["info", installPath], cancel: cancel) {
            info = Wimlib.parseInfo(out.output)
        }

        let efiDir = (mount as NSString).appendingPathComponent("efi/boot")
        let hasUEFI = ((try? fm.contentsOfDirectory(atPath: efiDir)) ?? []).contains { $0.lowercased().hasSuffix(".efi") }

        return .init(
            installRelativePath: "sources/\(installName)",
            installSize: installSize,
            contentSize: total,
            largestOtherFile: largestOther,
            info: info,
            hasUEFIBoot: hasUEFI,
            volumeName: (mount as NSString).lastPathComponent)
    }

    static func readHeader(_ path: String) -> [UInt8] {
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        return [UInt8]((try? h.read(upToCount: 512)) ?? Data())
    }

    /// Where this image file is already mounted, if it is (e.g. opened earlier in Finder).
    static func existingMountPoint(for path: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["info", "-plist"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else { return nil }
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        for img in images {
            guard let ip = img["image-path"] as? String,
                  URL(fileURLWithPath: ip).resolvingSymlinksInPath().path == target,
                  let entities = img["system-entities"] as? [[String: Any]] else { continue }
            if let mp = entities.compactMap({ $0["mount-point"] as? String }).first { return mp }
        }
        return nil
    }

    /// `hdiutil attach -readonly -nobrowse`, returning the mount point.
    static func attach(_ path: String, cancel: CancelToken?) async throws -> String {
        let r = try await ProcessRunner.run("/usr/bin/hdiutil",
            ["attach", "-readonly", "-nobrowse", "-noverify", "-noautofsck", "-plist", path], cancel: cancel)
        guard r.status == 0,
              let start = r.output.range(of: "<?xml"),
              let data = String(r.output[start.lowerBound...]).data(using: .utf8),
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mp = entities.compactMap({ $0["mount-point"] as? String }).first
        else { throw BakeError.failed("Could not mount the image.") }
        return mp
    }

    static func detach(_ mountPoint: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = ["detach", mountPoint, "-force"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
}
