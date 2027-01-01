import XCTest
@testable import Corral

/// The command history: reading commands out of transcripts, masking secrets,
/// keeping them on disk and finding them again.
final class CommandHistoryTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("corral-commands-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // ─ Transcript lines ─────────────────────────────────────────────────────

    private func json(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func claudeCall(
        _ id: String,
        _ command: String,
        description: String? = "Run it",
        cwd: String = "/work/app",
        at: String = "2026-12-31T10:00:00.000Z",
        sidechain: Bool = false,
        background: Bool = false
    ) -> String {
        var input: [String: Any] = ["command": command]
        if let description { input["description"] = description }
        if background { input["run_in_background"] = true }
        // Compact, the way Claude Code writes it, so the byte pre-filter sees
        // `"name":"Bash"`.
        return json([
            "type": "assistant", "timestamp": at, "cwd": cwd, "sessionId": "s1",
            "gitBranch": "main", "isSidechain": sidechain,
            "message": ["content": [["type": "tool_use", "id": id, "name": "Bash", "input": input]]],
        ])
    }

    private func claudeResult(
        _ id: String,
        _ text: String,
        error: Bool = false,
        extra: [String: Any] = [:],
        at: String = "2026-12-31T10:00:04.000Z"
    ) -> String {
        json([
            "type": "user", "timestamp": at, "cwd": "/work/app", "sessionId": "s1",
            "toolUseResult": extra.merging(["stdout": text, "interrupted": false]) { a, _ in a },
            "message": ["content": [[
                "type": "tool_result", "tool_use_id": id, "content": text, "is_error": error,
            ]]],
        ])
    }

    private func read(_ lines: [String], kind: CommandIngest.Source.Kind = .claude) -> CommandBatch {
        var state = CommandSourceState()
        return CommandIngest.absorb(lines.map { Data($0.utf8) }, kind: kind, state: &state)
    }

    // ─ Claude Code ──────────────────────────────────────────────────────────

    func testAClaudeBashCallAndItsResultBecomeOneCommand() {
        let batch = read([
            claudeCall("t1", "  npm test  ", description: "Run the tests"),
            claudeResult("t1", "12 passing"),
        ])
        XCTAssertEqual(batch.records.count, 1)
        let record = batch.records[0]
        XCTAssertEqual(record.call, "t1")
        XCTAssertEqual(record.tool, .claudeCode)
        XCTAssertEqual(record.command, "npm test")
        XCTAssertEqual(record.summary, "Run the tests")
        XCTAssertEqual(record.cwd, "/work/app")
        XCTAssertEqual(record.project, "/work/app")
        XCTAssertEqual(record.branch, "main")
        XCTAssertEqual(record.session, "s1")
        XCTAssertFalse(record.subagent)
        XCTAssertEqual(batch.results, [CommandResult(
            call: "t1",
            ended: ClaudeSessionActivityReader.timestamp("2026-12-31T10:00:04.000Z"),
            outcome: .succeeded,
            exitCode: 0
        )])
    }

    func testClaudeResultsAreToldApart() {
        let batch = read([
            claudeCall("a", "false"), claudeResult("a", "Exit code 2\nboom", error: true),
            claudeCall("b", "rm -rf /"), claudeResult("b", "Permission for this action was denied.", error: true),
            claudeCall("c", "sleep 100"), claudeResult("c", "", extra: ["interrupted": true]),
            claudeCall("d", "npm run dev", background: true),
            claudeResult("d", "Command running in background with ID: b1", extra: ["backgroundTaskId": "b1"]),
            claudeCall("e", "swift build"), claudeResult("e", "Command timed out after 2m 0.0s", error: true),
            claudeCall("f", "ls"), claudeResult("f", "The server-side auto mode classifier gave no verdict", error: true),
        ])
        let outcomes = Dictionary(uniqueKeysWithValues: batch.results.map { ($0.call, ($0.outcome, $0.exitCode)) })
        XCTAssertEqual(outcomes["a"]?.0, .failed)
        XCTAssertEqual(outcomes["a"]?.1, 2)
        XCTAssertEqual(outcomes["b"]?.0, .notRun)
        XCTAssertEqual(outcomes["c"]?.0, .interrupted)
        XCTAssertEqual(outcomes["d"]?.0, .background)
        XCTAssertEqual(outcomes["e"]?.0, .failed)
        XCTAssertNil(outcomes["e"]?.1)
        XCTAssertEqual(outcomes["f"]?.0, .notRun)
    }

    func testOtherToolsAndTheirResultsAreLeftAlone() {
        let read = json([
            "type": "assistant", "timestamp": "2026-12-31T10:00:00.000Z", "cwd": "/w",
            "message": ["content": [["type": "tool_use", "id": "r1", "name": "Read", "input": ["file_path": "/x"]]]],
        ])
        let batch = self.read([read, claudeResult("r1", "file text")])
        XCTAssertTrue(batch.isEmpty)
    }

    func testLinesThatCannotMatterSkipTheParser() {
        let idle = CommandSourceState()
        var waiting = CommandSourceState()
        waiting.pending["t1"] = 1
        XCTAssertTrue(ClaudeCommands.wants(Data(claudeCall("t1", "ls").utf8), state: idle))
        XCTAssertFalse(ClaudeCommands.wants(Data(claudeResult("t1", "x").utf8), state: idle))
        XCTAssertTrue(ClaudeCommands.wants(Data(claudeResult("t1", "x").utf8), state: waiting))
        XCTAssertFalse(ClaudeCommands.wants(Data(#"{"type":"user","message":{"content":"hi"}}"#.utf8), state: waiting))
    }

    func testTheProjectIsWhereTheSessionStartedNotWhereACdTookIt() {
        let batch = read([
            claudeCall("a", "cd corral", cwd: "/work"),
            claudeCall("b", "swift build", cwd: "/work/corral"),
        ])
        XCTAssertEqual(batch.records.map(\.project), ["/work", "/work"])
        XCTAssertEqual(batch.records.map(\.cwd), ["/work", "/work/corral"])
        XCTAssertEqual(batch.records[1].projectName, "work")
    }

    func testSubagentCommandsAreMarked() {
        XCTAssertTrue(read([claudeCall("a", "ls", sidechain: true)]).records[0].subagent)
        XCTAssertTrue(read([claudeCall("b", "ls")], kind: .claudeSubagent).records[0].subagent)
    }

    func testAResultInALaterReadFindsItsCall() {
        var state = CommandSourceState()
        let first = CommandIngest.absorb([Data(claudeCall("t1", "make").utf8)], kind: .claude, state: &state)
        XCTAssertEqual(first.records.count, 1)
        XCTAssertEqual(state.pending, ["t1": 1])
        let second = CommandIngest.absorb([Data(claudeResult("t1", "ok").utf8)], kind: .claude, state: &state)
        XCTAssertEqual(second.results.map(\.call), ["t1"])
        XCTAssertTrue(state.pending.isEmpty)
    }

    // ─ Codex ────────────────────────────────────────────────────────────────

    private func codex(_ type: String, _ payload: [String: Any], at: String = "2026-11-24T05:52:40.000Z") -> String {
        json(["type": type, "timestamp": at, "payload": payload])
    }

    func testACodexScriptThatRanTwoCommandsKeepsBoth() {
        let script = #"const a = await tools.exec_command({"cmd":"git status","max_output_tokens":1000});"#
            + "\n" + #"const b = await tools.exec_command({"cmd":"rg \"TODO\" src"}); text(b.output);"#
        let batch = read([
            codex("session_meta", ["id": "c1", "cwd": "/work/voice"]),
            codex("response_item", ["type": "custom_tool_call", "call_id": "call_1", "name": "exec", "input": script]),
            codex("response_item", [
                "type": "custom_tool_call_output", "call_id": "call_1",
                "output": [["type": "input_text", "text": "Script completed\nWall time 0.3 seconds\nOutput:\n"]],
            ], at: "2026-11-24T05:52:41.000Z"),
        ], kind: .codex)
        XCTAssertEqual(batch.records.map(\.command), ["git status", #"rg "TODO" src"#])
        XCTAssertEqual(batch.records.map(\.call), ["call_1", "call_1#1"])
        XCTAssertEqual(batch.records.map(\.project), ["/work/voice", "/work/voice"])
        XCTAssertEqual(batch.records.map(\.session), ["c1", "c1"])
        XCTAssertEqual(batch.results.map(\.outcome), [.finished, .finished])
    }

    func testACodexShellCallWithAnExitCode() {
        let batch = read([
            codex("turn_context", ["cwd": "/work/api"]),
            codex("response_item", [
                "type": "function_call", "call_id": "c2", "name": "shell",
                "arguments": json(["command": ["bash", "-lc", "npm test"], "workdir": "/work/api/server"]),
            ]),
            codex("response_item", [
                "type": "function_call_output", "call_id": "c2",
                "output": json(["output": "1 failing", "metadata": ["exit_code": 1, "duration_seconds": 2.5]]),
            ]),
        ], kind: .codex)
        XCTAssertEqual(batch.records.first?.command, "npm test")
        XCTAssertEqual(batch.records.first?.cwd, "/work/api/server")
        XCTAssertEqual(batch.results.first?.outcome, .failed)
        XCTAssertEqual(batch.results.first?.exitCode, 1)
    }

    func testCodexPatchesAndWaitsAreNotCommands() {
        let batch = read([
            codex("response_item", [
                "type": "custom_tool_call", "call_id": "p", "name": "apply_patch",
                "input": "*** Begin Patch\n*** Update File: a.swift\n*** End Patch",
            ]),
            codex("response_item", [
                "type": "function_call", "call_id": "w", "name": "wait",
                "arguments": #"{"cell_id":"23","yield_time_ms":1000}"#,
            ]),
        ], kind: .codex)
        XCTAssertTrue(batch.records.isEmpty)
    }

    func testAnExecEndEventWinsOverTheOutputAfterIt() {
        let batch = read([
            codex("response_item", [
                "type": "function_call", "call_id": "x", "name": "exec_command",
                "arguments": #"{"cmd":"cargo test"}"#,
            ]),
            codex("event_msg", ["type": "exec_command_end", "call_id": "x", "exit_code": 101]),
            codex("response_item", ["type": "function_call_output", "call_id": "x", "output": "Script completed"]),
        ], kind: .codex)
        XCTAssertEqual(batch.results.count, 1)
        XCTAssertEqual(batch.results[0].outcome, .failed)
        XCTAssertEqual(batch.results[0].exitCode, 101)
    }

    func testCodexOutputsSayHowTheyEnded() {
        XCTAssertEqual(CodexCommands.outcome(of: "Process exited with code 0\nok").0, .succeeded)
        XCTAssertEqual(CodexCommands.outcome(of: "Exit code: 3\nWall time: 1s").1, 3)
        XCTAssertEqual(CodexCommands.outcome(of: "Script failed\nTypeError").0, .failed)
        XCTAssertEqual(CodexCommands.outcome(of: "Script completed").0, .finished)
        XCTAssertEqual(CodexCommands.line(from: ["/bin/zsh", "-lc", "ls -la"]), "ls -la")
        XCTAssertEqual(CodexCommands.line(from: ["git", "status"]), "git status")
    }

    // ─ Secrets ──────────────────────────────────────────────────────────────

    func testSecretsThatAnnounceThemselvesAreMasked() {
        let cases: [(String, String)] = [
            ("export OPENAI_API_KEY=sk-abcdefghijklmnopqrstuvwxyz123456 && node a.js",
             "export OPENAI_API_KEY=[REDACTED] && node a.js"),
            (#"curl -H "Authorization: Bearer abc.def.ghi-123456" https://x"#,
             #"curl -H "Authorization: Bearer [REDACTED]" https://x"#),
            ("docker run -e POSTGRES_PASSWORD=hunter22 postgres",
             "docker run -e POSTGRES_PASSWORD=[REDACTED] postgres"),
            ("GOAUTH='letmein' go get ./...", "GOAUTH='[REDACTED]' go get ./..."),
            ("git clone https://me:s3cr3tpass@github.com/x/y", "git clone https://me:[REDACTED]@github.com/x/y"),
            ("psql --password=opensesame -h db", "psql --password=[REDACTED] -h db"),
            ("gh auth login --with-token ghp_abcdefghijklmnopqrstuvwxyz0123456789", "gh auth login --with-token [REDACTED]"),
            ("curl -u admin:pa55word https://x", "curl -u admin:[REDACTED] https://x"),
            ("aws configure set aws_access_key_id AKIAABCDEFGHIJKLMNOP", "aws configure set aws_access_key_id [REDACTED]"),
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(CommandRedaction.redact(raw), expected, raw)
        }
    }

    func testThingsThatOnlyLookLikeSecretsAreLeftAlone() {
        let kept = [
            "curl -d '{\"max_tokens\":4000}' https://api",
            "TOKEN=$GITHUB_TOKEN gh pr list",
            "const token = await fetch(url)",
            "grep -rn password src/",
            "npm test -- --filter=auth",
            "swift build && swift test",
            "AUTH_ENABLED=true npm start",
        ]
        for command in kept {
            XCTAssertEqual(CommandRedaction.redact(command), command, command)
        }
    }

    func testAPrivateKeyIsMaskedWhole() {
        let raw = "cat > k.pem <<EOF\n-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\nBBBB\n-----END OPENSSH PRIVATE KEY-----\nEOF"
        XCTAssertEqual(CommandRedaction.redact(raw), "cat > k.pem <<EOF\n[REDACTED PRIVATE KEY]\nEOF")
    }

    func testALongCommandIsCapped() {
        let long = String(repeating: "x", count: CommandRecord.limit + 25)
        let kept = CommandRecord.capped(long)
        XCTAssertTrue(kept.hasPrefix(String(repeating: "x", count: CommandRecord.limit)))
        XCTAssertTrue(kept.hasSuffix("… [25 more characters]"))
        XCTAssertEqual(CommandRecord.capped("ls"), "ls")
    }

    // ─ Store ────────────────────────────────────────────────────────────────

    private func record(
        _ call: String,
        _ command: String,
        project: String = "/work/app",
        tool: Tool = .claudeCode,
        at seconds: TimeInterval,
        summary: String? = nil
    ) -> CommandRecord {
        CommandRecord(
            call: call, tool: tool, session: "s", project: project, cwd: project, branch: "main",
            started: Date(timeIntervalSince1970: seconds), command: command, summary: summary
        )
    }

    private func store() throws -> CommandStore {
        try XCTUnwrap(CommandStore(url: folder.appendingPathComponent("commands.sqlite")))
    }

    func testTheStoreKeepsEachCallOnceAndFindsTheNewestFirst() throws {
        let store = try store()
        let batch = CommandBatch(records: [
            record("a", "npm test", at: 100),
            record("b", "swift build", at: 200, summary: "Build the app"),
            record("c", "docker compose up", project: "/work/api", tool: .codex, at: 300),
        ])
        XCTAssertEqual(store.write(batch), 3)
        XCTAssertEqual(store.write(batch), 0, "a call already kept is not added twice")
        XCTAssertEqual(store.count(), 3)
        XCTAssertEqual(store.search(CommandQuery()).map(\.call), ["c", "b", "a"])
        XCTAssertEqual(store.search(CommandQuery(text: "BUILD")).map(\.call), ["b"])
        XCTAssertEqual(store.search(CommandQuery(text: "build app")).map(\.call), ["b"], "every word, in any field")
        XCTAssertEqual(store.search(CommandQuery(text: "api")).map(\.call), ["c"], "the project matches too")
        XCTAssertEqual(store.search(CommandQuery(project: "/work/app")).map(\.call), ["b", "a"])
        XCTAssertEqual(store.search(CommandQuery(tool: .codex)).map(\.call), ["c"])
        XCTAssertEqual(store.search(CommandQuery(since: Date(timeIntervalSince1970: 150))).map(\.call), ["c", "b"])
        XCTAssertEqual(store.search(CommandQuery(limit: 1)).map(\.call), ["c"])
        XCTAssertEqual(store.projects().map(\.path), ["/work/api", "/work/app"])
        XCTAssertEqual(store.projects().map(\.count), [1, 2])
        XCTAssertEqual(store.oldest(), Date(timeIntervalSince1970: 100))

        let attributes = try FileManager.default.attributesOfItem(atPath: store.url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testWildcardsInASearchAreTakenLiterally() throws {
        let store = try store()
        store.write(CommandBatch(records: [
            record("a", "echo 100%", at: 1),
            record("b", "echo 1000", at: 2),
            record("c", "ls my_file", at: 3),
            record("d", "ls myXfile", at: 4),
        ]))
        XCTAssertEqual(store.search(CommandQuery(text: "100%")).map(\.call), ["a"])
        XCTAssertEqual(store.search(CommandQuery(text: "my_file")).map(\.call), ["c"])
    }

    func testQuotedWordsAreSearchedAsOnePhrase() throws {
        let store = try store()
        store.write(CommandBatch(records: [
            record("a", "flutter run -d macos", at: 1),
            record("b", "flutter test && npm run lint", at: 2),
        ]))
        XCTAssertEqual(Set(store.search(CommandQuery(text: "flutter run")).map(\.call)), ["a", "b"])
        XCTAssertEqual(store.search(CommandQuery(text: "\"flutter run\"")).map(\.call), ["a"])
        XCTAssertEqual(CommandQuery(text: "  docker \"compose up\" -d ").terms, ["docker", "compose up", "-d"])
    }

    func testResultsArriveLater() throws {
        let store = try store()
        store.write(CommandBatch(records: [record("a", "make", at: 10), record("b", "make test", at: 20)]))
        store.write(CommandBatch(results: [
            CommandResult(call: "a", ended: Date(timeIntervalSince1970: 14), outcome: .succeeded, exitCode: 0),
            CommandResult(call: "b", ended: Date(timeIntervalSince1970: 21), outcome: .failed, exitCode: 2),
        ]))
        let found = store.search(CommandQuery())
        XCTAssertEqual(found.first?.outcome, .failed)
        XCTAssertEqual(found.first?.exitCode, 2)
        XCTAssertEqual(found.first?.outcomeLabel, "exit 2")
        XCTAssertEqual(found.last?.duration, 4)
        XCTAssertNil(found.last?.outcomeLabel)
        XCTAssertEqual(store.search(CommandQuery(failedOnly: true)).map(\.call), ["b"])
    }

    func testPrunedAndDeletedCommandsDoNotComeBack() throws {
        let store = try store()
        let old = CommandBatch(records: [record("a", "old", at: 100), record("b", "new", at: 500)])
        store.write(old)
        XCTAssertEqual(store.prune(before: Date(timeIntervalSince1970: 200)), 1)
        XCTAssertEqual(store.write(old), 0, "a file read again from its start brings nothing back")
        XCTAssertEqual(store.search(CommandQuery()).map(\.call), ["b"])

        store.setSource("/t.jsonl", size: 10, modified: Date(timeIntervalSince1970: 1), state: CommandSourceState(offset: 10))
        store.deleteAll(now: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(store.count(), 0)
        XCTAssertEqual(store.write(CommandBatch(records: [record("c", "before", at: 900)])), 0)
        XCTAssertEqual(store.write(CommandBatch(records: [record("d", "after", at: 1_100)])), 1)
        XCTAssertEqual(store.sources()["/t.jsonl"]?.state.offset, 10, "where each file was read up to is kept")
    }

    func testReadPositionsRoundTrip() throws {
        let store = try store()
        var state = CommandSourceState(offset: 42, session: "s", project: "/p", cwd: "/p/x")
        state.pending = ["t1": 1, "c#": 2]
        store.setSource("/a.jsonl", size: 50, modified: Date(timeIntervalSince1970: 7), state: state)
        store.setSource("/b.jsonl", size: 5, modified: Date(timeIntervalSince1970: 8), state: CommandSourceState())
        let sources = store.sources()
        XCTAssertEqual(sources["/a.jsonl"]?.state, state)
        XCTAssertEqual(sources["/a.jsonl"]?.size, 50)
        XCTAssertEqual(sources["/a.jsonl"]?.modified, Date(timeIntervalSince1970: 7))
        store.dropSources(notIn: ["/a.jsonl"])
        XCTAssertEqual(Set(store.sources().keys), ["/a.jsonl"])
    }

    // ─ Ingest ───────────────────────────────────────────────────────────────

    private func write(_ lines: [String], to url: URL, terminated: Bool = true) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + (terminated ? "\n" : "")).write(to: url, atomically: false, encoding: .utf8)
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    func testIngestReadsEachTranscriptOnceThenOnlyWhatIsNew() throws {
        let claude = folder.appendingPathComponent("claude")
        let codexRoot = folder.appendingPathComponent("codex")
        let main = claude.appendingPathComponent("-work-app/s1.jsonl")
        let sub = claude.appendingPathComponent("-work-app/s1/subagents/agent-1.jsonl")
        let rollout = codexRoot.appendingPathComponent("2026/11/24/rollout-x.jsonl")
        try write([claudeCall("t1", "npm test"), claudeResult("t1", "ok")], to: main)
        try write([claudeCall("t2", "rg TODO", sidechain: true)], to: sub)
        try write([
            codex("session_meta", ["id": "c1", "cwd": "/work/voice"]),
            codex("response_item", ["type": "function_call", "call_id": "k1", "arguments": #"{"cmd":"ls"}"#]),
        ], to: rollout)
        try write(["not a transcript"], to: claude.appendingPathComponent("-work-app/notes.txt"))

        let store = try store()
        let first = CommandIngest.run(store: store, claude: claude, codex: [codexRoot], zstd: nil)
        XCTAssertEqual(first.files, 3)
        XCTAssertEqual(first.read, 3)
        XCTAssertEqual(first.added, 3)
        XCTAssertEqual(Set(store.search(CommandQuery()).map(\.call)), ["t1", "t2", "k1"])
        XCTAssertEqual(store.search(CommandQuery(text: "rg")).first?.subagent, true)

        let again = CommandIngest.run(store: store, claude: claude, codex: [codexRoot], zstd: nil)
        XCTAssertEqual(again.read, 0, "nothing changed, nothing read")

        // A result for an earlier call, a new call, and half a line still
        // being written.
        let half = String(claudeCall("t4", "make").prefix(30))
        try append(claudeResult("t2", "Exit code 1", error: true) + "\n", to: sub)
        try append(claudeCall("t3", "swift build") + "\n" + half, to: main)
        let next = CommandIngest.run(store: store, claude: claude, codex: [codexRoot], zstd: nil)
        XCTAssertEqual(next.read, 2)
        XCTAssertEqual(next.added, 1)
        XCTAssertEqual(store.search(CommandQuery(text: "rg")).first?.outcome, .failed)

        // The rest of the line arrives.
        try append(String(claudeCall("t4", "make").dropFirst(30)) + "\n", to: main)
        CommandIngest.run(store: store, claude: claude, codex: [codexRoot], zstd: nil)
        XCTAssertEqual(store.count(), 5)
        XCTAssertEqual(store.search(CommandQuery(text: "make")).map(\.call), ["t4"])
    }

    func testAReplacedTranscriptIsReadAgainWithoutDoubling() throws {
        let claude = folder.appendingPathComponent("claude")
        let main = claude.appendingPathComponent("-work-app/s1.jsonl")
        try write([claudeCall("t1", "npm test"), claudeCall("t2", "npm run lint"), claudeCall("t3", "git status")], to: main)
        let store = try store()
        CommandIngest.run(store: store, claude: claude, codex: [], zstd: nil)
        try write([claudeCall("t1", "npm test"), claudeCall("t9", "ls")], to: main)
        let report = CommandIngest.run(store: store, claude: claude, codex: [], zstd: nil)
        XCTAssertEqual(report.added, 1)
        XCTAssertEqual(store.count(), 4)
    }

    func testAGoneTranscriptKeepsItsCommands() throws {
        let claude = folder.appendingPathComponent("claude")
        let main = claude.appendingPathComponent("-work-app/s1.jsonl")
        try write([claudeCall("t1", "npm test")], to: main)
        let store = try store()
        CommandIngest.run(store: store, claude: claude, codex: [], zstd: nil)
        try FileManager.default.removeItem(at: main)
        CommandIngest.run(store: store, claude: claude, codex: [], zstd: nil)
        XCTAssertEqual(store.count(), 1, "Claude Code deleting a transcript is why the history exists")
        XCTAssertTrue(store.sources().isEmpty)
    }

    func testChunksNeverSplitALine() throws {
        let url = folder.appendingPathComponent("lines.jsonl")
        let lines = ["short", String(repeating: "L", count: 100), "tail"]
        try write(lines, to: url)
        var seen: [String] = []
        var offsets: [UInt64] = []
        let end = CommandIngest.forEachChunk(of: url, from: 0, chunk: 16) { batch, next in
            seen += batch.map { String(decoding: $0, as: UTF8.self) }
            offsets.append(next)
        }
        XCTAssertEqual(seen, lines)
        XCTAssertEqual(end, UInt64(lines.joined(separator: "\n").utf8.count + 1))
        XCTAssertEqual(offsets.last, end)
        XCTAssertEqual(offsets, offsets.sorted())

        var rest: [String] = []
        _ = CommandIngest.forEachChunk(of: url, from: 6, chunk: 7) { batch, _ in
            rest += batch.map { String(decoding: $0, as: UTF8.self) }
        }
        XCTAssertEqual(rest, Array(lines.dropFirst()))
    }

    // ─ Showing it ───────────────────────────────────────────────────────────

    func testDaysAreHeadedTheWayAPersonSaysThem() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        let now = ISO8601DateFormatter().date(from: "2027-01-01T12:00:00+03:00")!
        let at: (String) -> CommandRecord = { iso in
            self.record(iso, "ls", at: ISO8601DateFormatter().date(from: iso)!.timeIntervalSince1970)
        }
        let days = CommandDay.sections(of: [
            at("2027-01-01T09:00:00+03:00"),
            at("2027-01-01T00:30:00+03:00"),
            at("2026-12-31T23:59:00+03:00"),
            at("2026-12-29T10:00:00+03:00"),
        ], now: now, calendar: calendar)
        XCTAssertEqual(days.map(\.title), ["TODAY", "YESTERDAY", "TUESDAY 29 DECEMBER 2026"])
        XCTAssertEqual(days.map(\.records.count), [2, 1, 1])
    }

    func testCommandLineOptions() {
        let options = CommandsCLI.options(from: [
            "Corral", "--commands", "--search", "docker", "--project", "heroshot",
            "--days", "7", "--failed", "--limit", "20", "--json",
        ])
        XCTAssertEqual(options, CommandsCLI.Options(
            search: "docker", project: "heroshot", days: 7, failed: true, limit: 20, json: true
        ))
        XCTAssertEqual(CommandsCLI.options(from: ["Corral", "--commands", "--search", "--json"]).search, nil)
        XCTAssertEqual(CommandsCLI.options(from: ["Corral", "--commands"]).limit, 50)

        XCTAssertEqual(CommandsCLI.oneLine("cat <<EOF\nbody\nEOF", limit: 50), "cat <<EOF …")
        XCTAssertEqual(CommandsCLI.oneLine("abcdefghij", limit: 5), "abcd…")

        let projects = [
            CommandProject(path: "/work/Heroshot", count: 3, last: Date()),
            CommandProject(path: "/other/heroshot", count: 1, last: Date()),
            CommandProject(path: "/work/api", count: 1, last: Date()),
        ]
        XCTAssertEqual(CommandsCLI.matchingProjects("heroshot", in: projects).count, 2)
        XCTAssertEqual(CommandsCLI.matchingProjects("/work/api", in: projects).map(\.name), ["api"])
    }
}
