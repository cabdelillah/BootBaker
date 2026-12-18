import Foundation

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
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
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
    static func physicalWholeDisks(backing mountPoint: String) -> Set<String> {
        guard let info = try? info(mountPoint) else { return [] }
        var result = Set<String>()
        if let parent = info["ParentWholeDisk"] as? String { result.insert(parent) }
        if let stores = info["APFSPhysicalStores"] as? [[String: Any]] {
            for store in stores {
                guard let id = store["APFSPhysicalStore"] as? String else { continue }
                if let sInfo = try? self.info(id), let parent = sInfo["ParentWholeDisk"] as? String {
                    result.insert(parent)
                } else {
                    result.insert(wholeDiskName(of: id))
                }
            }
        }
        // Disk images mounted from a file: protect the disk holding the image file too.
        return result
    }

    /// "disk4s2" -> "disk4"
    static func wholeDiskName(of id: String) -> String {
        guard let r = id.range(of: #"^disk[0-9]+"#, options: .regularExpression) else { return id }
        return String(id[r])
    }

    /// Mount point of the volume containing `path` (follows statfs).
    static func mountPoint(containing path: String) -> String? {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return nil }
        return withUnsafePointer(to: &s.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    /// Whole disks that must never be erased: the startup disk and every disk holding one of `paths`.
    static func protectedWholeDisks(alsoProtecting paths: [String] = []) -> Set<String> {
        var result = physicalWholeDisks(backing: "/")
        result.formUnion(physicalWholeDisks(backing: "/System/Volumes/Data"))
        for path in paths {
            if let mp = mountPoint(containing: path) {
                result.formUnion(physicalWholeDisks(backing: mp))
            }
        }
        return result
    }

    static func isWholeDiskName(_ s: String) -> Bool {
        s.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil
    }

    /// Checks shared by app and helper before anything destructive. Returns a reason to refuse, or nil.
    static func refusalReason(forErasing bsdName: String, sourcePaths: [String]) -> String? {
        guard isWholeDiskName(bsdName) else { return "\(bsdName) is not a whole disk." }
        guard let info = try? info(bsdName) else { return "Could not read details for \(bsdName)." }
        if info["Internal"] as? Bool ?? true { return "\(bsdName) is an internal disk." }
        if info["WholeDisk"] as? Bool != true { return "\(bsdName) is not a whole disk." }
        if (info["VirtualOrPhysical"] as? String) == "Virtual" { return "\(bsdName) is a virtual disk." }
        if protectedWholeDisks(alsoProtecting: sourcePaths).contains(bsdName) {
            return "\(bsdName) holds the startup volume or the source image."
        }
        return nil
    }
}
