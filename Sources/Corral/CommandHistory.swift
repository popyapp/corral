import Foundation

// ─ What is kept ─────────────────────────────────────────────────────────────

/// One command an agent ran, as Corral keeps it.
///
/// Only the command and where and when it ran: not the prompt that led to it,
/// not its output. The agents write every command to their transcripts, but a
/// transcript is not something anyone can search, and Claude Code deletes its
/// own after thirty days. This is the part worth keeping for longer, and the
/// smallest part that answers "what was that command the agent ran".
struct CommandRecord: Equatable, Identifiable {

    enum Outcome: Int, CaseIterable {
        /// No result yet: still running, or the session ended first.
        case unknown = 0
        case succeeded = 1
        /// Ran, and exited non-zero or timed out.
        case failed = 2
        /// Ran, and was stopped by the person.
        case interrupted = 3
        /// Never ran: declined, denied by a permission rule or a hook.
        case notRun = 4
        /// Sent to the background; how it ended is not in the transcript.
        case background = 5
        /// Ended, without an exit status the transcript records.
        case finished = 6
    }

    /// How the list and the command line say it. Nil for a command that
    /// simply worked, which is most of them and needs no mark.
    var outcomeLabel: String? {
        switch outcome {
        case .succeeded, .finished: return nil
        case .failed: return exitCode.map { "exit \($0)" } ?? "failed"
        case .interrupted: return "interrupted"
        case .notRun: return "not run"
        case .background: return "background"
        case .unknown: return "no result"
        }
    }

    /// The outcome as a word, for JSON.
    var outcomeName: String {
        switch outcome {
        case .unknown: return "unknown"
        case .succeeded: return "succeeded"
        case .failed: return "failed"
        case .interrupted: return "interrupted"
        case .notRun: return "not_run"
        case .background: return "background"
        case .finished: return "finished"
        }
    }

    /// The tool's own id for the call. Unique across every session.
    var call: String
    var tool: Tool
    var session: String?
    /// Run by a subagent rather than the session itself.
    var subagent = false
    /// Where the session started: the project, as the rest of Corral names it.
    var project: String?
    /// Where this command ran, which a `cd` earlier in the session can move.
    var cwd: String?
    var branch: String?
    var started: Date
    var ended: Date?
    /// Redacted and capped; see `CommandRedaction`.
    var command: String
    /// The agent's one-line account of it, when it gives one.
    var summary: String?
    var outcome: Outcome = .unknown
    var exitCode: Int?

    var id: String { call }

    var duration: TimeInterval? {
        guard let ended, outcome != .background else { return nil }
        return max(0, ended.timeIntervalSince(started))
    }

