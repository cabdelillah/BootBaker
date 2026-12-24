import XCTest
@testable import BootBaker

final class EngineTests: XCTestCase {
    func testWimlibProgressParsing() {
        XCTAssertEqual(Wimlib.parseProgress("Writing resources from part 2 of 2: 2398 MiB of 4637 MiB (51%) written")!, 2398.0 / 4637.0, accuracy: 0.0001)
        XCTAssertEqual(Wimlib.parseProgress("Verifying integrity: 12 MiB of 100 MiB (12%) done")!, 0.12, accuracy: 0.0001)
        XCTAssertEqual(Wimlib.parseProgress("Something (75%) done")!, 0.75, accuracy: 0.0001)
        XCTAssertNil(Wimlib.parseProgress("Finished splitting \"install.wim\""))
    }

    func testWimlibInfoParsing() {
        let text = """
        WIM Information:
        ----------------
        Path:           /Volumes/CCCOMA/sources/install.wim
        Image Count:    2

        Available Images:
        -----------------
        Index:                  1
        Name:                   Windows 11 Home
        Display Name:           Windows 11 Home
        Architecture:           x86_64
        Build:                  22631
        Major Version:          10

        Index:                  2
        Name:                   Windows 11 Pro
        Display Name:           Windows 11 Pro
        Architecture:           x86_64
        Build:                  22631
        """
        let info = Wimlib.parseInfo(text)
        XCTAssertEqual(info.editions, ["Windows 11 Home", "Windows 11 Pro"])
        XCTAssertEqual(info.architecture, "x86_64")
        XCTAssertEqual(info.build, 22631)
        XCTAssertTrue(info.isWindows11)
    }

    func testSplitPartCount() {
        XCTAssertEqual(WindowsBaker.splitPartCount(fromInfo: "Part Number:    1/2\nBoot Index: 0"), 2)
        XCTAssertEqual(WindowsBaker.splitPartCount(fromInfo: "Part Number                 = 1\nTotal Parts                 = 3"), 3)
        XCTAssertNil(WindowsBaker.splitPartCount(fromInfo: "Image Count: 11"))
    }

