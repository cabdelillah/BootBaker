import Foundation
import IOKit

enum DiskUtilError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        switch self { case .failed(let m): return m }
    }
}

/// Thin, synchronous wrapper over `/usr/sbin/diskutil -plist`, shared by the app and the helper.
enum DiskUtil {
    static let path = "/usr/sbin/diskutil"

    static func plist(_ args: [String]) throws -> [String: Any] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        // Drain both pipes at once: a full stderr would otherwise block diskutil while we wait on stdout.
        var errData = Data()
        let drained = DispatchGroup()
        DispatchQueue.global().async(group: drained) { errData = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(data: errData, encoding: .utf8) ?? ""
            throw DiskUtilError.failed("diskutil \(args.joined(separator: " ")) failed: \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        guard let obj = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw DiskUtilError.failed("diskutil returned no property list")
        }
        return obj
    }

    static func info(_ target: String) throws -> [String: Any] {
        try plist(["info", "-plist", target])
    }

    /// The physical whole disks (e.g. "disk0") that hold the volume mounted at `mountPoint`.
    /// Throws rather than returning an incomplete answer, so callers can refuse when unsure.
    static func physicalWholeDisks(backing mountPoint: String) throws -> Set<String> {
        let volume = try info(mountPoint)
        var result = Set<String>()
        if let parent = volume["ParentWholeDisk"] as? String { result.insert(parent) }
        for store in volume["APFSPhysicalStores"] as? [[String: Any]] ?? [] {
            guard let id = store["APFSPhysicalStore"] as? String else { continue }
            result.insert(try info(id)["ParentWholeDisk"] as? String ?? wholeDiskName(of: id))
        }
        guard !result.isEmpty else { throw DiskUtilError.failed("Could not tell which disk holds \(mountPoint).") }
        return result
    }

    /// Identifies one attachment of a disk. BSD names are reused: unplug disk4, plug in another
    /// drive and it can become disk4 too, but it gets a new registry ID.
    static func registryID(of bsdName: String) -> UInt64? {
        guard let match = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS ? id : nil
    }

    /// "disk4s2" -> "disk4"
    static func wholeDiskName(of id: String) -> String {
        guard let r = id.range(of: #"^disk[0-9]+"#, options: .regularExpression) else { return id }
        return String(id[r])
    }

    /// Mount point of the local volume in `s`, or nil for one no disk here holds (e.g. a network share).
    private static func localMountPoint(_ s: inout statfs) -> String? {
        let size = Int(MAXPATHLEN)
        // Not judged by a "/dev/" device name: volumes mounted through FSKit use URL-like names.
        guard s.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
        return withUnsafePointer(to: &s.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: size) { String(cString: $0) }
        }
    }

    /// Whole disks that must never be erased: the startup disk and every disk holding a source.
    static func protectedWholeDisks(alsoProtecting paths: [String] = [], descriptor: Int32? = nil) throws -> Set<String> {
        var result = try physicalWholeDisks(backing: "/")
        result.formUnion(try physicalWholeDisks(backing: "/System/Volumes/Data"))
        for path in paths {
            var s = statfs()
            guard statfs(path, &s) == 0 else { throw DiskUtilError.failed("Could not find the disk holding \(path).") }
            if let mp = localMountPoint(&s) { result.formUnion(try physicalWholeDisks(backing: mp)) }
        }
        if let descriptor {
            var s = statfs()
            guard fstatfs(descriptor, &s) == 0 else { throw DiskUtilError.failed("Could not find the disk holding the image.") }
            if let mp = localMountPoint(&s) { result.formUnion(try physicalWholeDisks(backing: mp)) }
        }
        return result
    }

    static func isWholeDiskName(_ s: String) -> Bool {
        s.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil
    }

    /// Checks shared by app and helper before anything destructive. Returns a reason to refuse, or nil.
    /// Anything that cannot be determined counts as a reason to refuse.
    static func refusalReason(forErasing bsdName: String, expectedID: UInt64? = nil,
                              sourcePaths: [String] = [], sourceDescriptor: Int32? = nil) -> String? {
        guard isWholeDiskName(bsdName) else { return "\(bsdName) is not a whole disk." }
        guard let info = try? info(bsdName) else { return "Could not read details for \(bsdName)." }
        if info["Internal"] as? Bool ?? true { return "\(bsdName) is an internal disk." }
        if info["WholeDisk"] as? Bool != true { return "\(bsdName) is not a whole disk." }
        if (info["VirtualOrPhysical"] as? String) == "Virtual" { return "\(bsdName) is a virtual disk." }
        if let expectedID, registryID(of: bsdName) != expectedID {
            return "\(bsdName) is no longer the drive you confirmed. Select it again."
        }
        do {
            if try protectedWholeDisks(alsoProtecting: sourcePaths, descriptor: sourceDescriptor).contains(bsdName) {
                return "\(bsdName) holds the startup volume or the source image."
            }
        } catch {
            return "Could not work out which disks are in use (\(error.localizedDescription))"
        }
        return nil
    }
}
