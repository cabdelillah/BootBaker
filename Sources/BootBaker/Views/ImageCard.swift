import SwiftUI

struct ImageCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        StepCard(number: 1, title: "Image", done: model.source != nil) {
            if model.source != nil {
                HStack {
                    Button("Checksum…") { openWindow(id: "checksum") }
                    Button("Change…") { model.chooseImage() }
                }
                .controlSize(.small)
            }
        } content: {
            if model.inspecting {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Reading the image…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            } else if let source = model.source {
                ImageSummary(source: source)
            } else {
                VStack(spacing: 8) {
                    if let err = model.inspectError { Callout(style: .error, text: err) }
                    Button { model.chooseImage() } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "opticaldisc").font(.system(size: 28)).foregroundStyle(.secondary)
                            Text("Drop an ISO here, or click to choose one").foregroundStyle(.secondary)
                            Text("Windows 10 and 11 installers, Linux ISOs and raw .img files")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 100)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                }
            }
        }
    }
}

private struct ImageSummary: View {
    let source: SourceImage

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Text(source.summary).font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Pill(text: source.sizeText)
                    if let w = source.windows {
                        if w.hasUEFIBoot { Pill(text: "UEFI") }
                        if w.hasBIOSBoot { Pill(text: "BIOS") }
                        if w.needsSplit { Pill(text: "install image will be split") }
                    }
                }
                if let w = source.windows, !w.info.editions.isEmpty {
                    DisclosureGroup("Editions") {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(w.info.editions, id: \.self) { Text($0).font(.callout) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                    }
                    .font(.callout)
                }
            }
        }
    }

    private var icon: String {
        switch source.kind {
        case .windows: return "square.grid.2x2.fill"
        case .rawBootable: return "terminal.fill"
        case .unknown: return "questionmark.square.dashed"
        }
    }
}