    func testSwmBytesCountsOnlySplitParts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(count: 100).write(to: dir.appendingPathComponent("install.swm"))
        try Data(count: 50).write(to: dir.appendingPathComponent("install2.swm"))
        try Data(count: 999).write(to: dir.appendingPathComponent("boot.wim"))
        XCTAssertEqual(WindowsBaker.swmBytes(in: dir), 150)
    }

    @MainActor
    func testJobReportsSpeedAndETA() async throws {
        let job = BakeJob(driveName: "d", imageName: "i", steps: [("split", "Split")])
        job.start("split")
        job.progress(done: 0, total: 1000)
        try await Task.sleep(nanoseconds: 600_000_000)
        job.progress(done: 300, total: 1000)
        XCTAssertGreaterThan(job.bytesPerSecond, 0)
        XCTAssertNotNil(job.secondsRemaining)
        XCTAssertEqual(job.fraction ?? 0, 0.3, accuracy: 0.001)
    }

    func testFATLabel() {
        XCTAssertEqual(FAT32.sanitizeLabel("ccc oma_x64fre_en-us"), "CCCOMA_X64F")
        XCTAssertEqual(FAT32.sanitizeLabel("é!"), "")
    }

    func testUnattendEmptyAndFull() throws {
        XCTAssertTrue(SetupTweaks().isEmpty)
        var t = SetupTweaks()
        t.bypassHardwareChecks = true
        t.allowOfflineAccount = true
        t.localAccountName = "Abdel & Co"
        t.skipPrivacyQuestions = true
        t.disableDeviceEncryption = true
        t.regionFromMac = true
        let xml = UnattendBuilder.xml(t, locale: Locale(identifier: "fr_FR"))
        XCTAssertTrue(xml.contains("BypassTPMCheck"))
        XCTAssertTrue(xml.contains("BypassNRO"))
        XCTAssertTrue(xml.contains("PreventDeviceEncryption"))
        XCTAssertTrue(xml.contains("<Name>Abdel &amp; Co</Name>"))
        XCTAssertTrue(xml.contains("<UserLocale>fr-FR</UserLocale>"))
        XCTAssertTrue(xml.contains("processorArchitecture=\"arm64\""))
        // Must be well-formed XML.
        _ = try XMLDocument(xmlString: xml, options: [])
    }

    func testAccountValidation() {
        XCTAssertNil(SetupTweaks.validateAccountName(""))
        XCTAssertNil(SetupTweaks.validateAccountName("Abdel"))
        XCTAssertNotNil(SetupTweaks.validateAccountName("Administrator"))
        XCTAssertNotNil(SetupTweaks.validateAccountName("a/b"))
        XCTAssertNotNil(SetupTweaks.validateAccountName(String(repeating: "x", count: 21)))
    }

    func testDriveParsingRefusesInternal() {
        let info: [String: Any] = ["DeviceIdentifier": "disk0", "WholeDisk": true, "Internal": true, "TotalSize": NSNumber(value: 500)]
        XCTAssertNotNil(Drive.from(info: info, partitions: [], protectedDisks: [])?.protectedReason)
        let ext: [String: Any] = ["DeviceIdentifier": "disk4", "WholeDisk": true, "Internal": false,
                                  "MediaName": "SanDisk", "TotalSize": NSNumber(value: 32_000_000_000), "BusProtocol": "USB"]
        let d = Drive.from(info: ext, partitions: [["VolumeName": "STICK"]], protectedDisks: [])
        XCTAssertNil(d?.protectedReason)
        XCTAssertEqual(d?.volumes, ["STICK"])
        XCTAssertNotNil(Drive.from(info: ext, partitions: [], protectedDisks: ["disk4"])?.protectedReason)
    }

    func testStartupDiskIsProtected() throws {
        let protected = try DiskUtil.protectedWholeDisks()
        XCTAssertFalse(protected.isEmpty)
        for disk in protected {
            XCTAssertNotNil(DiskUtil.refusalReason(forErasing: disk, sourcePaths: []))
        }
        XCTAssertNotNil(DiskUtil.refusalReason(forErasing: "disk0s2", sourcePaths: []))
        XCTAssertNotNil(DiskUtil.refusalReason(forErasing: "disk0; rm -rf /", sourcePaths: []))
    }

    func testFileCopierPlanExcludes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sources"), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: root.appendingPathComponent("sources/install.wim"))
        try Data([4]).write(to: root.appendingPathComponent("setup.exe"))
        defer { try? FileManager.default.removeItem(at: root) }
        let items = try FileCopier.plan(root: root, excluding: ["sources/install.wim"])
        XCTAssertEqual(Set(items.map(\.relativePath)), ["sources", "setup.exe"])
    }

    func testChecksum() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        let r = try Checksum.compute(f.path, cancel: CancelToken()) { _ in }
        XCTAssertEqual(r.sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(r.md5, "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(r.matches("BA7816BF 8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD"), "SHA-256")
    }

    // MARK: Safety

    func testUnknownVolumeIsAnErrorNotAnEmptyAnswer() {
        XCTAssertThrowsError(try DiskUtil.physicalWholeDisks(backing: "/no/such/volume"))
        XCTAssertThrowsError(try DiskUtil.protectedWholeDisks(alsoProtecting: ["/no/such/file.iso"]))
    }

    func testSourceDescriptorProtectsItsDisk() throws {
        let f = try temporaryFile(Data([1]))
        defer { try? FileManager.default.removeItem(at: f) }
        let h = try FileHandle(forReadingFrom: f)
        defer { try? h.close() }
        XCTAssertFalse(try DiskUtil.protectedWholeDisks(descriptor: h.fileDescriptor).isEmpty)
        XCTAssertThrowsError(try DiskUtil.protectedWholeDisks(descriptor: -1))
    }

    func testReplacedDriveIsADifferentDrive() throws {
        XCTAssertNotNil(DiskUtil.registryID(of: "disk0"))
        XCTAssertNil(DiskUtil.registryID(of: "disk9999"))
        let info: [String: Any] = ["DeviceIdentifier": "disk4", "WholeDisk": true, "Internal": false]
        let a = try XCTUnwrap(Drive.from(info: info, partitions: [], protectedDisks: [], registryID: 1))
        let b = try XCTUnwrap(Drive.from(info: info, partitions: [], protectedDisks: [], registryID: 2))
        XCTAssertNotEqual(a.id, b.id)
    }

    // MARK: Raw copy

    private func temporaryFile(_ data: Data) throws -> URL {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: f)
        return f
    }

    private func tool(_ path: String, _ args: [String]) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    /// Writes to the raw device of a scratch disk image, which behaves like a drive's /dev/rdiskN but needs no root.
    func testRawCopyToARealBlockDevice() throws {
        var bytes = [UInt8](repeating: 0, count: 9 * 1024 * 1024 + 700) // several chunks, not a whole sector
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 ^ (i >> 9)) }
        let image = try temporaryFile(Data(bytes))
        let disk = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).dmg")
        defer { [image, disk].forEach { try? FileManager.default.removeItem(at: $0) } }
        _ = try tool("/usr/bin/hdiutil", ["create", "-size", "16m", "-layout", "NONE", disk.path])
        let attached = try tool("/usr/bin/hdiutil", ["attach", "-nomount", disk.path])
        let dev = try XCTUnwrap(attached.split(whereSeparator: \.isWhitespace).first.map(String.init))
        let bsd = (dev as NSString).lastPathComponent
        defer { _ = try? tool("/usr/bin/hdiutil", ["detach", dev, "-force"]) }

        XCTAssertNotNil(DiskUtil.refusalReason(forErasing: bsd), "disk images must be refused as targets")
        let src = open(image.path, O_RDONLY), dst = open("/dev/r\(bsd)", O_RDWR)
        XCTAssertGreaterThanOrEqual(dst, 0)
        defer { close(src); close(dst) }
        var phases = Set<String>()
        try RawCopy.run(source: src, device: dst, size: Int64(bytes.count), blockSize: 512, verify: true,
                        isCancelled: { false }) { phase, _, _ in phases.insert(phase) }
        XCTAssertEqual(phases, ["Writing", "Verifying"])

        let padded = Int(RawCopy.paddedSize(Int64(bytes.count), blockSize: 512))
        var back = [UInt8](repeating: 1, count: padded)
        lseek(dst, 0, SEEK_SET)
        XCTAssertEqual(read(dst, &back, padded), padded)
        XCTAssertTrue(back.prefix(bytes.count).elementsEqual(bytes))
        XCTAssertTrue(back.dropFirst(bytes.count).allSatisfy { $0 == 0 })
    }

    func testRawCopyStopsOnCancelAndTruncatedSource() throws {
        let image = try temporaryFile(Data(count: 1000)), out = try temporaryFile(Data())
        defer { [image, out].forEach { try? FileManager.default.removeItem(at: $0) } }
        let src = open(image.path, O_RDONLY), dst = open(out.path, O_RDWR)
        defer { close(src); close(dst) }
        XCTAssertThrowsError(try RawCopy.run(source: src, device: dst, size: 1000, blockSize: 512, verify: false,
                                             isCancelled: { true }) { _, _, _ in })
        XCTAssertEqual(try Data(contentsOf: out).count, 0)
        XCTAssertThrowsError(try RawCopy.run(source: src, device: dst, size: 5000, blockSize: 512, verify: false,
                                             isCancelled: { false }) { _, _, _ in })
        XCTAssertEqual(RawCopy.paddedSize(4097, blockSize: 4096), 8192)
        XCTAssertEqual(RawCopy.paddedSize(4096, blockSize: 4096), 4096)
    }

    // MARK: Processes and reporting

    func testProcessOutputIsCompleteAndOrdered() async throws {
        for _ in 0..<20 {
            let r = try await ProcessRunner.run("/usr/bin/seq", ["1", "5000"])
            XCTAssertEqual(r.output, (1...5000).map { "\($0)\n" }.joined())
        }
    }

    func testCancelStopsAProcess() async throws {
        let token = CancelToken()
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { token.cancel() }
        do {
            _ = try await ProcessRunner.run("/bin/sleep", ["30"], cancel: token)
            XCTFail("should have been cancelled")
        } catch BakeError.cancelled {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    @MainActor
    func testLateProgressStaysInItsStep() async {
        let job = BakeJob(driveName: "d", imageName: "i", steps: [("copy", "Copy"), ("eject", "Eject")])
        let r = JobReporter(job)
        await r.start("copy")
        r.progress(done: 10, total: 10, force: true)
        await r.start("eject")
        XCTAssertNil(job.fraction)
        XCTAssertEqual(job.currentStep?.id, "eject")
    }

    // MARK: Windows details

    func testWindowsLocale() {
        XCTAssertEqual(UnattendBuilder.windowsLocale(Locale(identifier: "fr_CA")), "fr-CA")
        XCTAssertEqual(UnattendBuilder.windowsLocale(Locale(identifier: "en_DZ")), "en-US")
        XCTAssertEqual(UnattendBuilder.windowsLocale(Locale(identifier: "zh-Hant_TW")), "zh-TW")
        XCTAssertNil(UnattendBuilder.windowsLocale(Locale(identifier: "tlh")))
        var t = SetupTweaks()
        t.regionFromMac = true
        XCTAssertFalse(UnattendBuilder.hasSettings(t, locale: Locale(identifier: "tlh")))
        XCTAssertTrue(UnattendBuilder.hasSettings(t, locale: Locale(identifier: "en_DZ")))
    }

    func testInstallImageSizing() {
        func details(_ name: String, _ size: Int64) -> SourceImage.WindowsDetails {
            .init(installRelativePath: "sources/\(name)", installSize: size, contentSize: size + 1000,
                  largestOtherFile: 1000, info: .init(), hasUEFIBoot: true, volumeName: "X")
        }
        XCTAssertFalse(details("install.wim", FAT32.maxFileSize).needsSplit)
        XCTAssertTrue(details("install.wim", FAT32.maxFileSize + 1).needsSplit)
        XCTAssertFalse(details("install.wim", 5_000_000_000).needsConversion)
        XCTAssertFalse(details("install.esd", 3_000_000_000).needsConversion)
        let esd = details("install.esd", 5_000_000_000)
        XCTAssertTrue(esd.needsConversion)
        XCTAssertGreaterThan(esd.requiredDriveSize, 8_000_000_000)
    }

    func testInspectorRejectsFolders() async {
        do {
            _ = try await ImageInspector.inspect(FileManager.default.temporaryDirectory)
            XCTFail("a folder is not an image")
        } catch {}
    }

    func testChecksumMatchesPastedLines() {
        let r = Checksum.Result(sha256: String(repeating: "ab", count: 32), sha1: String(repeating: "cd", count: 20), md5: String(repeating: "ef", count: 16))
        XCTAssertEqual(r.matches("\(r.sha256)  Win10.iso"), "SHA-256")
        XCTAssertEqual(r.matches("SHA256 (Win10.iso) = \(r.sha256.uppercased())"), "SHA-256")
        XCTAssertEqual(r.matches("md5: \(r.md5)"), "MD5")
        XCTAssertNil(r.matches("SHA256 (Win10.iso) = 1234"))
        XCTAssertNil(Checksum.Result().matches(""))
    }

    /// Copy, split and thorough verify with a real Windows ISO, on a scratch disk image. Opt in with
    /// TEST_RUNNER_BOOTBAKER_ISO=/path/to/windows.iso, or a mounted one as
    /// /Volumes/NAME/ (needs about 7 GB of free space).
    @MainActor
    func testWindowsPipelineWithRealISO() async throws {
        guard let iso = ProcessInfo.processInfo.environment["BOOTBAKER_ISO"] else { throw XCTSkip("BOOTBAKER_ISO is not set") }
        let url = URL(fileURLWithPath: iso)
        var image = SourceImage(url: url, fileSize: 0, kind: .unknown)
        if url.hasDirectoryPath { // already mounted
            image.mountPoint = url.path
            if let details = await ImageInspector.windowsDetails(mount: url.path) { image.kind = .windows(details) }
        } else {
            image = try await ImageInspector.inspect(url)
        }
        defer { if image.ownsMount, let mp = image.mountPoint { ImageInspector.detach(mp) } }
        let win = try XCTUnwrap(image.windows), mount = try XCTUnwrap(image.mountPoint)
        let items = try FileCopier.plan(root: URL(fileURLWithPath: mount), excluding: [win.installRelativePath.lowercased()])
        XCTAssertEqual(try FileCopier.plan(root: URL(fileURLWithPath: mount), excluding: []).count, items.count + 1)

        let disk = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sparseimage")
        defer { try? FileManager.default.removeItem(at: disk) }
        _ = try tool("/usr/bin/hdiutil", ["create", "-size", "8g", "-type", "SPARSE", "-layout", "NONE", disk.path])
        let attached = try tool("/usr/bin/hdiutil", ["attach", "-nomount", disk.path])
        let dev = try XCTUnwrap(attached.split(whereSeparator: \.isWhitespace).first.map(String.init))
        defer { _ = try? tool("/usr/bin/hdiutil", ["detach", dev, "-force"]) }
        let bsd = (dev as NSString).lastPathComponent
        let info = try DiskUtil.info(bsd)
        try XCTSkipUnless(info["VirtualOrPhysical"] as? String == "Virtual", "only ever erase the scratch image")
        _ = try tool(DiskUtil.path, ["eraseDisk", "FAT32", "BBTEST", "MBR", dev])

        let job = BakeJob(driveName: "scratch", imageName: "iso", steps: WindowsBaker.steps)
        let r = JobReporter(job)
        let drive = Drive(bsdName: bsd, registryID: DiskUtil.registryID(of: bsd), mediaName: "", size: 8 << 30,
                          busProtocol: "", removable: true, volumes: [], protectedReason: nil)
        var options = WindowsOptions()
        options.verify = .thorough
        let baker = WindowsBaker(image: image, drive: drive, options: options, r: r)
        let volume = try await WindowsBaker.mountedDataVolume(bsd: bsd, cancel: r.cancel)
        let dest = URL(fileURLWithPath: volume.mountPoint)
        try await Task.detached { try FileCopier.copy(items, to: dest, cancel: r.cancel) { _ in } }.value
        try await baker.split(win: win, isoMount: mount, dest: dest)
        try await baker.verify(items: items, win: win, dest: dest, volume: volume)
        XCTAssertTrue(job.logText.contains("wimlib verify passed"))
    }
}
