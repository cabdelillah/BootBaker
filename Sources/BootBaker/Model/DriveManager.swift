import Foundation
import DiskArbitration
import Observation

/// Keeps the list of external physical drives current using DiskArbitration notifications.
@MainActor
@Observable
final class DriveManager {
    private(set) var drives: [Drive] = []
    private(set) var isLoading = false
    private(set) var lastError: String?
    /// Paths whose disks must be protected (the selected image).
    var protectedPaths: [String] = [] { didSet { refresh() } }

    @ObservationIgnored private var session: DASession?
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// While a job is writing, DA events fire constantly; the job pauses refreshes.
    @ObservationIgnored var paused = false

    init() {
        startWatching()
        refresh()
    }

    func refresh() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000) // debounce bursts of DA events
            guard let self, !Task.isCancelled, !self.paused else { return }
            self.isLoading = true
            let paths = self.protectedPaths
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[Drive], Error> in
                Result { try DriveManager.loadDrives(protectedPaths: paths) }
            }.value
            guard !Task.isCancelled else { return }
            self.isLoading = false
            switch result {
            case .success(let d): self.drives = d; self.lastError = nil
            case .failure(let e): 
                // Never offer a list whose safety could not be checked.
                self.drives = []
                self.lastError = e.localizedDescription
            }
        }
    }

    nonisolated static func loadDrives(protectedPaths: [String]) throws -> [Drive] {
        let list = try DiskUtil.plist(["list", "-plist", "external", "physical"])
        let wholes = list["WholeDisks"] as? [String] ?? []
        let all = list["AllDisksAndPartitions"] as? [[String: Any]] ?? []
        let protected = try DiskUtil.protectedWholeDisks(alsoProtecting: protectedPaths)
        var drives: [Drive] = []
        for bsd in wholes {
            guard let info = try? DiskUtil.info(bsd) else { continue }
            let entry = all.first { $0["DeviceIdentifier"] as? String == bsd }
            var parts = entry?["Partitions"] as? [[String: Any]] ?? []
            if let entry, entry["VolumeName"] != nil { parts.append(entry) } // unpartitioned media
            if let d = Drive.from(info: info, partitions: parts, protectedDisks: protected,
                                  registryID: DiskUtil.registryID(of: bsd)) {
                drives.append(d)
            }
        }
        return drives.sorted { $0.bsdName.localizedStandardCompare($1.bsdName) == .orderedAscending }
    }

    private func startWatching() {
        guard let s = DASessionCreate(kCFAllocatorDefault) else { return }
        session = s
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let callback: DADiskAppearedCallback = { _, context in
            guard let context else { return }
            let mgr = Unmanaged<DriveManager>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { mgr.refresh() }
        }
        let gone: DADiskDisappearedCallback = { _, context in
            guard let context else { return }
            let mgr = Unmanaged<DriveManager>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { mgr.refresh() }
        }
        DARegisterDiskAppearedCallback(s, nil, callback, ctx)
        DARegisterDiskDisappearedCallback(s, nil, gone, ctx)
        DASessionScheduleWithRunLoop(s, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }
}
