import Foundation
import SQLite3

/// What to look for in the history.
struct CommandQuery: Equatable {
    /// Words, each of which must appear in the command, the agent's account of
    /// it, or where it ran. Case does not matter; words in double quotes are
    /// looked for together, as one phrase.
    var text = ""
    var project: String?
    var tool: Tool?
    var failedOnly = false
    var since: Date?
    var limit = 500

    /// What was typed, split on spaces outside double quotes.
    var terms: [String] {
        var terms: [String] = []
        var current = ""
        var quoted = false
        for character in text {
            if character == "\"" {
                quoted.toggle()
            } else if character.isWhitespace && !quoted {
                if !current.isEmpty { terms.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { terms.append(current) }
        return terms
    }

    /// The terms as patterns, with `%` and `_` taken literally rather than as
    /// wildcards.
    var words: [String] {
        terms.map { word in
            var escaped = ""
            for character in word {
                if character == "\\" || character == "%" || character == "_" { escaped.append("\\") }
                escaped.append(character)
            }
            return "%\(escaped)%"
        }
    }
}

/// A project in the history, with how many commands ran there.
struct CommandProject: Equatable, Identifiable {
    var path: String
    var count: Int
    var last: Date

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

/// The command history, on disk.
///
/// SQLite, the copy macOS ships: a year of commands on a busy machine is a few
/// hundred thousand rows, which is too many to hold in the memory of an app
/// that stays open all day, and a query with a `LIKE` over them is quick
/// enough not to need an index of words. One connection per queue — the
/// reader and the writer never share one — and write-ahead logging, so a
/// search never waits for an import.
///
/// The file is readable by you alone, like the transcripts it is made from.
final class CommandStore {

    static let schemaVersion: Int32 = 1

    /// For trying the history out against a file of its own, from the
    /// command line: `-commandHistoryStore /tmp/x.sqlite`.
    static let overrideKey = "commandHistoryStore"

    static var defaultURL: URL {
        if let path = UserDefaults.standard.string(forKey: overrideKey), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("Corral/commands.sqlite")
    }

    let url: URL
    private var db: OpaquePointer?

    /// Nil when the file cannot be opened or made.
    init?(url: URL = CommandStore.defaultURL) {
        self.url = url
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existed = manager.fileExists(atPath: url.path)
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            return nil
        }
        if !existed { try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        sqlite3_busy_timeout(db, 5_000)
        guard migrate() else {
            sqlite3_close_v2(db)
            return nil
        }
    }

    deinit { sqlite3_close_v2(db) }

    private func migrate() -> Bool {
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA synchronous=NORMAL")
        var version: Int32 = 0
        query("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
        guard version < Self.schemaVersion else { return true }
        let ok = exec("""
            CREATE TABLE IF NOT EXISTS commands (
                id INTEGER PRIMARY KEY,
                call TEXT NOT NULL UNIQUE,
                tool TEXT NOT NULL,
                session TEXT,
                subagent INTEGER NOT NULL DEFAULT 0,
                project TEXT,
                cwd TEXT,
                branch TEXT,
                started REAL NOT NULL,
                ended REAL,
                command TEXT NOT NULL,
                summary TEXT,
                outcome INTEGER NOT NULL DEFAULT 0,
                exit_code INTEGER
            );
            CREATE INDEX IF NOT EXISTS commands_started ON commands(started);
            CREATE INDEX IF NOT EXISTS commands_project ON commands(project, started);
            CREATE TABLE IF NOT EXISTS sources (
                path TEXT PRIMARY KEY,
                size INTEGER NOT NULL,
                modified REAL NOT NULL,
                state BLOB NOT NULL
            );
            CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
            PRAGMA user_version = \(Self.schemaVersion);
            """)
        return ok
    }

    // ─ Writing ──────────────────────────────────────────────────────────────

    /// Adds what a read found, in one transaction. A call already kept is left
    /// as it is, and one from before `floor` — deleted on purpose, or aged out
    /// — is not brought back by a file read again from its start.
    @discardableResult
    func write(_ batch: CommandBatch) -> Int {
        guard !batch.isEmpty else { return 0 }
        let floor = self.floor
        var added = 0
        transaction {
            prepare("""
                INSERT OR IGNORE INTO commands
                    (call, tool, session, subagent, project, cwd, branch, started, command, summary)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """) { statement in
                for record in batch.records {
                    if let floor, record.started < floor { continue }
                    bind(statement, 1, record.call)
                    bind(statement, 2, record.tool.rawValue)
                    bind(statement, 3, record.session)
                    sqlite3_bind_int(statement, 4, record.subagent ? 1 : 0)
                    bind(statement, 5, record.project)
                    bind(statement, 6, record.cwd)
                    bind(statement, 7, record.branch)
                    sqlite3_bind_double(statement, 8, record.started.timeIntervalSince1970)
                    bind(statement, 9, record.command)
                    bind(statement, 10, record.summary)
                    if sqlite3_step(statement) == SQLITE_DONE { added += Int(sqlite3_changes(db)) }
                    sqlite3_reset(statement)
                    sqlite3_clear_bindings(statement)
                }
            }
            prepare("UPDATE commands SET ended = ?, outcome = ?, exit_code = ? WHERE call = ?") { statement in
                for result in batch.results {
                    if let ended = result.ended {
                        sqlite3_bind_double(statement, 1, ended.timeIntervalSince1970)
                    } else {
                        sqlite3_bind_null(statement, 1)
                    }
                    sqlite3_bind_int(statement, 2, Int32(result.outcome.rawValue))
                    if let code = result.exitCode {
                        sqlite3_bind_int64(statement, 3, Int64(code))
                    } else {
                        sqlite3_bind_null(statement, 3)
                    }
                    bind(statement, 4, result.call)
                    sqlite3_step(statement)
                    sqlite3_reset(statement)
                    sqlite3_clear_bindings(statement)
                }
            }
        }
        return added
    }

    /// Where each file was read up to, by path.
    func sources() -> [String: (size: UInt64, modified: Date, state: CommandSourceState)] {
        var found: [String: (UInt64, Date, CommandSourceState)] = [:]
        let decoder = JSONDecoder()
        query("SELECT path, size, modified, state FROM sources") { row in
            guard let path = text(row, 0) else { return }
            let size = UInt64(max(0, sqlite3_column_int64(row, 1)))
            let modified = Date(timeIntervalSince1970: sqlite3_column_double(row, 2))
            let bytes = sqlite3_column_blob(row, 3)
            let length = Int(sqlite3_column_bytes(row, 3))
            guard let bytes, length > 0,
                  let state = try? decoder.decode(CommandSourceState.self, from: Data(bytes: bytes, count: length))
            else { return }
            found[path] = (size, modified, state)
        }
        return found.mapValues { (size: $0.0, modified: $0.1, state: $0.2) }
    }

    func setSource(_ path: String, size: UInt64, modified: Date, state: CommandSourceState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        prepare("INSERT OR REPLACE INTO sources (path, size, modified, state) VALUES (?, ?, ?, ?)") { statement in
            bind(statement, 1, path)
            sqlite3_bind_int64(statement, 2, Int64(size))
            sqlite3_bind_double(statement, 3, modified.timeIntervalSince1970)
            _ = data.withUnsafeBytes { raw in
                sqlite3_bind_blob(statement, 4, raw.baseAddress, Int32(raw.count), Self.transient)
            }
            sqlite3_step(statement)
        }
    }

    /// Forgets the files that are gone, so the table does not grow forever.
    func dropSources(notIn kept: Set<String>) {
        let gone = sources().keys.filter { !kept.contains($0) }
        guard !gone.isEmpty else { return }
        transaction {
            prepare("DELETE FROM sources WHERE path = ?") { statement in
                for path in gone {
                    bind(statement, 1, path)
                    sqlite3_step(statement)
                    sqlite3_reset(statement)
                }
            }
        }
    }

    /// Commands from before this are gone on purpose and stay gone.
    var floor: Date? {
        var value: Date?
        prepare("SELECT value FROM meta WHERE key = 'floor'") { statement in
            if sqlite3_step(statement) == SQLITE_ROW, let raw = text(statement, 0), let seconds = Double(raw) {
                value = Date(timeIntervalSince1970: seconds)
            }
        }
        return value
    }

    private func raiseFloor(to date: Date) {
        if let current = floor, current >= date { return }
        prepare("INSERT OR REPLACE INTO meta (key, value) VALUES ('floor', ?)") { statement in
            bind(statement, 1, String(date.timeIntervalSince1970))
            sqlite3_step(statement)
        }
    }

    /// Drops what is older than the history is kept for.
    @discardableResult
    func prune(before date: Date) -> Int {
        raiseFloor(to: date)
        var removed = 0
        prepare("DELETE FROM commands WHERE started < ?") { statement in
            sqlite3_bind_double(statement, 1, date.timeIntervalSince1970)
            if sqlite3_step(statement) == SQLITE_DONE { removed = Int(sqlite3_changes(db)) }
        }
        return removed
    }

    /// Deletes every command kept so far. Where each file was read up to is
    /// kept, so the commands still in the transcripts are not read back in:
    /// from here on, only new ones are added.
    func deleteAll(now: Date = Date()) {
        raiseFloor(to: now)
        exec("DELETE FROM commands")
        exec("VACUUM")
    }

    // ─ Reading ──────────────────────────────────────────────────────────────

    func search(_ q: CommandQuery) -> [CommandRecord] {
        let filter = filter(for: q)
        let sql = """
            SELECT call, tool, session, subagent, project, cwd, branch, started, ended,
                   command, summary, outcome, exit_code
            FROM commands \(filter.sql) ORDER BY started DESC, id DESC LIMIT ?
            """
        var found: [CommandRecord] = []
        prepare(sql) { statement in
            var index = bind(filter, to: statement)
            sqlite3_bind_int(statement, index, Int32(max(1, q.limit)))
            index += 1
            while sqlite3_step(statement) == SQLITE_ROW {
                if let record = record(statement) { found.append(record) }
            }
        }
        return found
    }

    /// The commands matching `q` over `slices` five-minute slices from
    /// `start`, and the longest finished one in each: what the chart above
    /// the list shows.
    ///
    /// `q.since` and `q.limit` are the list's and play no part here; the
    /// window is the chart's own.
    func timeline(
        _ q: CommandQuery,
        from start: Date,
        slices: Int,
        slice: TimeInterval = CommandTimeline.slice,
        shortest: TimeInterval = CommandTimeline.shortest
    ) -> CommandTimeline {
        var q = q
        q.since = nil
        var timeline = CommandTimeline(start: start, slice: slice, slices: slices)
        guard slices > 0 else { return timeline }
        let from = start.timeIntervalSince1970
        let to = timeline.end.timeIntervalSince1970

        // Numbers the code chose, written into the statement; only the
        // filter's words are bound.
        let filter = filter(for: q)
        let window = filter.sql.isEmpty ? "WHERE" : filter.sql + " AND"
        let failed = "\(CommandRecord.Outcome.failed.rawValue), \(CommandRecord.Outcome.interrupted.rawValue)"
        prepare("""
            SELECT CAST((started - \(from)) / \(slice) AS INTEGER) AS slot, COUNT(*),
                   SUM(outcome IN (\(failed)))
            FROM commands \(window) started >= \(from) AND started < \(to)
            GROUP BY slot
            """) { statement in
            bind(filter, to: statement)
            while sqlite3_step(statement) == SQLITE_ROW {
                let slot = Int(sqlite3_column_int64(statement, 0))
                guard timeline.counts.indices.contains(slot) else { continue }
                timeline.counts[slot] = Int(sqlite3_column_int64(statement, 1))
                timeline.failed[slot] = Int(sqlite3_column_int64(statement, 2))
            }
        }

        // How long a command ran is known once its result is in. A command
        // sent to the background has an end that is only when it was sent
        // there, and one still waiting has none, so neither counts here. With
        // a single MAX() in the statement, SQLite takes the other columns
        // from the row that holds it.
        prepare("""
            SELECT CAST((started - \(from)) / \(slice) AS INTEGER) AS slot, MAX(ended - started),
                   call, started, ended, outcome, command
            FROM commands \(window) ended IS NOT NULL
              AND outcome != \(CommandRecord.Outcome.background.rawValue)
              AND ended - started >= \(shortest)
              AND started >= \(from) AND started < \(to)
            GROUP BY slot
            """) { statement in
            bind(filter, to: statement)
            while sqlite3_step(statement) == SQLITE_ROW {
                let slot = Int(sqlite3_column_int64(statement, 0))
                guard timeline.longest.indices.contains(slot),
                      let call = text(statement, 2), let command = text(statement, 6) else { continue }
                timeline.longest[slot] = CommandTimeline.Run(
                    call: call,
                    started: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3)),
                    ended: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4)),
                    outcome: CommandRecord.Outcome(rawValue: Int(sqlite3_column_int(statement, 5))) ?? .unknown,
                    command: command
                )
            }
        }
        return timeline
    }

    /// The WHERE clause for a query's filters, and the words it binds.
    private struct Filter {
        var sql: String
        var strings: [String]
        var since: Date?
    }

    private func filter(for q: CommandQuery) -> Filter {
        var clauses: [String] = []
        var strings: [String] = []
        for word in q.words {
            clauses.append("""
                (command LIKE ? ESCAPE '\\' OR summary LIKE ? ESCAPE '\\' \
                OR cwd LIKE ? ESCAPE '\\' OR project LIKE ? ESCAPE '\\' OR branch LIKE ? ESCAPE '\\')
                """)
            strings += Array(repeating: word, count: 5)
        }
        if let project = q.project {
            clauses.append("project = ?")
            strings.append(project)
        }
        if let tool = q.tool {
            clauses.append("tool = ?")
            strings.append(tool.rawValue)
        }
        if q.failedOnly {
            clauses.append("outcome IN (\(CommandRecord.Outcome.failed.rawValue), \(CommandRecord.Outcome.interrupted.rawValue))")
        }
        if q.since != nil { clauses.append("started >= ?") }
        return Filter(
            sql: clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND "),
            strings: strings,
            since: q.since
        )
    }

    /// Binds a filter's values from the first parameter on, and returns the
    /// index of the next one.
    @discardableResult
    private func bind(_ filter: Filter, to statement: OpaquePointer) -> Int32 {
        var index: Int32 = 1
        for value in filter.strings {
            bind(statement, index, value)
            index += 1
        }
        if let since = filter.since {
            sqlite3_bind_double(statement, index, since.timeIntervalSince1970)
            index += 1
        }
        return index
    }

    private func record(_ row: OpaquePointer) -> CommandRecord? {
        guard let call = text(row, 0), let command = text(row, 9) else { return nil }
        return CommandRecord(
            call: call,
            tool: text(row, 1).flatMap(Tool.init(rawValue:)) ?? .claudeCode,
            session: text(row, 2),
            subagent: sqlite3_column_int(row, 3) != 0,
            project: text(row, 4),
            cwd: text(row, 5),
            branch: text(row, 6),
            started: Date(timeIntervalSince1970: sqlite3_column_double(row, 7)),
            ended: sqlite3_column_type(row, 8) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 8)),
            command: command,
            summary: text(row, 10),
            outcome: CommandRecord.Outcome(rawValue: Int(sqlite3_column_int(row, 11))) ?? .unknown,
            exitCode: sqlite3_column_type(row, 12) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(row, 12))
        )
    }

    func count() -> Int {
        var n = 0
        query("SELECT COUNT(*) FROM commands") { n = Int(sqlite3_column_int64($0, 0)) }
        return n
    }

    func oldest() -> Date? {
        var date: Date?
        query("SELECT MIN(started) FROM commands") { row in
            if sqlite3_column_type(row, 0) != SQLITE_NULL {
                date = Date(timeIntervalSince1970: sqlite3_column_double(row, 0))
            }
        }
        return date
    }

    /// Every project, the one used most recently first.
    func projects() -> [CommandProject] {
        var found: [CommandProject] = []
        query("""
            SELECT project, COUNT(*), MAX(started) FROM commands
            WHERE project IS NOT NULL GROUP BY project ORDER BY MAX(started) DESC
            """) { row in
            guard let path = text(row, 0) else { return }
            found.append(CommandProject(
                path: path,
                count: Int(sqlite3_column_int64(row, 1)),
                last: Date(timeIntervalSince1970: sqlite3_column_double(row, 2))
            ))
        }
        return found
    }

    /// The file and its write-ahead log together.
    var bytesOnDisk: Int64 {
        [url.path, url.path + "-wal"].reduce(Int64(0)) { total, path in
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?
                .int64Value ?? 0
            return total + size
        }
    }

    // ─ SQLite ───────────────────────────────────────────────────────────────

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func prepare(_ sql: String, _ body: (OpaquePointer) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        body(statement)
    }

    private func query(_ sql: String, row: (OpaquePointer) -> Void) {
        prepare(sql) { statement in
            while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
        }
    }

    private func transaction(_ body: () -> Void) {
        exec("BEGIN IMMEDIATE")
        body()
        exec("COMMIT")
    }

    private func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
        guard let value else {
            sqlite3_bind_null(statement, index)
            return
        }
        sqlite3_bind_text(statement, index, value, -1, Self.transient)
    }

    private func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        guard let raw = sqlite3_column_text(row, column) else { return nil }
        return String(cString: raw)
    }
}
