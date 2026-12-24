import SwiftUI
import AppKit

struct ChecksumView: View {
    @Environment(AppModel.self) private var model
    @State private var url: URL?
    @State private var result: Checksum.Result?
    @State private var progress: Double?
    @State private var expected = ""
    @State private var error: String?
    @State private var token: CancelToken?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "number.square").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text(url?.lastPathComponent ?? "No file chosen").font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("Compare against the checksum published by the download site.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Choose…", action: choose)
            }

            if let progress {
                HStack {
                    ProgressView(value: progress)
                    Button("Stop") { token?.cancel() }.controlSize(.small)
                }
            } else {
                Button("Calculate") { calculate() }.disabled(url == nil)
            }

            if let result {
                VStack(alignment: .leading, spacing: 8) {
                    HashRow(name: "SHA-256", value: result.sha256)
                    HashRow(name: "SHA-1", value: result.sha1)
                    HashRow(name: "MD5", value: result.md5)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                TextField("Paste the expected checksum", text: $expected)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                if let result, !expected.trimmingCharacters(in: .whitespaces).isEmpty {
                    if let kind = result.matches(expected) {
                        Label("Matches (\(kind)). The file is intact.", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    } else {
                        Label("Does not match. The download may be damaged or a different file.", systemImage: "xmark.seal.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            if let error { Callout(style: .error, text: error) }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { if url == nil { url = model.source?.url } }
        .onDisappear { token?.cancel() }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowsOtherFileTypes = true
        if p.runModal() == .OK, let u = p.url {
            token?.cancel()
            token = nil
            url = u; result = nil; error = nil; progress = nil
        }
    }

    private func calculate() {
        guard let url else { return }
        let t = CancelToken()
        token = t
        result = nil
        error = nil
        progress = 0
        Task.detached(priority: .userInitiated) {
            do {
                let r = try Checksum.compute(url.path, cancel: t) { f in
                    Task { @MainActor in if token === t, progress != nil { progress = f } }
                }
                await MainActor.run { if token === t { result = r; progress = nil } }
            } catch {
                await MainActor.run {
                    guard token === t else { return }
                    progress = nil
                    if !t.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }
}

private struct HashRow: View {
    let name: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(.caption.bold()).frame(width: 60, alignment: .leading)
            Text(value).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.borderless)
            .help("Copy")
        }
    }
}
