import Foundation
import Observation

/// One run of writing a drive: steps, progress, speed and a log, observed by the UI.
@MainActor
@Observable
final class BakeJob {
    enum StepState { case pending, running, done, skipped, failed }

    struct Step: Identifiable {
        let id: String
        let title: String
        var state: StepState = .pending
        var note: String?
    }

    enum Outcome: Equatable { case running, succeeded, failed(String), cancelled }

    let driveName: String
    let imageName: String
    private(set) var steps: [Step]
    private(set) var outcome: Outcome = .running
    private(set) var fraction: Double?
    private(set) var detail = ""
    private(set) var bytesPerSecond: Double = 0
    private(set) var secondsRemaining: Double?
    private(set) var log: [String] = []
    let startedAt = Date()
    private(set) var finishedAt: Date?

    @ObservationIgnored let cancelToken = CancelToken()
    @ObservationIgnored private var samples: [(Date, Int64)] = []

    init(driveName: String, imageName: String, steps: [(String, String)]) {
        self.driveName = driveName
        self.imageName = imageName
        self.steps = steps.map { Step(id: $0.0, title: $0.1) }
    }

    var currentStep: Step? { steps.first { $0.state == .running } }
    var isRunning: Bool { outcome == .running }

    /// Overall progress across steps (equal weight is wrong for copy vs. eject, so weight by id).
    var overallFraction: Double {
        let weights: [String: Double] = ["copy": 8, "split": 8, "write": 10, "verify": 4, "erase": 1]
        var total = 0.0, done = 0.0
        for s in steps where s.state != .skipped {
            let w = weights[s.id] ?? 0.5
            total += w
            switch s.state {
            case .done: done += w
            case .running: done += w * (fraction ?? 0)
            default: break
            }
        }
        return total > 0 ? done / total : 0
    }

    func start(_ id: String, detail: String = "") {
        for i in steps.indices where steps[i].state == .running { steps[i].state = .done }
        if let i = steps.firstIndex(where: { $0.id == id }) { steps[i].state = .running }
        fraction = nil
        self.detail = detail
        samples = []
        bytesPerSecond = 0
        secondsRemaining = nil
        if let title = steps.first(where: { $0.id == id })?.title { append("▸ \(title)") }
    }

    func skip(_ id: String, note: String? = nil) {
        if let i = steps.firstIndex(where: { $0.id == id }) {
            steps[i].state = .skipped
            steps[i].note = note
        }
    }

    func note(_ id: String, _ text: String) {
        if let i = steps.firstIndex(where: { $0.id == id }) { steps[i].note = text }
    }

    func setDetail(_ s: String) { detail = s }

    func progress(done: Int64, total: Int64) {
        guard total > 0 else { return }
        fraction = min(1, Double(done) / Double(total))
        let now = Date()
        samples.append((now, done))
        samples.removeAll { now.timeIntervalSince($0.0) > 4 }
        if let first = samples.first, now.timeIntervalSince(first.0) > 0.5 {
            bytesPerSecond = Double(done - first.1) / now.timeIntervalSince(first.0)
            secondsRemaining = bytesPerSecond > 0 ? Double(total - done) / bytesPerSecond : nil
        }
        detail = "\(Self.bytes(done)) of \(Self.bytes(total))"
    }

    func progress(fraction f: Double) {
        fraction = f
        bytesPerSecond = 0
        secondsRemaining = nil
    }

    func append(_ line: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        log.append("[\(stamp)] \(line)")
        if log.count > 5000 { log.removeFirst(log.count - 5000) }
    }

    func finish(_ outcome: Outcome) {
        for i in steps.indices where steps[i].state == .running {
            steps[i].state = outcome == .succeeded ? .done : .failed
        }
        if outcome == .succeeded {
            for i in steps.indices where steps[i].state == .pending { steps[i].state = .done }
        }
        self.outcome = outcome
        finishedAt = Date()
        fraction = outcome == .succeeded ? 1 : fraction
        bytesPerSecond = 0
        secondsRemaining = nil
        switch outcome {
        case .succeeded: append("✓ Finished in \(Self.duration(finishedAt!.timeIntervalSince(startedAt)))")
        case .failed(let m): append("✗ \(m)")
        case .cancelled: append("Cancelled")
        case .running: break
        }
    }

    var logText: String { log.joined(separator: "\n") }

    nonisolated static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .decimal) }

    nonisolated static func duration(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = t >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .abbreviated
        return f.string(from: max(1, t)) ?? "\(Int(t))s"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

/// Thread-safe handle for engine code to report into a job; throttles progress to ~10 updates a second.
final class JobReporter: @unchecked Sendable {
    private weak var job: BakeJob?
    private let lock = NSLock()
    private var lastProgress = Date.distantPast
    let cancel: CancelToken

    @MainActor init(_ job: BakeJob) {
        self.job = job
        cancel = job.cancelToken
    }

    /// Everything goes through the main queue in call order, so late progress from one step
    /// can never land in the next.
    private func post(_ update: @escaping @MainActor (BakeJob) -> Void) {
        DispatchQueue.main.async { [weak job] in
            MainActor.assumeIsolated { if let job { update(job) } }
        }
    }

    private func postAndWait(_ update: @escaping @MainActor (BakeJob) -> Void) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            post(update)
            DispatchQueue.main.async { cont.resume() }
        }
    }

    func log(_ line: String) { post { $0.append(line) } }

    func start(_ id: String, detail: String = "") async {
        await postAndWait { $0.start(id, detail: detail) }
    }

    /// `start` for synchronous callbacks.
    func startLater(_ id: String) { post { $0.start(id) } }

    func skip(_ id: String, note: String? = nil) async {
        await postAndWait { $0.skip(id, note: note) }
    }

    func note(_ id: String, _ text: String) { post { $0.note(id, text) } }

    func detail(_ s: String) { post { $0.setDetail(s) } }

    func progress(done: Int64, total: Int64, force: Bool = false) {
        guard shouldSend(force: force || done >= total) else { return }
        post { $0.progress(done: done, total: total) }
    }

    func progress(fraction: Double) {
        guard shouldSend(force: fraction >= 1) else { return }
        post { $0.progress(fraction: fraction) }
    }

    private func shouldSend(force: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        if !force && now.timeIntervalSince(lastProgress) < 0.1 { return false }
        lastProgress = now
        return true
    }
}
