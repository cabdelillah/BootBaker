import Foundation
import AppKit
import Observation
import UserNotifications

enum BakeMode: String, CaseIterable, Identifiable {
    case windows, raw
    var id: String { rawValue }
    var title: String { self == .windows ? "Windows installer" : "Raw image (dd)" }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let drives = DriveManager()
    let helper = HelperClient()

    private(set) var source: SourceImage?
    private(set) var inspecting = false
    private(set) var inspectError: String?
    var selectedDriveID: String?
    var mode: BakeMode = .windows
    var windowsOptions = WindowsOptions() { didSet { saveDefaults() } }
    var rawVerify = true { didSet { UserDefaults.standard.set(rawVerify, forKey: "rawVerify") } }
    private(set) var job: BakeJob?
    /// The drive shown in the erase confirmation sheet, if it is open.
    var driveToConfirm: Drive?

    @ObservationIgnored private var inspectTask: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var whenJobEnds: (() -> Void)?

    private init() {
        loadDefaults()
    }

    var selectedDrive: Drive? {
        drives.drives.first { $0.id == selectedDriveID && $0.protectedReason == nil }
    }

    var isBusy: Bool { job?.isRunning == true || inspecting }

    // MARK: Image

    func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.diskImage, .init(filenameExtension: "iso")!, .init(filenameExtension: "img")!]
            .compactMap { $0 }
        panel.allowsOtherFileTypes = true
        panel.message = "Choose a Windows or Linux ISO, or a raw disk image"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        guard job?.isRunning != true else { return }
        inspectTask?.cancel()
        detachImage()
        job = nil
        source = nil
        inspectError = nil
        inspecting = true
        drives.protectedPaths = [url.path]
        inspectTask = Task {
            do {
                let image = try await ImageInspector.inspect(url)
                guard !Task.isCancelled else {
                    if image.ownsMount, let mp = image.mountPoint { ImageInspector.detach(mp) }
                    return
                }
                source = image
                if let w = image.windows {
                    mode = .windows
                    windowsOptions.label = w.info.isWindows11 ? "WIN11" : (w.productName == "Windows 10" ? "WIN10" : "WINUSB")
                } else {
                    mode = .raw
                    // Raw mode reads the file directly; the inspection mount is not needed.
                    if image.ownsMount, let mp = image.mountPoint { ImageInspector.detach(mp) }
                    source?.mountPoint = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                inspectError = error.localizedDescription
            }
            inspecting = false
        }
    }

    func detachImage() {
        if source?.ownsMount == true, let mp = source?.mountPoint {
            ImageInspector.detach(mp)
            source?.mountPoint = nil
        }
    }

    var availableModes: [BakeMode] {
        guard let source else { return [] }
        switch source.kind {
        case .windows: return [.windows]   // Windows ISOs are not hybrid images; dd would not boot.
        case .rawBootable, .unknown: return [.raw]
        }
    }

    // MARK: Readiness

    /// Why the Bake button is disabled, or nil when ready.
    var blockingReason: String? {
        if inspecting { return "Reading the image…" }
        guard let source else { return "Choose an image to start." }
        guard let drive = selectedDrive else { return "Choose a drive." }
        switch mode {
        case .windows:
            guard let w = source.windows else { return "This image is not a Windows installer." }
            if drive.size < w.requiredDriveSize { return "\(drive.displayName) is too small for this image." }
            if !w.hasUEFIBoot { return "This image has no UEFI boot files, so the drive would not start a PC." }
            if let e = SetupTweaks.validateAccountName(windowsOptions.tweaks.localAccountName) { return "Account name: \(e)" }
            if FAT32.sanitizeLabel(windowsOptions.label).isEmpty { return "Enter a volume label." }
        case .raw:
            if drive.size < source.fileSize { return "\(drive.displayName) is smaller than the image." }
            if helper.status != .enabled { return "Raw mode needs the privileged helper. Install it below." }
        }
        return nil
    }

    var warnings: [String] {
        var w: [String] = []
        if let d = selectedDrive, d.isUnusuallyLarge {
            w.append("\(d.displayName) is \(d.sizeText). Make sure it is not a backup drive.")
        }
        if let s = source, case .unknown = s.kind, mode == .raw {
            w.append("This image does not look bootable when written raw. It may not start a computer.")
        }
        return w
    }

    // MARK: Bake

    func requestBake() {
        guard blockingReason == nil else { return }
        driveToConfirm = selectedDrive
    }

    /// Starts on exactly the drive the user confirmed, never on whatever is selected by now.
    func startBake(on drive: Drive) {
        driveToConfirm = nil
        guard blockingReason == nil, let source, selectedDrive?.id == drive.id else { return }
        let steps = mode == .windows ? WindowsBaker.steps : RawBaker.steps
        let job = BakeJob(driveName: "\(drive.displayName) (\(drive.bsdName))", imageName: source.name, steps: steps)
        self.job = job
        let reporter = JobReporter(job)
        drives.paused = true
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .suddenTerminationDisabled],
            reason: "Writing a bootable drive")
        requestNotificationPermission()
        let mode = self.mode, options = windowsOptions, verify = rawVerify, helper = helper

        Task {
            do {
                switch mode {
                case .windows:
                    try await WindowsBaker(image: source, drive: drive, options: options, r: reporter).run()
                case .raw:
                    try await RawBaker(image: source, drive: drive, verify: verify, helper: helper, r: reporter).run()
                }
                job.finish(.succeeded)
            } catch BakeError.cancelled {
                job.finish(.cancelled)
            } catch {
                job.finish(job.cancelToken.isCancelled ? .cancelled : .failed(error.localizedDescription))
            }
            if mode == .raw { self.source?.mountPoint = nil }
            finishBake(job)
        }
    }

    func cancelBake() {
        job?.cancelToken.cancel()
        job?.append("Cancelling…")
    }

    func dismissJob() {
        job = nil
        selectedDriveID = nil
        drives.refresh()
    }

    /// Cancels the running job and calls `done` once it has stopped its tools and cleaned up.
    func cancelBake(then done: @escaping () -> Void) {
        guard job?.isRunning == true else { done(); return }
        whenJobEnds = done
        cancelBake()
        // A drive that hangs must not keep the app open forever.
        Task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            whenJobEnds?()
            whenJobEnds = nil
        }
    }

    private func finishBake(_ job: BakeJob) {
        defer { whenJobEnds?(); whenJobEnds = nil }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        drives.paused = false
        drives.refresh()
        NSApp.dockTile.badgeLabel = nil
        NSApp.requestUserAttention(.informationalRequest)
        notify(job)
    }

    // MARK: Notifications

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(_ job: BakeJob) {
        guard !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        switch job.outcome {
        case .succeeded:
            content.title = "Your drive is ready"
            content.body = "\(job.imageName) was written to \(job.driveName). You can unplug it."
        case .failed(let m):
            content.title = "Writing the drive failed"
            content.body = m
        case .cancelled, .running:
            return
        }
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Defaults

    private func saveDefaults() {
        var o = windowsOptions
        o.label = "WINUSB"
        if let data = try? JSONEncoder().encode(StoredOptions(scheme: o.scheme, verify: o.verify, tweaks: o.tweaks)) {
            UserDefaults.standard.set(data, forKey: "windowsOptions")
        }
    }

    private func loadDefaults() {
        if UserDefaults.standard.object(forKey: "rawVerify") != nil {
            rawVerify = UserDefaults.standard.bool(forKey: "rawVerify")
        }
        if let data = UserDefaults.standard.data(forKey: "windowsOptions"),
           let s = try? JSONDecoder().decode(StoredOptions.self, from: data) {
            windowsOptions.scheme = s.scheme
            windowsOptions.verify = s.verify
            windowsOptions.tweaks = s.tweaks
        }
    }

    private struct StoredOptions: Codable {
        var scheme: PartitionScheme
        var verify: VerifyLevel
        var tweaks: SetupTweaks
    }
}
