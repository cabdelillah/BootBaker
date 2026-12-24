import Foundation

enum PartitionScheme: String, CaseIterable, Identifiable, Codable {
    case mbr, gpt
    var id: String { rawValue }
    var diskutilName: String { self == .mbr ? "MBR" : "GPT" }
    var title: String { self == .mbr ? "MBR" : "GPT" }
    var subtitle: String { self == .mbr ? "Works with most PCs" : "For PCs that only accept GPT drives" }
}

enum VerifyLevel: String, CaseIterable, Identifiable, Codable {
    case quick, thorough
    var id: String { rawValue }
    var title: String { self == .quick ? "Quick" : "Thorough" }
    var help: String {
        self == .quick ? "Checks every file's size and the install image headers."
                       : "Reads everything back from the drive and compares checksums. Adds several minutes."
    }
}

struct WindowsOptions: Equatable {
    var scheme: PartitionScheme = .mbr
    var label = "WINUSB"
    var tweaks = SetupTweaks()
    var verify: VerifyLevel = .quick
}

/// Writes a Windows installer: FAT32 + copied files + split install.wim. Runs as the user; no root needed.
struct WindowsBaker {
    static let steps: [(String, String)] = [
        ("check", "Safety checks"),
        ("erase", "Erase and format"),
        ("copy", "Copy Windows files"),
        ("split", "Split the install image"),
        ("tweaks", "Write setup tweaks"),
        ("verify", "Verify"),
        ("eject", "Eject"),
    ]

    /// Parts are kept well under FAT32's 4 GiB limit.
    static let splitSizeMiB = 3800

    let image: SourceImage
    let drive: Drive
    let options: WindowsOptions
    let r: JobReporter

    func run() async throws {
        guard let win = image.windows, let isoMount = image.mountPoint else {
            throw BakeError.failed("This image is not a mounted Windows installer.")
        }
        let cancel = r.cancel
        let bsd = drive.bsdName
        let label = FAT32.sanitizeLabel(options.label).isEmpty ? "WINUSB" : FAT32.sanitizeLabel(options.label)

        // 1. Safety checks, repeated right before erasing.
        await r.start("check")
        // Everything that can fail without touching the drive is tried before the erase.
        let wimlib = try Wimlib.require()
        try await ProcessRunner.check(wimlib, ["--version"], cancel: cancel)
        var excluded: Set<String> = win.needsSplit ? [win.installRelativePath.lowercased()] : []
        if writesTweaks { excluded.insert("autounattend.xml") }
        let isoFiles: [FileCopier.Item]
        do {
            isoFiles = try FileCopier.plan(root: URL(fileURLWithPath: isoMount), excluding: [])
        } catch {
            throw BakeError.failed("Could not read the image. If you ejected it in Finder, choose it again. (\(error.localizedDescription))")
        }
        guard isoFiles.contains(where: { $0.relativePath.lowercased() == win.installRelativePath.lowercased() }) else {
            throw BakeError.failed("The image is no longer mounted. Choose it again.")
        }
        let items = isoFiles.filter { !excluded.contains($0.relativePath.lowercased()) }
        if win.needsConversion { try Self.checkTemporarySpace(forConverting: win.installSize) }
        let needed = win.requiredDriveSize
        guard drive.size >= needed else {
            throw BakeError.failed("The drive is too small: it needs about \(BakeJob.bytes(needed)).")
        }
        if win.largestOtherFile > FAT32.maxFileSize {
            throw BakeError.failed("This image has a file other than the install image over 4 GB, which FAT32 cannot hold.")
        }
        // Last check before the erase, so as little as possible can change in between.
        if let reason = DiskUtil.refusalReason(forErasing: bsd, expectedID: drive.registryID ?? 0,
                                               sourcePaths: [image.url.path]) {
            throw BakeError.failed("Refusing to erase \(bsd): \(reason)")
        }
        r.log("Target /dev/\(bsd) (\(drive.displayName), \(drive.sizeText)); scheme \(options.scheme.diskutilName); label \(label)")

        // 2. Erase.
        try cancel.check()
        await r.start("erase", detail: "Formatting /dev/\(bsd) as FAT32 (\(options.scheme.title))")
        do {
            try await ProcessRunner.check(DiskUtil.path,
                ["eraseDisk", "FAT32", label, options.scheme.diskutilName, "/dev/\(bsd)"],
                cancel: cancel, onLine: { r.log($0) })
        } catch BakeError.failed(let message) {
            throw Self.explainDriveFailure(bsd: bsd, message: message)
        }
        let volume = try await Self.mountedDataVolume(bsd: bsd, cancel: cancel)
        r.log("Mounted at \(volume.mountPoint)")
        Self.disableIndexing(volume.mountPoint)
        _ = try? await ProcessRunner.run("/usr/bin/mdutil", ["-i", "off", volume.mountPoint])

        let dest = URL(fileURLWithPath: volume.mountPoint)

        // 3. Copy.
        try cancel.check()
        await r.start("copy")
        let total = items.reduce(Int64(0)) { $0 + ($1.isDirectory ? 0 : $1.size) }
        r.log("Copying \(items.filter { !$0.isDirectory }.count) files, \(BakeJob.bytes(total))")
        try await Task.detached(priority: .userInitiated) { [r] in
            try FileCopier.copy(items, to: dest, cancel: cancel) { done in
                r.progress(done: done, total: total)
            }
        }.value
        r.progress(done: total, total: total, force: true)

        // 4. Split.
        try cancel.check()
        if win.needsSplit {
            await r.start("split", detail: "Splitting into \(Self.splitSizeMiB) MiB parts")
            try await split(win: win, isoMount: isoMount, dest: dest)
        } else {
            await r.skip("split", note: "Not needed: the install image fits FAT32")
        }

        // 5. Setup tweaks.
        try cancel.check()
        if !writesTweaks {
            await r.skip("tweaks", note: "None selected")
        } else {
            await r.start("tweaks")
            let xml = UnattendBuilder.xml(options.tweaks)
            try xml.write(to: dest.appendingPathComponent("autounattend.xml"), atomically: false, encoding: .utf8)
            r.log("Wrote autounattend.xml")
        }

        // 6. Verify.
        try cancel.check()
        await r.start("verify", detail: options.verify.title)
        try await verify(items: items, win: win, dest: dest, volume: volume)

        // 7. Eject.
        try cancel.check()
        await r.start("eject")
        try await Self.eject(bsd: bsd, mountPoint: dest.path, reporter: r)
    }

