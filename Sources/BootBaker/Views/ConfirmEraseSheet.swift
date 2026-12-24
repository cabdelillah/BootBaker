import SwiftUI

struct ConfirmEraseSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let drive: Drive
    @State private var typed = ""
    @FocusState private var focused: Bool

    private var confirmed: Bool {
        typed.trimmingCharacters(in: .whitespaces).lowercased() == drive.confirmationWord.lowercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 34)).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Erase \(drive.displayName)?").font(.title3.bold())
                    Text("Everything on this drive will be permanently deleted and replaced with \(model.source?.name ?? "the image").")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow { Text("Device").foregroundStyle(.secondary); Text("/dev/\(drive.bsdName)").monospaced() }
                GridRow { Text("Size").foregroundStyle(.secondary); Text(drive.sizeText) }
                GridRow { Text("Connection").foregroundStyle(.secondary); Text(drive.busProtocol.isEmpty ? "Unknown" : drive.busProtocol) }
                GridRow {
                    Text("Volumes").foregroundStyle(.secondary)
                    Text(drive.volumes.isEmpty ? "None" : drive.volumes.joined(separator: ", "))
                }
            }
            .font(.callout)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))

            if drive.isUnusuallyLarge {
                Callout(style: .warning, text: "This is a large drive. Check that it is not a backup or work disk.")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Type **\(drive.confirmationWord)** to confirm:")
                TextField(drive.confirmationWord, text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .focused($focused)
                    .onSubmit { if confirmed { model.startBake(on: drive) } }
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Erase and Bake", role: .destructive) { model.startBake(on: drive) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!confirmed)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear { focused = true }
    }
}
