import Foundation

/// The Commands tab: the history of every command the agents ran, searchable.
///
/// Off until you turn it on, because it is the one thing in Corral that keeps
/// what an agent wrote after the agent's own transcript is gone. Turned on,
/// it reads the transcripts still on disk, then what is added to them every
/// thirty seconds for as long as Corral runs; a transcript written while
/// Corral was closed is read the next time it opens, as long as the tool has
/// not deleted it by then.
@MainActor
final class CommandHistoryModel: ObservableObject {

    static let shared = CommandHistoryModel()

    nonisolated static let enabledKey = "commandHistoryEnabled"
    nonisolated static let retentionKey = "commandHistoryRetentionDays"

    /// How long commands are kept, in days; nought keeps them all.
    nonisolated static let retentionChoices = [90, 365, 0]
    nonisolated static let defaultRetention = 365

    /// Read by the command line too, which has no model.
    nonisolated static var isEnabledInDefaults: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    nonisolated static func retention(in defaults: UserDefaults = .standard) -> Int {
        defaults.object(forKey: retentionKey) == nil ? defaultRetention : max(0, defaults.integer(forKey: retentionKey))
    }

    @Published private(set) var isEnabled: Bool
    @Published var retentionDays: Int {
        didSet {
            UserDefaults.standard.set(retentionDays, forKey: Self.retentionKey)
            if isEnabled { prune() }
        }
    }

    @Published var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    @Published var project: String? { didSet { if project != oldValue { scheduleSearch() } } }
    @Published var tool: Tool? { didSet { if tool != oldValue { scheduleSearch() } } }
    @Published var failedOnly = false { didSet { if failedOnly != oldValue { scheduleSearch() } } }

    nonisolated static let timelineRangeKey = "commandTimelineRange"
    /// How far back the chart above the list looks. Remembered.
    @Published var timelineRange: CommandTimeline.Range {
        didSet {
            guard timelineRange != oldValue else { return }
            UserDefaults.standard.set(timelineRange.rawValue, forKey: Self.timelineRangeKey)
            search()
        }
    }
    /// The filtered commands over that range, five minutes a column.
    @Published private(set) var timeline: CommandTimeline?

    @Published private(set) var results: [CommandRecord] = []
    @Published private(set) var total = 0
    @Published private(set) var oldest: Date?
    @Published private(set) var projects: [CommandProject] = []
    @Published private(set) var bytesOnDisk: Int64 = 0
    /// Files read and files to read, while an import is reading more than a
    /// handful — the first one, mostly.
    @Published private(set) var importing: (done: Int, of: Int)?
    @Published private(set) var searching = false
    @Published private(set) var storeFailed = false

    nonisolated static let pageSize = 500

    /// "1 year", "90 days", "Forever".
    nonisolated static func retentionLabel(_ days: Int) -> String {
        switch days {
        case 0: return "Forever"
        case 365: return "1 year"
        default: return "\(days) days"
        }
    }

    private let connections = CommandConnections()
    private var timer: Timer?
    private var ingestRunning = false
    private var pendingSearch: DispatchWorkItem?
    private var searchGeneration = 0

    private static let interval: TimeInterval = 30

    private init() {
        isEnabled = Self.isEnabledInDefaults
        retentionDays = Self.retention()
        timelineRange = UserDefaults.standard.string(forKey: Self.timelineRangeKey)
            .flatMap(CommandTimeline.Range.init(rawValue:)) ?? .sixHours
    }