    private var writesTweaks: Bool { UnattendBuilder.hasSettings(options.tweaks) }

    /// Rough size of an install.esd once converted to a regular WIM: solid LZMS packs about a third tighter.
    static func convertedSize(ofESD size: Int64) -> Int64 { size + size * 6 / 10 }

    private static func checkTemporarySpace(forConverting esdSize: Int64) throws {
        let needed = convertedSize(ofESD: esdSize)
        let values = try FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values.volumeAvailableCapacityForImportantUsage, free < needed {
            throw BakeError.failed("Converting this image needs about \(BakeJob.bytes(needed)) of free space on your Mac; \(BakeJob.bytes(free)) is available.")
        }
    }

    func split(win: SourceImage.WindowsDetails, isoMount: String, dest: URL) async throws {
        let wim = try Wimlib.require()
        let cancel = r.cancel
        var source = (isoMount as NSString).appendingPathComponent(win.installRelativePath)
        var tempDir: URL?
        defer { if let tempDir { try? FileManager.default.removeItem(at: tempDir) } }

        // Solid-compressed ESD files cannot be split usefully; convert to a regular WIM first.
        if win.needsConversion {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BootBaker-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            tempDir = dir
            let tmp = dir.appendingPathComponent("install.wim").path
            r.detail("Converting install.esd to install.wim (this uses temporary space on your Mac)")
            try await ProcessRunner.check(wim, ["export", source, "all", tmp, "--compress=LZX"], cancel: cancel) { [r] line in
                if let f = Wimlib.parseProgress(line) { r.progress(fraction: f) } else { r.log(line) }
            }
            source = tmp
        }
        let sourcesDir = dest.appendingPathComponent("sources")
        let target = sourcesDir.appendingPathComponent("install.swm").path
        let sourceSize = ((try? FileManager.default.attributesOfItem(atPath: source)[.size]) as? NSNumber)?.int64Value
            ?? win.installSize
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: dest.path)[.systemFreeSize] as? NSNumber)?.int64Value
        if let free, free < sourceSize {
            throw BakeError.failed("The drive is too small: the install image needs \(BakeJob.bytes(sourceSize)) and \(BakeJob.bytes(free)) is left.")
        }

        // wimlib buffers its progress output when writing to a pipe, so it arrives late and in bursts.
        // Measure the .swm parts on the drive instead: live bytes, speed and time left.
        let poller = Task.detached(priority: .utility) { [r] in
            while !Task.isCancelled {
                let written = Self.swmBytes(in: sourcesDir)
                r.progress(done: min(written, sourceSize), total: sourceSize)
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        defer { poller.cancel() }
        try await ProcessRunner.check(wim, ["split", source, target, String(Self.splitSizeMiB)], cancel: cancel) { [r] line in
            if Wimlib.parseProgress(line) == nil { r.log(line) }
        }
        poller.cancel()
        r.progress(done: sourceSize, total: sourceSize, force: true)
        let parts = ((try? FileManager.default.contentsOfDirectory(atPath: dest.appendingPathComponent("sources").path)) ?? [])
            .filter { $0.lowercased().hasPrefix("install") && $0.lowercased().hasSuffix(".swm") }.sorted()
        r.log("Wrote \(parts.joined(separator: ", "))")
        r.note("split", "\(parts.count) parts")
    }

    func verify(items: [FileCopier.Item], win: SourceImage.WindowsDetails, dest: URL,
                        volume: MountedVolume) async throws {
        let cancel = r.cancel
        let fm = FileManager.default
        let files = items.filter { !$0.isDirectory }

        // Sizes first: cheap and catches truncated copies.
        for item in files {
            let path = dest.appendingPathComponent(item.relativePath).path
            let size = ((try? fm.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.int64Value
            guard size == item.size else {
                throw BakeError.failed("Verification failed: \(item.relativePath) is \(size.map(String.init) ?? "missing") bytes, expected \(item.size).")
            }
        }
        r.log("All \(files.count) file sizes match")

        let swm = dest.appendingPathComponent("sources/install.swm").path
        let wim = try Wimlib.require()

        if options.verify == .quick {
            if win.needsSplit {
                // `info` reads only the first part's header; check every part it announces is present.
                let out = try await ProcessRunner.check(wim, ["info", swm, "--header"], cancel: cancel)
                var total = Self.splitPartCount(fromInfo: out)
                if total == nil, let plain = try? await ProcessRunner.check(wim, ["info", swm], cancel: cancel) {
                    total = Self.splitPartCount(fromInfo: plain)
                }
                guard let total, total >= 1 else {
                    throw BakeError.failed("Verification failed: could not read the split install image header.")
                }
                let sources = dest.appendingPathComponent("sources")
                for n in 2...max(2, total) where n <= total {
                    let part = sources.appendingPathComponent("install\(n).swm").path
                    guard fm.fileExists(atPath: part) else {
                        throw BakeError.failed("Verification failed: install\(n).swm is missing.")
                    }
                    try await ProcessRunner.check(wim, ["info", part, "--header"], cancel: cancel)
                }
                r.log("Split install image headers are valid (\(total) parts)")
            }
            return
        }

        // Thorough: remount so reads come from the drive, not the page cache.
        r.detail("Remounting the drive to bypass the cache")
        do {
            let polite = try await ProcessRunner.run(DiskUtil.path, ["unmount", volume.deviceIdentifier], cancel: cancel)
            if polite.status != 0 {
                try await ProcessRunner.check(DiskUtil.path, ["unmount", "force", volume.deviceIdentifier], cancel: cancel)
            }
        } catch BakeError.failed(let message) {
            throw BakeError.failed("Could not remount the drive to verify it. (\(message))")
        }
        // The new mount point can differ, e.g. when another volume has the same name.
        let remounted = try await Self.mountedDataVolume(bsd: drive.bsdName, cancel: cancel)
        let dest = URL(fileURLWithPath: remounted.mountPoint)

        let total = files.reduce(Int64(0)) { $0 + $1.size } * 2
        try await Task.detached(priority: .userInitiated) { [r] in
            var done: Int64 = 0
            for item in files {
                try cancel.check()
                let a = try FileCopier.sha256(item.source.path, cancel: cancel) { n in
                    done += Int64(n); r.progress(done: done, total: total)
                }
                let b = try FileCopier.sha256(dest.appendingPathComponent(item.relativePath).path, cancel: cancel) { n in
                    done += Int64(n); r.progress(done: done, total: total)
                }
                guard a == b else { throw BakeError.failed("Verification failed: \(item.relativePath) differs from the image.") }
            }
        }.value
        r.log("All file checksums match")

        if win.needsSplit {
            r.detail("Checking every resource in the split install image")
            try await ProcessRunner.check(wim, ["verify", "\(dest.path)/sources/install.swm", "--ref=\(dest.path)/sources/install*.swm"], cancel: cancel) { [r] line in
                if let f = Wimlib.parseProgress(line) { r.progress(fraction: f) }
            }
            r.log("wimlib verify passed")
        }
    }

    // MARK: - Shared helpers

    struct MountedVolume {
        let deviceIdentifier: String
        let mountPoint: String
    }

    /// Finds the FAT partition diskutil just created and waits for it to mount.
    static func mountedDataVolume(bsd: String, cancel: CancelToken) async throws -> MountedVolume {
        for attempt in 0..<30 {
            try cancel.check()
            if let list = try? DiskUtil.plist(["list", "-plist", bsd]),
               let disk = (list["AllDisksAndPartitions"] as? [[String: Any]])?.first,
               let parts = disk["Partitions"] as? [[String: Any]] {
                let data = parts.first { p in
                    let content = p["Content"] as? String ?? ""
                    return content == "DOS_FAT_32" || content == "Microsoft Basic Data" || content == "Windows_FAT_32"
                }
                if let data, let id = data["DeviceIdentifier"] as? String {
                    if let mp = data["MountPoint"] as? String, !mp.isEmpty {
                        return MountedVolume(deviceIdentifier: id, mountPoint: mp)
                    }
                    if attempt % 5 == 1 { _ = try? await ProcessRunner.run(DiskUtil.path, ["mount", id]) }
                }
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw BakeError.failed("The new FAT32 volume did not mount.")
    }

    /// Total size of install*.swm files written so far.
    static func swmBytes(in dir: URL) -> Int64 {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.lowercased().hasPrefix("install") && $0.lowercased().hasSuffix(".swm") }
            .reduce(Int64(0)) { sum, name in
                let size = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path)[.size]) as? NSNumber
                return sum + (size?.int64Value ?? 0)
            }
    }

    /// Reads N from "Part Number: 1/N" (plain `info`) or "Total Parts = N" (`info --header`).
    static func splitPartCount(fromInfo text: String) -> Int? {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Part Number:"), let slash = line.lastIndex(of: "/") {
                return Int(line[line.index(after: slash)...].trimmingCharacters(in: .whitespaces))
            }
            if line.lowercased().hasPrefix("total parts"), let eq = line.lastIndex(where: { $0 == "=" || $0 == ":" }) {
                return Int(line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// Turns a low-level diskutil failure into advice when the drive itself stopped responding.
    static func explainDriveFailure(bsd: String, message: String) -> BakeError {
        let gone = (try? DiskUtil.info(bsd)) == nil
        if gone || message.contains("-69877") {
            return .failed("""
            The drive stopped responding while it was being erased\(gone ? " and has disconnected" : ""). \
            Unplug it, plug it back in and try again. If it no longer shows up, or this keeps happening, \
            the drive is probably failing; use another one. (\(message))
            """)
        }
        return .failed(message)
    }

    /// Stops Spotlight and fseventsd from holding files open on the stick (they block ejecting).
    static func disableIndexing(_ mountPoint: String) {
        let fm = FileManager.default
        fm.createFile(atPath: (mountPoint as NSString).appendingPathComponent(".metadata_never_index"), contents: Data())
        let fsev = (mountPoint as NSString).appendingPathComponent(".fseventsd")
        try? fm.createDirectory(atPath: fsev, withIntermediateDirectories: true)
        fm.createFile(atPath: (fsev as NSString).appendingPathComponent("no_log"), contents: Data())
    }

    /// Ejects, escalating to a forced unmount when Spotlight or loginwindow hold the volume.
    static func eject(bsd: String, mountPoint: String?, reporter r: JobReporter) async throws {
        sync()
        var lastError = ""
        for attempt in 1...4 {
            let res = try await ProcessRunner.run(DiskUtil.path, ["eject", "/dev/\(bsd)"])
            if res.status == 0 { r.log("Ejected /dev/\(bsd)"); return }
            lastError = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
            r.log("Eject attempt \(attempt) failed: \(lastError)")
            if let mountPoint, attempt == 1 {
                _ = try? await ProcessRunner.run("/usr/bin/mdutil", ["-i", "off", mountPoint])
            }
            if attempt >= 2 {
                r.log("Forcing unmount")
                _ = try? await ProcessRunner.run(DiskUtil.path, ["unmountDisk", "force", "/dev/\(bsd)"])
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw BakeError.failed("The drive was written but could not be ejected (\(lastError)). Eject it in Finder before unplugging.")
    }
}
