import SwiftUI
import AppKit

struct JobView: View {
    let job: BakeJob
    @State private var showLog = false

    var body: some View {
        VStack(spacing: 14) {
            header
            StepCard(number: 0, title: "Progress", done: job.outcome == .succeeded) {
                ProgressView(value: job.overallFraction)
                    .progressViewStyle(.linear)
                    .tint(tint)
                stepsList
                if job.isRunning { liveDetail }
            }
            resultBanner
            logSection
        }
        .onChange(of: job.overallFraction) { _, f in
            NSApp.dockTile.badgeLabel = job.isRunning ? "\(Int(f * 100))%" : nil
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "opticaldisc").font(.title)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            Image(systemName: "externaldrive.fill").font(.title)
            VStack(alignment: .leading) {
                Text(job.imageName).font(.headline).lineLimit(1).truncationMode(.middle)
                Text("to \(job.driveName)").foregroundStyle(.secondary)
            }
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(BakeJob.duration((job.finishedAt ?? ctx.date).timeIntervalSince(job.startedAt)))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }

    private var stepsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(job.steps) { step in
                HStack(spacing: 10) {
                    stepIcon(step.state).frame(width: 18)
                    Text(step.title)
                        .foregroundStyle(step.state == .pending || step.state == .skipped ? .secondary : .primary)
                        .fontWeight(step.state == .running ? .semibold : .regular)
                    if let note = step.note {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if step.state == .running, let f = job.fraction {
                        Text("\(Int(f * 100))%").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stepIcon(_ state: BakeJob.StepState) -> some View {
        switch state {
        case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.tertiary)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    private var liveDetail: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let f = job.fraction {
                ProgressView(value: f).controlSize(.small)
            } else {
                ProgressView().progressViewStyle(.linear).controlSize(.small)
            }
            HStack {
                Text(job.detail).lineLimit(1).truncationMode(.middle)
                Spacer()
                if job.bytesPerSecond > 0 {
                    Text("\(BakeJob.bytes(Int64(job.bytesPerSecond)))/s")
                }
                if let eta = job.secondsRemaining, eta.isFinite {
                    Text("· about \(BakeJob.duration(eta)) left")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var resultBanner: some View {
        switch job.outcome {
        case .succeeded:
            Callout(style: .info, text: "Your drive is ready and has been ejected. You can unplug it and boot from it.")
        case .failed(let message):
            Callout(style: .error, text: message)
        case .cancelled:
            Callout(style: .warning, text: "Cancelled. The drive is incomplete; write it again before using it.")
        case .running:
            EmptyView()
        }
    }

    private var logSection: some View {
        DisclosureGroup(isExpanded: $showLog) {
            VStack(alignment: .trailing, spacing: 6) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(job.logText)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(height: 200)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .onChange(of: job.log.count) { _, _ in proxy.scrollTo("end") }
                }
                Button("Copy Log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(job.logText, forType: .string)
                }
                .controlSize(.small)
            }
            .padding(.top, 6)
        } label: {
            Text("Log").font(.body.weight(.medium))
        }
        .padding(.horizontal, 4)
    }

    private var tint: Color {
        switch job.outcome {
        case .failed: return .red
        case .cancelled: return .orange
        default: return .accentColor
        }
    }
}
