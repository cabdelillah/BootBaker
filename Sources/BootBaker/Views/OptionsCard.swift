import SwiftUI

struct OptionsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        StepCard(number: 3, title: "Options") {
            if model.source != nil {
                Text(model.mode.title).font(.callout).foregroundStyle(.secondary)
            }
        } content: {
            if model.source == nil {
                Text("Choose an image first.").foregroundStyle(.secondary)
            } else if model.mode == .windows {
                WindowsOptionsView(options: $model.windowsOptions,
                                   isWindows11: model.source?.windows?.info.isWindows11 ?? false)
            } else {
                RawOptionsView()
            }
        }
    }
}

private struct WindowsOptionsView: View {
    @Binding var options: WindowsOptions
    let isWindows11: Bool
    @State private var showTweaks = false

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 12) {
            GridRow {
                Text("Partition scheme").gridColumnAlignment(.trailing)
                VStack(alignment: .leading, spacing: 4) {
                    Picker("", selection: $options.scheme) {
                        ForEach(PartitionScheme.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                    Text(options.scheme.subtitle + ". Starts on UEFI PCs; legacy BIOS is not supported.").font(.caption).foregroundStyle(.secondary)
                }
            }
            GridRow {
                Text("Volume label")
                TextField("WINUSB", text: $options.label)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onChange(of: options.label) { _, new in
                        let clean = FAT32.sanitizeLabel(new)
                        if clean != new { options.label = clean }
                    }
            }
            GridRow {
                Text("Verify")
                VStack(alignment: .leading, spacing: 4) {
                    Picker("", selection: $options.verify) {
                        ForEach(VerifyLevel.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                    Text(options.verify.help).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        DisclosureGroup(isExpanded: $showTweaks) {
            TweaksView(tweaks: $options.tweaks, isWindows11: isWindows11)
                .padding(.top, 8)
        } label: {
            HStack {
                Text("Windows Setup tweaks").font(.body.weight(.medium))
                if !options.tweaks.isEmpty { Pill(text: "On") }
            }
        }
        .onAppear { showTweaks = !options.tweaks.isEmpty }
    }
}

private struct TweaksView: View {
    @Binding var tweaks: SetupTweaks
    let isWindows11: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $tweaks.bypassHardwareChecks) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Skip the TPM, Secure Boot and RAM requirements")
                    Text(isWindows11 ? "Lets Windows 11 install on older PCs." : "Only matters for Windows 11.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $tweaks.allowOfflineAccount) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Allow setup without a Microsoft account")
                    Text("Adds an \u{201C}I don't have internet\u{201D} path during setup.").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text("Create local account")
                TextField("Name (optional)", text: $tweaks.localAccountName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }
            if let err = SetupTweaks.validateAccountName(tweaks.localAccountName) {
                Text(err).font(.caption).foregroundStyle(.red)
            } else if !tweaks.trimmedAccount.isEmpty {
                Text("The account starts without a password. Set one in Windows after signing in.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Skip the privacy questions (choose the most private answers)", isOn: $tweaks.skipPrivacyQuestions)
            Toggle("Don't turn on BitLocker device encryption automatically", isOn: $tweaks.disableDeviceEncryption)
            Toggle(isOn: $tweaks.regionFromMac) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Use this Mac's region")
                    Text(UnattendBuilder.windowsLocale(.current).map { "Sets the Windows region and keyboard to \($0)." }
                         ?? "Windows has no match for this Mac's region; Setup will ask.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Tweaks are applied by an autounattend.xml file on the drive.")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .toggleStyle(.checkbox)
    }
}

private struct RawOptionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Text("The image is written to the drive byte for byte, like dd. This is the right mode for Linux ISOs.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Read the drive back and compare it with the image", isOn: $model.rawVerify)
                .toggleStyle(.checkbox)
            HelperStatusRow()
        }
    }
}

struct HelperStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.helper.status
        HStack(spacing: 8) {
            Image(systemName: status == .enabled ? "checkmark.shield.fill" : "shield.lefthalf.filled")
                .foregroundStyle(status == .enabled ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Privileged helper: \(status.label)").font(.callout)
                if status != .enabled {
                    Text("Writing raw devices needs admin rights. The helper only writes to external drives.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            switch status {
            case .enabled:
                EmptyView()
            case .needsApproval:
                Button("Open System Settings") { model.helper.openApprovalSettings() }
                Button("Check Again") { model.helper.refreshStatus() }
            default:
                Button("Install Helper…") { model.helper.install() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.helper.refreshStatus()
        }
    }
}
