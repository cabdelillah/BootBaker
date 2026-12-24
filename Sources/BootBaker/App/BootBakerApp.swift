import SwiftUI
import AppKit

@main
struct BootBakerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("BootBaker", id: "main") {
            ContentView()
                .environment(model)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 620, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Image…") { model.chooseImage() }
                    .keyboardShortcut("o")
                    .disabled(model.job?.isRunning == true)
            }
            CommandGroup(after: .toolbar) {
                Button("Refresh Drives") { model.drives.refresh() }
                    .keyboardShortcut("r")
            }
            CommandMenu("Tools") {
                Button("Checksum…") { openWindow(id: "checksum") }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Link("Get Windows 11 from Microsoft", destination: URL(string: "https://www.microsoft.com/software-download/windows11")!)
                Link("Get Windows 10 from Microsoft", destination: URL(string: "https://www.microsoft.com/software-download/windows10ISO")!)
                Link("Get Ubuntu", destination: URL(string: "https://ubuntu.com/download/desktop")!)
                Divider()
                Link("About wimlib", destination: URL(string: "https://wimlib.net/")!)
            }
        }

        Window("Checksum", id: "checksum") {
            ChecksumView()
                .environment(model)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first {
            Task { @MainActor in AppModel.shared.open(url) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppModel.shared.job?.isRunning == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A drive is still being written"
        alert.informativeText = "Quitting now cancels the write and leaves the drive unusable until you write it again."
        alert.addButton(withTitle: "Keep Writing")
        alert.addButton(withTitle: "Cancel and Quit")
        alert.alertStyle = .warning
        if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        // It may have finished while the question was open.
        guard AppModel.shared.job?.isRunning == true else { return .terminateNow }
        // Wait for the tools to stop and temporary files to go before quitting.
        AppModel.shared.cancelBake { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.detachImage()
    }
}
