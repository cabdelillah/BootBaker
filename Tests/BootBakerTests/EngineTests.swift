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

    func testStartupDiskIsProtected() {
        let protected = DiskUtil.protectedWholeDisks()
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
}
