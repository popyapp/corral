import Foundation

/// Reads the agents' transcripts into the command history.
///
/// The first run reads every transcript still on disk — for Claude Code, the
/// last thirty days; for Codex, all of them — and each run after that reads
/// only what has been appended since, from the offset the last one stopped at.
/// A transcript is append-only, so nothing before that offset can have
/// changed; one that has shrunk was replaced, and is read again from the
/// start, with the calls it shares with the old one kept once.
enum CommandIngest {

    struct Source: Equatable {
        enum Kind: Equatable {
            case claude
            case claudeSubagent
            case codex
            /// Codex compresses a rollout once its session is over.
            case codexCompressed
        }

        let url: URL
        let kind: Kind
    }

    struct Report: Equatable {
        var files = 0
        var read = 0
        var added = 0
    }

    static var defaultClaudeRoot: URL { InsightStore.defaultClaudeRoot }
    static var defaultCodexRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [CodexRollouts.defaultRoot, home.appendingPathComponent(".codex/archived_sessions")]
    }

    /// Every transcript there is to read.
    static func sources(claude: URL, codex: [URL]) -> [Source] {
        let manager = FileManager.default
        let list: (URL) -> [URL] = { folder in
            (try? manager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
        }
        var found: [Source] = []
        for project in list(claude) {
            for entry in list(project) {
                if entry.pathExtension == "jsonl" {
                    found.append(Source(url: entry, kind: .claude))
                } else {
                    for file in list(entry.appendingPathComponent("subagents")) where file.pathExtension == "jsonl" {
                        found.append(Source(url: file, kind: .claudeSubagent))
                    }
                }
            }
        }
        for root in codex {
            guard let walker = manager.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            else { continue }
            for case let file as URL in walker where file.lastPathComponent.hasPrefix("rollout-") {
                if file.pathExtension == "jsonl" {
                    found.append(Source(url: file, kind: .codex))
                } else if file.lastPathComponent.hasSuffix(".jsonl.zst") {
                    found.append(Source(url: file, kind: .codexCompressed))
                }
            }
        }
        return found
    }

    /// Reads whatever is new into `store`. `progress` hears how many of the
    /// files that needed reading have been read, for the first run's bar.
    @discardableResult
    static func run(
        store: CommandStore,
        claude: URL = defaultClaudeRoot,
        codex: [URL] = defaultCodexRoots,
        zstd: URL? = Zstd.executable,
        progress: ((_ done: Int, _ of: Int) -> Void)? = nil
    ) -> Report {
        let all = sources(claude: claude, codex: codex)
        let known = store.sources()
        var report = Report(files: all.count)

        var due: [(Source, UInt64, Date)] = []
        for source in all {
            guard let stamp = FileStamp.of(source.url) else { continue }
            // Within a millisecond, not equal: the time goes through a Double
            // since 1970 on its way to the file and back, and comes back a
            // hair off whatever the file system said.
            if let seen = known[source.url.path], seen.size == stamp.size,
               abs(seen.modified.timeIntervalSince(stamp.modified)) < 0.001 {
                continue
            }
            if source.kind == .codexCompressed && zstd == nil { continue }
            due.append((source, stamp.size, stamp.modified))
        }

        for (index, (source, size, modified)) in due.enumerated() {
            let path = source.url.path
            var state = known[path]?.state ?? CommandSourceState()
            switch source.kind {
            case .codexCompressed:
                // Read whole, once: the file will not change again.
                state = CommandSourceState()
                autoreleasepool {
                    if let zstd, let data = Zstd.decompress(source.url, executable: zstd) {
                        let batch = absorb(FileTail.split(data).filter { !$0.isEmpty }, kind: source.kind, state: &state)
                        report.added += store.write(batch)
                    }
                }
                state.offset = size
                store.setSource(path, size: size, modified: modified, state: state)

            case .claude, .claudeSubagent, .codex:
                if size < state.offset { state = CommandSourceState() }
                // Saved as the file is read, against the offset reached rather
                // than the file's size, so a read cut short by quitting carries
                // on from there next time instead of being taken as finished.
                let end = forEachChunk(of: source.url, from: state.offset) { lines, next in
                    let batch = absorb(lines, kind: source.kind, state: &state)
                    report.added += store.write(batch)
                    state.offset = next
                    store.setSource(path, size: next, modified: modified, state: state)
                }
                state.offset = end
                store.setSource(path, size: size, modified: modified, state: state)
            }
            report.read += 1
            progress?(index + 1, due.count)
        }

        store.dropSources(notIn: Set(all.map(\.url.path)))
        return report
    }

    static func absorb(_ lines: [Data], kind: Source.Kind, state: inout CommandSourceState) -> CommandBatch {
        var batch = CommandBatch()
        for line in lines {
            switch kind {
            case .claude, .claudeSubagent:
                guard ClaudeCommands.wants(line, state: state),
                      let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                else { continue }
                ClaudeCommands.absorb(record, into: &batch, state: &state, subagent: kind == .claudeSubagent)
            case .codex, .codexCompressed:
                guard codexWants(line),
                      let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
                else { continue }
                CodexCommands.absorb(record, into: &batch, state: &state)
            }
        }
        return batch
    }

    private static let codexMarkers = ["_call", "session_meta", "turn_context", "exec_command_end"].map { Data($0.utf8) }

    private static func codexWants(_ line: Data) -> Bool {
        codexMarkers.contains { line.range(of: $0) != nil }
    }

    /// The complete lines after `offset`, a few megabytes at a time, each batch
    /// with the offset just past it. Returns where the last complete line
    /// ends: a line the agent is still writing is left for the next read.
    static func forEachChunk(
        of url: URL,
        from offset: UInt64,
        chunk: Int = 8 << 20,
        _ body: (_ lines: [Data], _ next: UInt64) -> Void
    ) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return offset }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil else { return offset }
        var position = offset
        var carry = Data()
        var done = false
        while !done {
            // The parser's objects are autoreleased, and a read of a 400 MB
            // transcript in one pool held gigabytes of them at the end.
            autoreleasepool {
                guard let data = try? handle.read(upToCount: chunk), !data.isEmpty else {
                    done = true
                    return
                }
                var buffer = carry
                buffer.append(data)
                guard let lastBreak = buffer.lastIndex(of: 0x0A) else {
                    carry = buffer
                    return
                }
                let cut = buffer.index(after: lastBreak)
                let complete = buffer[buffer.startIndex..<cut]
                carry = Data(buffer[cut...])
                position += UInt64(complete.count)
                body(FileTail.split(Data(complete)).filter { !$0.isEmpty }, position)
            }
        }
        return position
    }
}

/// `zstd`, for Codex's compressed rollouts. macOS does not ship it; Homebrew
/// does, and without it the compressed sessions are left unread.
enum Zstd {

    static let executable: URL? = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
        .map { URL(fileURLWithPath: $0) }

    static func decompress(_ url: URL, executable: URL, timeout: TimeInterval = 30) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["-dcq", url.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return process.terminationStatus == 0 ? data : nil
    }
}
