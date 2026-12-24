import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 14) {
                    if let job = model.job {
                        JobView(job: job)
                    } else {
                        ImageCard()
                        DriveCard()
                        OptionsCard()
                        ForEach(model.warnings, id: \.self) { Callout(style: .warning, text: $0) }
                    }
                }
                .padding(20)
            }
            Divider()
            BottomBar()
        }
        .frame(minWidth: 560, minHeight: 600)
        .sheet(item: $model.driveToConfirm) { ConfirmEraseSheet(drive: $0) }
        .onChange(of: model.drives.drives) { _, drives in
            // The drive being confirmed was unplugged or replaced: what was typed no longer applies.
            if let d = model.driveToConfirm, !drives.contains(where: { $0.id == d.id }) { model.driveToConfirm = nil }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard model.job?.isRunning != true, let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.open(url) } }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct BottomBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            if let job = model.job {
                if job.isRunning {
                    Text("Don't unplug the drive while it is being written.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel", role: .cancel) { model.cancelBake() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Spacer()
                    Button("Done") { model.dismissJob() }
                        .keyboardShortcut(.defaultAction)
                        .controlSize(.large)
                }
            } else {
                if let reason = model.blockingReason {
                    Label(reason, systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2)
                } else if let d = model.selectedDrive {
                    Label("Everything on \(d.displayName) will be erased.", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
                Spacer()
                Button {
                    model.requestBake()
                } label: {
                    Label("Bake Drive", systemImage: "flame.fill").padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(model.blockingReason != nil)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.bar)
    }
}