    /// At launch.
    func start() {
        guard isEnabled else { return }
        resume()
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            resume()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func resume() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            Task { @MainActor in CommandHistoryModel.shared.ingest() }
        }
        timer?.tolerance = 5
        ingest()
        search()
    }

    /// Reads what is new in the transcripts.
    func ingest() {
        guard isEnabled, !ingestRunning else { return }
        ingestRunning = true
        let retention = retentionDays
        connections.write { store in
            var report = CommandIngest.Report()
            if let store {
                report = CommandIngest.run(store: store) { done, of in
                    // Only a long read is worth a bar.
                    guard of >= 20 else { return }
                    Task { @MainActor in
                        CommandHistoryModel.shared.importing = done < of ? (done, of) : nil
                    }
                }
                if retention > 0 {
                    store.prune(before: Date().addingTimeInterval(-Double(retention) * 86_400))
                }
            }
            let failed = store == nil
            let added = report.added
            Task { @MainActor in
                let model = CommandHistoryModel.shared
                model.ingestRunning = false
                model.importing = nil
                model.storeFailed = failed
                // The chart's right edge is the clock's, so a quiet spell still
                // moves it along once the current five minutes are over.
                let behind = model.timeline.map { $0.end <= Date() } ?? true
                if added > 0 || model.total == 0 || behind { model.search() }
            }
        }
    }

    func scheduleSearch() {
        pendingSearch?.cancel()
        let work = DispatchWorkItem { Task { @MainActor in CommandHistoryModel.shared.search() } }
        pendingSearch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func search() {
        // Off, a history kept earlier can still be counted and deleted; with
        // none, there is no file to make just to say so.
        guard isEnabled || FileManager.default.fileExists(atPath: CommandStore.defaultURL.path) else { return }
        searchGeneration += 1
        let generation = searchGeneration
        let q = CommandQuery(
            text: query, project: project, tool: tool, failedOnly: failedOnly, limit: Self.pageSize
        )
        let range = timelineRange
        let windowStart = CommandTimeline.window(range)
        searching = true
        connections.read { store in
            let found = store?.search(q) ?? []
            let timeline = store?.timeline(q, from: windowStart, slices: range.slices)
            let total = store?.count() ?? 0
            let oldest = store?.oldest()
            let projects = store?.projects() ?? []
            let bytes = store?.bytesOnDisk ?? 0
            Task { @MainActor in
                let model = CommandHistoryModel.shared
                guard generation == model.searchGeneration else { return }
                model.results = found
                model.timeline = timeline
                model.total = total
                model.oldest = oldest
                model.projects = projects
                model.bytesOnDisk = bytes
                model.searching = false
            }
        }
    }

    private func prune() {
        let days = retentionDays
        guard days > 0 else { return }
        connections.write { store in
            store?.prune(before: Date().addingTimeInterval(-Double(days) * 86_400))
            Task { @MainActor in CommandHistoryModel.shared.search() }
        }
    }

    /// Deletes every command kept so far; new ones are still added while the
    /// history is on.
    func deleteAll() {
        connections.write { store in
            store?.deleteAll()
            Task { @MainActor in CommandHistoryModel.shared.search() }
        }
    }

    var isFiltered: Bool { !query.isEmpty || project != nil || tool != nil || failedOnly }

    func clearFilters() {
        query = ""
        project = nil
        tool = nil
        failedOnly = false
    }

    /// The tools that have commands in the history, for the filter.
    var tools: [Tool] { [.claudeCode, .codex] }
}

/// The history's two connections to its file, each opened on first use and
/// only ever touched on its own queue: one for the imports, which can take a
/// while, and one for searches, which should not wait for them.
private final class CommandConnections: @unchecked Sendable {
    private let writeQueue = DispatchQueue(label: "corral.commands.write", qos: .utility)
    private let readQueue = DispatchQueue(label: "corral.commands.read", qos: .userInitiated)
    private var writer: CommandStore?
    private var reader: CommandStore?

    func write(_ body: @escaping (CommandStore?) -> Void) {
        writeQueue.async {
            if self.writer == nil { self.writer = CommandStore() }
            body(self.writer)
        }
    }

    func read(_ body: @escaping (CommandStore?) -> Void) {
        readQueue.async {
            if self.reader == nil { self.reader = CommandStore() }
            body(self.reader)
        }
    }
}