    /// The last folder of the project's path.
    var projectName: String {
        guard let path = project ?? cwd, !path.isEmpty else { return "—" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    /// The longest command kept, in characters. A heredoc that writes a file
    /// can run to tens of kilobytes, almost all of it the file.
    static let limit = 8_000

    static func capped(_ command: String) -> String {
        guard command.count > limit else { return command }
        let kept = command.prefix(limit)
        return "\(kept)… [\(command.count - limit) more characters]"
    }
}

/// How a call came back, once its result arrives. It may be in a later read of
/// the file than the call itself.
struct CommandResult: Equatable {
    var call: String
    var ended: Date?
    var outcome: CommandRecord.Outcome
    var exitCode: Int?
}

/// What a read found.
struct CommandBatch: Equatable {
    var records: [CommandRecord] = []
    var results: [CommandResult] = []

    var isEmpty: Bool { records.isEmpty && results.isEmpty }
}

/// What a reader needs to remember about a file between one read and the next.
struct CommandSourceState: Codable, Equatable {
    var offset: UInt64 = 0
    var session: String?
    var project: String?
    var cwd: String?
    /// Calls seen without a result yet, with how many commands each one ran.
    var pending: [String: Int] = [:]
}

// ─ Claude Code ──────────────────────────────────────────────────────────────

/// The Bash calls in a Claude Code transcript and what came of them.
///
/// `~/.claude/projects/<project>/<session>.jsonl`, and each subagent's under
/// `<session>/subagents/`. A call is an assistant record's `tool_use` block
/// named `Bash`; its result is a `tool_result` in a later user record, with
/// `toolUseResult` beside it saying whether it was interrupted or sent to the
/// background.
enum ClaudeCommands {

    /// Most lines are neither a Bash call nor a tool result, and deciding on
    /// bytes skips the JSON parser for them.
    private static let bashMarker = Data(#""name":"Bash""#.utf8)
    private static let resultMarker = Data(#""tool_result""#.utf8)

    static func wants(_ line: Data, state: CommandSourceState) -> Bool {
        if line.range(of: bashMarker) != nil { return true }
        return !state.pending.isEmpty && line.range(of: resultMarker) != nil
    }

    static func absorb(
        _ record: [String: Any],
        into batch: inout CommandBatch,
        state: inout CommandSourceState,
        subagent: Bool
    ) {
        let kind = record["type"] as? String
        guard kind == "user" || kind == "assistant",
              let message = record["message"] as? [String: Any],
              let blocks = message["content"] as? [[String: Any]]
        else { return }
        let at = ClaudeSessionActivityReader.timestamp(record["timestamp"])
        let cwd = record["cwd"] as? String
        if state.project == nil, let cwd { state.project = cwd }
        if state.session == nil { state.session = record["sessionId"] as? String }

        if kind == "assistant" {
            for block in blocks where block["type"] as? String == "tool_use"
                && block["name"] as? String == "Bash" {
                guard let id = block["id"] as? String,
                      let input = block["input"] as? [String: Any],
                      let command = input["command"] as? String,
                      let at
                else { continue }
                let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let description = (input["description"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                batch.records.append(CommandRecord(
                    call: id,
                    tool: .claudeCode,
                    session: record["sessionId"] as? String ?? state.session,
                    subagent: subagent || record["isSidechain"] as? Bool == true,
                    project: state.project ?? cwd,
                    cwd: cwd,
                    branch: (record["gitBranch"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                    started: at,
                    command: CommandRecord.capped(CommandRedaction.redact(trimmed)),
                    summary: description.flatMap { $0.isEmpty ? nil : CommandRedaction.redact($0) }
                ))
                state.pending[id] = 1
            }
            return
        }

        let extra = record["toolUseResult"] as? [String: Any]
        for block in blocks where block["type"] as? String == "tool_result" {
            guard let id = block["tool_use_id"] as? String, state.pending[id] != nil else { continue }
            state.pending[id] = nil
            let text = ClaudeTranscript.text(of: block["content"])
            let (outcome, code) = outcome(
                text: text,
                isError: block["is_error"] as? Bool == true,
                extra: extra
            )
            batch.results.append(CommandResult(call: id, ended: at, outcome: outcome, exitCode: code))
        }
    }

    private static let exitCode = try? NSRegularExpression(pattern: #"\AExit code (-?\d+)"#)

    /// Claude Code reports a non-zero exit as an error whose text starts
    /// `Exit code N`. Every other error is a call that never ran: turned down
    /// by the person, a permission rule, a hook or the auto-mode classifier.
    static func outcome(
        text: String,
        isError: Bool,
        extra: [String: Any]?
    ) -> (CommandRecord.Outcome, Int?) {
        if extra?["interrupted"] as? Bool == true { return (.interrupted, nil) }
        if extra?["backgroundTaskId"] != nil { return (.background, nil) }
        guard isError else { return (.succeeded, 0) }
        let head = String(text.prefix(200))
        if let rx = exitCode, let code = InsightPatterns.capture(rx, head).flatMap({ Int($0) }) {
            return (.failed, code)
        }
        if head.hasPrefix("Command timed out") { return (.failed, nil) }
        if head.hasPrefix("[Request interrupted") { return (.interrupted, nil) }
        return (.notRun, nil)
    }
}

// ─ Codex ────────────────────────────────────────────────────────────────────

/// The commands in a Codex rollout and what came of them.
///
/// Codex has named commands three ways: JSON arguments with `cmd` or
/// `command`, a local shell action with an argv, and — in its newest form — a
/// small script that calls `tools.exec_command({"cmd": …})`, possibly more than
/// once. Results come back as the call's output, whose exit status is in its
/// metadata, in a line of its text, or not there at all.
enum CodexCommands {

    private static let scriptCommand = try? NSRegularExpression(
        pattern: #"exec_command\(\s*\{\s*"?cmd"?\s*:\s*"((?:[^"\\]|\\.)*)""#
    )
    private static let patchFile = try? NSRegularExpression(pattern: #"\*\*\* (?:Add|Update|Delete) File: "#)
    private static let exitLine = try? NSRegularExpression(
        pattern: #"(?i)(?:exit code:?|process exited with code|exited with code)\s*(-?\d+)"#
    )

    /// Every command line a call ran, in order, and the folder it named.
    static func commands(in body: String, payload: [String: Any]) -> (lines: [String], workdir: String?) {
        if body.hasPrefix("{"),
           let args = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] {
            let workdir = args["workdir"] as? String
            if let cmd = args["cmd"] as? String { return ([cmd], workdir) }
            if let cmd = args["command"] as? String { return ([cmd], workdir) }
            if let argv = args["command"] as? [String] { return ([line(from: argv)], workdir) }
            return ([], workdir)
        }
        if let action = payload["action"] as? [String: Any], let argv = action["command"] as? [String] {
            return ([line(from: argv)], action["working_directory"] as? String)
        }
        guard let rx = scriptCommand else { return ([], nil) }
        let range = NSRange(body.startIndex..., in: body)
        let lines = rx.matches(in: body, range: range).compactMap { match -> String? in
            guard let r = Range(match.range(at: 1), in: body) else { return nil }
            return unescape(String(body[r]))
        }
        return (lines, nil)
    }

    /// `["bash", "-lc", "npm test"]` is the command `npm test`; anything else
    /// is its words joined.
    static func line(from argv: [String]) -> String {
        let shells: Set<String> = ["bash", "zsh", "sh", "/bin/bash", "/bin/zsh", "/bin/sh"]
        if argv.count >= 3, shells.contains(argv[0]), argv[1].hasPrefix("-"), argv[1].contains("c") {
            return argv[2]
        }
        return argv.joined(separator: " ")
    }

    /// The string a JSON literal inside a script stands for.
    static func unescape(_ literal: String) -> String {
        if let data = "\"\(literal)\"".data(using: .utf8),
           let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String {
            return value
        }
        return literal.replacingOccurrences(of: "\\\"", with: "\"")
    }

    static func absorb(
        _ record: [String: Any],
        into batch: inout CommandBatch,
        state: inout CommandSourceState
    ) {
        let at = ClaudeSessionActivityReader.timestamp(record["timestamp"])
        let payload = record["payload"] as? [String: Any] ?? [:]

        switch record["type"] as? String {
        case "session_meta":
            state.session = (payload["id"] ?? payload["session_id"]) as? String ?? state.session
            if let cwd = payload["cwd"] as? String {
                if state.project == nil { state.project = cwd }
                state.cwd = cwd
            }
            return
        case "turn_context":
            if let cwd = payload["cwd"] as? String {
                if state.project == nil { state.project = cwd }
                state.cwd = cwd
            }
            return
        case "event_msg":
            // Older rollouts say how each command ended, exit code and all.
            guard payload["type"] as? String == "exec_command_end",
                  let call = payload["call_id"] as? String,
                  let count = state.pending[call]
            else { return }
            state.pending[call] = nil
            let code = JSONNumber.int(payload["exit_code"])
            let outcome: CommandRecord.Outcome = code.map { $0 == 0 ? .succeeded : .failed } ?? .finished
            for id in ids(call, count: count) {
                batch.results.append(CommandResult(call: id, ended: at, outcome: outcome, exitCode: code))
            }
            return
        case "response_item":
            break
        default:
            return
        }

        switch payload["type"] as? String {
        case "function_call", "custom_tool_call", "local_shell_call":
            guard let call = payload["call_id"] as? String ?? payload["id"] as? String, let at else { return }
            let body = (payload["arguments"] ?? payload["input"]) as? String ?? ""
            if let rx = patchFile, InsightPatterns.matches(rx, body) { return }
            let (lines, workdir) = commands(in: body, payload: payload)
            let kept = lines
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !kept.isEmpty else { return }
            for (id, line) in zip(ids(call, count: kept.count), kept) {
                batch.records.append(CommandRecord(
                    call: id,
                    tool: .codex,
                    session: state.session,
                    project: state.project ?? workdir ?? state.cwd,
                    cwd: workdir ?? state.cwd,
                    started: at,
                    command: CommandRecord.capped(CommandRedaction.redact(line))
                ))
            }
            state.pending[call] = kept.count

        case "function_call_output", "custom_tool_call_output", "local_shell_call_output":
            guard let call = payload["call_id"] as? String, let count = state.pending[call] else { return }
            state.pending[call] = nil
            let text: String
            if let output = payload["output"] as? String {
                text = output
            } else {
                text = ClaudeTranscript.text(of: payload["output"])
            }
            let (outcome, code) = outcome(of: text)
            for id in ids(call, count: count) {
                batch.results.append(CommandResult(call: id, ended: at, outcome: outcome, exitCode: code))
            }

        default:
            break
        }
    }

    /// One id per command: the call's own for the first, numbered after it for
    /// the rest of a script that ran several.
    static func ids(_ call: String, count: Int) -> [String] {
        (0..<max(1, count)).map { $0 == 0 ? call : "\(call)#\($0)" }
    }

    /// An exit status from the output's metadata or its text; a script that
    /// threw is a failure; anything else ended without saying how.
    static func outcome(of output: String) -> (CommandRecord.Outcome, Int?) {
        let head = String(output.prefix(4_000))
        if head.hasPrefix("{"),
           let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
           let meta = json["metadata"] as? [String: Any],
           let code = JSONNumber.int(meta["exit_code"]) {
            return (code == 0 ? .succeeded : .failed, code)
        }
        if let rx = exitLine, let code = InsightPatterns.capture(rx, head).flatMap({ Int($0) }) {
            return (code == 0 ? .succeeded : .failed, code)
        }
        if head.hasPrefix("Script failed") { return (.failed, nil) }
        return (.finished, nil)
    }
}

// ─ Secrets ──────────────────────────────────────────────────────────────────

/// Masks what looks like a credential before a command is kept.
///
/// A command is the one place an agent writes a token in the clear —
/// `curl -H "Authorization: Bearer …"`, `export OPENAI_API_KEY=…`. The
/// transcript already holds it, but only for as long as the tool keeps the
/// transcript; a history kept for a year should not. This recognises the
/// shapes that announce themselves — a named variable or flag, an
/// `Authorization` header, a password in a URL, the prefixes the big providers
/// put on their keys — and replaces the value. A bare secret with no name and
/// no prefix looks like any other string and goes through; the README says so.
enum CommandRedaction {

    static let mask = "[REDACTED]"

    private static func rx(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern)
    }

    /// Keys whose shape gives them away, replaced whole.
    private static let shapes: [NSRegularExpression] = [
        #"\bsk-(?:ant-|proj-)?[A-Za-z0-9_\-]{20,}"#,
        #"\b(?:sk|rk|pk)_(?:live|test)_[A-Za-z0-9]{16,}"#,
        #"\bgh[pousr]_[A-Za-z0-9]{20,}"#,
        #"\bgithub_pat_[A-Za-z0-9_]{20,}"#,
        #"\bglpat-[A-Za-z0-9_\-]{20,}"#,
        #"\bxox[abposr]-[A-Za-z0-9\-]{10,}"#,
        #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,
        #"\bAIza[0-9A-Za-z_\-]{35}"#,
        #"\bnpm_[A-Za-z0-9]{36}\b"#,
        #"\bpypi-[A-Za-z0-9_\-]{50,}"#,
        #"\bhf_[A-Za-z0-9]{30,}"#,
        #"\beyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#,
    ].compactMap(rx)

    private static let privateKey = rx(
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)"#
    )

    /// A value introduced by a name, a flag or a header: the first group is
    /// kept, the second replaced.
    private static let introduced: [NSRegularExpression] = [
        // Authorization: Bearer xyz, Authorization: Basic xyz
        #"(?i)(authorization\s*:\s*(?:bearer|basic|token|bot)?\s*)([^\s"'\\]+)"#,
        #"(?i)(\b(?:x-api-key|api-key|x-auth-token|x-access-token|private-token)\s*:\s*)([^\s"'\\]+)"#,
        #"(?i)(\bbearer\s+)([A-Za-z0-9._~+/=\-]{8,})"#,
        // scheme://user:password@host
        #"(?i)(\b[a-z][a-z0-9+.\-]*://[^\s:/@"']+:)([^\s@/"']+)(?=@)"#,
        // curl -u user:password
        #"((?:^|\s)(?:-u|--user)\s+[^\s:"']+:)([^\s"']+)"#,
        // NAME=value, the shell's way, where the name says what the value is.
        // With no space around the `=`: `token = fetch(…)` in a script is code.
        #"(?i)(\b[A-Z0-9_.\-]*(?:TOKEN|SECRET|PASSWORD|PASSWD|PASSPHRASE|API_?KEY|APIKEY|ACCESS_?KEY|PRIVATE_?KEY|CREDENTIALS?|AUTH)[A-Z0-9_]*=)("[^"]*"|'[^']*'|[^\s;&|)'"]+)"#,
        // --token value, --password=value
        #"(?i)((?:^|\s)--?(?:password|passwd|pass|token|secret|api-?key|access-?token|auth-?token|client-?secret)(?:=|\s+))("[^"]*"|'[^']*'|[^\s;&|)]+)"#,
    ].compactMap(rx)

    static func redact(_ text: String) -> String {
        var out = text
        if let key = privateKey {
            out = key.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "[REDACTED PRIVATE KEY]"
            )
        }
        for shape in shapes {
            out = shape.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: mask
            )
        }
        for pattern in introduced {
            out = replaceValues(pattern, in: out)
        }
        return out
    }

    /// Replaces each match's second group, unless it is not a secret after all:
    /// a variable (`$TOKEN`), a placeholder, a small number (`max_tokens=4000`)
    /// or something already masked.
    private static func replaceValues(_ pattern: NSRegularExpression, in text: String) -> String {
        let ns = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var out = text as NSString
        for match in matches.reversed() {
            let valueRange = match.range(at: 2)
            guard valueRange.location != NSNotFound else { continue }
            let value = ns.substring(with: valueRange)
            guard isSecret(value) else { continue }
            let quote = value.first.flatMap { $0 == "\"" || $0 == "'" ? String($0) : nil } ?? ""
            out = out.replacingCharacters(in: valueRange, with: quote + mask + quote) as NSString
        }
        return out as String
    }

    static func isSecret(_ raw: String) -> Bool {
        var value = raw
        if let first = value.first, first == "\"" || first == "'" {
            value = String(value.dropFirst().dropLast())
        }
        if value.isEmpty || value.contains(mask) { return false }
        if value.hasPrefix("$") || value.hasPrefix("<") || value.hasPrefix("{{") || value.hasPrefix("%") {
            return false
        }
        if value.allSatisfy(\.isNumber) && value.count < 8 { return false }
        let lowered = value.lowercased()
        if ["true", "false", "null", "none", "yes", "no", "xxx", "***", "..."].contains(lowered) { return false }
        return true
    }
}
