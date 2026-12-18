import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Privileged helper") {
                HelperStatusRow()
                Text("Raw (dd) mode writes straight to the drive's device file, which needs root. The helper runs as a system service, accepts requests only from this app, and refuses internal disks, the startup disk and the disk holding the image. Windows installer mode does not use it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.helper.status == .enabled || model.helper.status == .needsApproval {
                    Button("Remove Helper", role: .destructive) {
                        Task { await model.helper.uninstall() }
                    }
                }
            }
            Section("Bundled software") {
                LabeledContent("wimlib", value: wimlibVersion)
                Text("BootBaker includes wimlib-imagex by Eric Biggers, licensed under the GNU GPL v3 or later (library under LGPL v3 or later). Its license files are inside the app at Contents/Resources/wimlib. Source: wimlib.net.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding(.vertical, 8)
    }

    private var wimlibVersion: String {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/wimlib/VERSION")
        return (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Not bundled"
    }
}
