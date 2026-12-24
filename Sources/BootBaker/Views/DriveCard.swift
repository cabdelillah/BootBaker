import SwiftUI

struct DriveCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let drives = model.drives.drives
        StepCard(number: 2, title: "Drive", done: model.selectedDrive != nil) {
            HStack(spacing: 6) {
                if model.drives.isLoading { ProgressView().controlSize(.mini) }
                Button { model.drives.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Refresh drives")
            }
        } content: {
            if drives.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "externaldrive.badge.plus").font(.system(size: 26)).foregroundStyle(.secondary)
                    Text("Plug in a USB drive").foregroundStyle(.secondary)
                    Text("Only external drives are shown. A card in a built-in SD slot may count as internal; use a USB reader for it.")
                        .multilineTextAlignment(.center)
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 90)
            } else {
                VStack(spacing: 6) {
                    ForEach(drives) { drive in
                        DriveRow(drive: drive, selected: model.selectedDriveID == drive.id) {
                            if drive.protectedReason == nil { model.selectedDriveID = drive.id }
                        }
                    }
                }
            }
            if let err = model.drives.lastError { Callout(style: .error, text: err) }
        }
        .onChange(of: drives) { _, new in
            if let id = model.selectedDriveID, !new.contains(where: { $0.id == id && $0.protectedReason == nil }) {
                model.selectedDriveID = nil
            }
            let usable = new.filter { $0.protectedReason == nil }
            if model.selectedDriveID == nil, usable.count == 1, !usable[0].isUnusuallyLarge {
                model.selectedDriveID = usable[0].id
            }
        }
    }
}

private struct DriveRow: View {
    let drive: Drive
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                Image(systemName: drive.symbolName).font(.title2).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(drive.displayName).font(.body.weight(.medium))
                        Text(drive.bsdName).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(drive.sizeText).font(.callout.monospacedDigit())
            }
            .padding(10)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(selected ? Color.accentColor.opacity(0.12) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .disabled(drive.protectedReason != nil)
        .opacity(drive.protectedReason != nil ? 0.5 : 1)
        .help(drive.protectedReason ?? "")
    }

    private var subtitle: String {
        if let reason = drive.protectedReason { return "Can't be used: \(reason)" }
        var parts: [String] = []
        if !drive.busProtocol.isEmpty { parts.append(drive.busProtocol) }
        parts.append(drive.volumes.isEmpty ? "No volumes" : drive.volumes.joined(separator: ", "))
        return parts.joined(separator: " · ")
    }
}
