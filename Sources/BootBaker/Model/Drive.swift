import Foundation

/// An external physical whole disk, as reported by diskutil.
struct Drive: Identifiable, Hashable {
    let bsdName: String          // "disk4"
    let registryID: UInt64?      // changes when another drive takes over the same BSD name
    let mediaName: String        // "SanDisk Ultra"
    let size: Int64
    let busProtocol: String      // "USB", "Secure Digital"...
    let removable: Bool
    let volumes: [String]        // volume names currently on the disk
    let protectedReason: String? // non-nil: never offered for erasing

    var id: String { "\(bsdName)#\(registryID ?? 0)" }

    var displayName: String {
        let m = mediaName.trimmingCharacters(in: .whitespaces)
        return m.isEmpty ? "Untitled drive" : m
    }

    var sizeText: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .decimal) }

    /// Large external disks are more likely to be backup drives than USB sticks.
    var isUnusuallyLarge: Bool { size > 256_000_000_000 }

    var symbolName: String {
        switch busProtocol {
        case "Secure Digital": return "sdcard"
        case "USB": return "externaldrive.fill"
        default: return "externaldrive"
        }
    }

    /// What the user must type to confirm erasing this drive.
    var confirmationWord: String { bsdName }
}

extension Drive {
    /// Parses `diskutil info -plist` for a whole disk plus the partition list from `diskutil list -plist`.
    static func from(info: [String: Any], partitions: [[String: Any]], protectedDisks: Set<String>,
                     registryID: UInt64? = nil) -> Drive? {
        guard let bsd = info["DeviceIdentifier"] as? String,
              info["WholeDisk"] as? Bool == true else { return nil }
        let internalDisk = info["Internal"] as? Bool ?? true
        let virtual = (info["VirtualOrPhysical"] as? String) == "Virtual"
        let removable = (info["RemovableMedia"] as? Bool ?? false) || (info["Ejectable"] as? Bool ?? false)
            || (info["Removable"] as? Bool ?? false)
        let volumes = partitions.compactMap { $0["VolumeName"] as? String }.filter { !$0.isEmpty }
        var reason: String?
        if internalDisk { reason = "Internal disk" }
        else if virtual { reason = "Virtual disk" }
        else if protectedDisks.contains(bsd) { reason = "Holds the startup volume or the selected image" }
        return Drive(
            bsdName: bsd,
            registryID: registryID,
            mediaName: info["MediaName"] as? String ?? "",
            size: (info["TotalSize"] as? NSNumber)?.int64Value ?? (info["Size"] as? NSNumber)?.int64Value ?? 0,
            busProtocol: info["BusProtocol"] as? String ?? "",
            removable: removable,
            volumes: volumes,
            protectedReason: reason)
    }
}
