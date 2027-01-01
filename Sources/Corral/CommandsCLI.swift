import Foundation

/// `--commands`: the command history, from the terminal.
///
/// Reads whatever the transcripts gained since the app last looked, so the
/// answer is current whether or not the window is open, then prints the
/// newest matches first.
enum CommandsCLI {

    struct Options: Equatable {
        var search: String?
        var project: String?
        var days: Int?
        var failed = false
        var limit = 50
        var json = false
    }

    static func options(from args: [String]) -> Options {
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), args.count > i + 1 else { return nil }
            let next = args[i + 1]
            return next.hasPrefix("--") ? nil : next
        }
        var options = Options()
        options.search = value(after: "--search")
        options.project = value(after: "--project")
        options.days = value(after: "--days").flatMap(Int.init).map { max(1, $0) }
        options.failed = args.contains("--failed")
        options.limit = value(after: "--limit").flatMap(Int.init).map { min(max(1, $0), 10_000) } ?? 50
        options.json = args.contains("--json")
        return options
    }

    static func run(_ options: Options) {
        guard CommandHistoryModel.isEnabledInDefaults else {
            print("""
            Command history is off. Turn it on in Corral's Commands tab (⌘6) or in
            Settings (⌘,) ▸ History. Corral then keeps every command your
            agents run, searchable here and in the app.
            """)
            return
        }
        guard let store = CommandStore() else {
            FileHandle.standardError.write(Data("Could not open \(CommandStore.defaultURL.path)\n".utf8))
            exit(1)
        }
        CommandIngest.run(store: store)
        let retention = CommandHistoryModel.retention()
        if retention > 0 {
            store.prune(before: Date().addingTimeInterval(-Double(retention) * 86_400))
        }

        var query = CommandQuery(
            text: options.search ?? "",
            failedOnly: options.failed,
            since: options.days.map { Date().addingTimeInterval(-Double($0) * 86_400) },
            limit: options.limit
        )
        var found: [CommandRecord]
        if let wanted = options.project {
            let projects = matchingProjects(wanted, in: store.projects())
            guard !projects.isEmpty else {
                print("No commands kept from a project called \u{201C}\(wanted)\u{201D}.")
                return
            }
            found = projects.flatMap { project -> [CommandRecord] in
                query.project = project.path
                return store.search(query)
            }
            found.sort { $0.started > $1.started }
            found = Array(found.prefix(options.limit))
        } else {
            found = store.search(query)
        }

        options.json ? printJSON(found) : printTable(found, store: store)
    }

    /// By folder name, case aside, or by the whole path.
    static func matchingProjects(_ wanted: String, in projects: [CommandProject]) -> [CommandProject] {
        let lowered = wanted.lowercased()
        let expanded = (wanted as NSString).expandingTildeInPath
        return projects.filter { $0.path == expanded || $0.name.lowercased() == lowered }
    }

    private static func printTable(_ records: [CommandRecord], store: CommandStore) {
        let total = store.count()
        let since = store.oldest().map { " since \(dayFormatter.string(from: $0))" } ?? ""
        print("Corral — \(total) commands kept\(since)")
        guard !records.isEmpty else {
            print("\n  Nothing matches.")
            return
        }
        print("")
        let width = min(18, records.map(\.projectName.count).max() ?? 10)
        for record in records.reversed() {
            let when = timeFormatter.string(from: record.started)
            let project = record.projectName.padding(toLength: width, withPad: " ", startingAt: 0)
            var tail: [String] = []
            if let duration = record.duration, duration >= 1 { tail.append(duration.durationString) }
            if let label = record.outcomeLabel { tail.append(label) }
            let suffix = tail.isEmpty ? "" : "  [\(tail.joined(separator: " · "))]"
            print("  \(when)  \(project)  \(oneLine(record.command, limit: 110))\(suffix)")
        }
        if records.count < total {
            print("\n  \(records.count) shown, newest last. --limit N for more, --json for everything about each.")
        }
    }

    /// The first line, shortened, with a mark when there was more.
    static func oneLine(_ command: String, limit: Int) -> String {
        let lines = command.split(separator: "\n", omittingEmptySubsequences: true)
        var first = String(lines.first ?? "")
        let more = lines.count > 1
        if first.count > limit { first = String(first.prefix(limit - 1)) + "…" } else if more { first += " …" }
        return first
    }

    private static func printJSON(_ records: [CommandRecord]) {
        let iso = ISO8601DateFormatter()
        let rows: [[String: Any]] = records.map { record in
            var row: [String: Any] = [
                "tool": record.tool.rawValue,
                "started_at": iso.string(from: record.started),
                "command": record.command,
                "outcome": record.outcomeName,
                "subagent": record.subagent,
            ]
            row["project"] = record.project
            row["cwd"] = record.cwd
            row["branch"] = record.branch
            row["session"] = record.session
            row["summary"] = record.summary
            row["exit_code"] = record.exitCode
            if let ended = record.ended { row["ended_at"] = iso.string(from: ended) }
            if let duration = record.duration { row["duration_seconds"] = (duration * 10).rounded() / 10 }
            return row
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: rows, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        print(String(decoding: data, as: UTF8.self))
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}
