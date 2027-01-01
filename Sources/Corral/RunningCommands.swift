import Foundation

/// A command an agent started that has not finished.
///
/// Every agent runs its commands the same way: it starts a shell and hands it
/// the command line. Claude Code's Bash tool does, Codex does, Cursor's agent
/// does. A shell whose parent is the agent is therefore one command, and
/// everything below that shell is what the command started: `flutter run` and
/// the Dart VM it launched, `npm start` and the server behind it.
///
/// Most commands are gone in seconds. The ones worth finding are the ones the
/// agent sent to the background and never stopped — a dev server, a
/// simulator build, a watcher — which keep a core busy, keep the Mac awake and
/// hold memory for days after the task they were for is over.
struct RunningCommand: Identifiable, Equatable {
    /// The process the agent started: almost always the shell that runs it.
    let process: AgentProcess
    /// That process and everything below it in the agent's group.
    let processes: [AgentProcess]
    /// The agent the command belongs to: the group's root.
    let agentPid: pid_t
    /// The command line as the agent wrote it.
    let script: String
    /// The part of it that is running, cut to fit a line.
    let summary: String

    var id: pid_t { process.pid }
    var startedAt: Date { process.startedAt }

    /// Stable for as long as the process lives. A pid on its own is not: the
    /// kernel hands numbers out again, and a notification about one command
    /// must never stop a different one.
    var key: String { "\(process.pid)@\(Int(process.startedAt.timeIntervalSince1970))" }

    var residentBytes: UInt64 { processes.reduce(0) { $0 + $1.residentBytes } }

    func age(asOf now: Date) -> TimeInterval { now.timeIntervalSince(startedAt) }
}

enum RunningCommands {

    /// A dev server or a compiler the agent starts within this long of starting
    /// itself is part of its own start-up: an MCP server launched through
    /// `npm exec`, a language server. A shell is never that, so it is exempt.
    static let startupGrace: TimeInterval = 60

    /// Younger than this, a command is one of the dozens an agent runs and
    /// finishes every few minutes. Listing them would make the details flicker
    /// on every refresh.
    static let visibleAfter: TimeInterval = 30

    /// The commands running in one group, oldest first.
    ///
    /// A command is a shell, dev server or build tool whose parent is an agent
    /// process: the group's root, or an agent inside it, such as the session
    /// a Claude Code background job runs in under its daemon. Nothing inside a
    /// brig sandbox is visible from the Mac, so a sandbox has none.
    static func find(in group: AgentGroup) -> [RunningCommand] {
        guard group.sandbox == nil else { return [] }
        var agents: [pid_t: AgentProcess] = [:]
        for process in group.all where process.role == .agent {
            agents[process.pid] = process
        }
        guard !agents.isEmpty else { return [] }

        var childrenOf: [pid_t: [AgentProcess]] = [:]
        for child in group.children { childrenOf[child.ppid, default: []].append(child) }

        return group.children
            .compactMap { process -> RunningCommand? in
                guard let parent = agents[process.ppid],
                      isCommand(process, startedBy: parent)
                else { return nil }
                let script = script(of: process)
                return RunningCommand(
                    process: process,
                    processes: [process] + descendants(of: process.pid, in: childrenOf),
                    agentPid: group.root.pid,
                    script: script,
                    summary: summary(of: script)
                )
            }
            .sorted { ($0.startedAt, $0.process.pid) < ($1.startedAt, $1.process.pid) }
    }

    static func isCommand(_ process: AgentProcess, startedBy parent: AgentProcess) -> Bool {
        switch process.role {
        case .shell:
            return true
        case .devServer, .tooling:
            return process.startedAt.timeIntervalSince(parent.startedAt) >= startupGrace
        default:
            // MCP servers, `caffeinate`, other agents, an app's helpers, and
            // anything unrecognised: none is a command the agent ran.
            return false
        }
    }

    private static func descendants(
        of pid: pid_t,
        in childrenOf: [pid_t: [AgentProcess]]
    ) -> [AgentProcess] {
        var found: [AgentProcess] = []
        var queue = childrenOf[pid] ?? []
        var seen = Set<pid_t>()
        while !queue.isEmpty {
            let next = queue.removeFirst()
            guard seen.insert(next.pid).inserted else { continue }
            found.append(next)
            queue.append(contentsOf: childrenOf[next.pid] ?? [])
        }
        return found
    }

    // ─ What the command is ──────────────────────────────────────────────────

    /// The command line a process was asked to run.
    ///
    /// For a shell that is the argument after `-c`. Claude Code wraps the
    /// command it was given in its own set-up (a snapshot of your shell, a
    /// guard around `rm`, a note of the directory it ends in) and passes the
    /// command itself to `eval` in single quotes, so that part is taken out.
    static func script(of process: AgentProcess) -> String {
        let args = process.arguments
        if process.role == .shell,
           let flag = args.dropFirst().firstIndex(where: isRunFlag),
           flag + 1 < args.count {
            let body = args[flag + 1]
            return evaluated(in: body) ?? body
        }
        let joined = args.joined(separator: " ")
        return joined.isEmpty ? process.comm : joined
    }

    /// `-c`, `-lc`, `-ic`, `-ilc`: a shell told to run the next argument.
    private static func isRunFlag(_ arg: String) -> Bool {
        arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.count <= 4 && arg.contains("c")
    }

    /// The single-quoted word after `eval '`, unquoted. Inside it a quote is
    /// written `'\''`. nil when there is no such word, or it never closes.
    static func evaluated(in body: String) -> String? {
        guard let start = body.range(of: "eval '") else { return nil }
        let chars = Array(body[start.upperBound...])
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "'" {
                if i + 3 < chars.count, chars[i + 1] == "\\", chars[i + 2] == "'", chars[i + 3] == "'" {
                    out.append("'")
                    i += 4
                    continue
                }
                return out
            }
            out.append(chars[i])
            i += 1
        }
        return nil
    }

    /// The part of a command line that is still running, in a few words.
    ///
    /// A command is usually a chain — go to the project, set a variable, boot
    /// the simulator, then run the thing — and the thing that runs for hours
    /// is the last link. So the set-up links are dropped, and so is a filter
    /// a pipe feeds (`| tail -20`), and the last link left is the answer, with
    /// its redirections taken off. `cd app && npm ci && npm start > log 2>&1`
    /// becomes `npm start`.
    static func summary(of script: String, limit: Int = 80) -> String {
        let links = segments(of: script).map(clean).filter { !$0.isEmpty }
        let meaningful = links.filter { !setupWords.contains(firstWord(of: $0)) }
        let pick = meaningful.last(where: { !filterWords.contains(firstWord(of: $0)) })
            ?? meaningful.last
            ?? links.last
            ?? script.trimmingCharacters(in: .whitespacesAndNewlines)
        return pick.count > limit ? String(pick.prefix(limit - 1)) + "…" : pick
    }

    /// Words that prepare for a command rather than being one.
    private static let setupWords: Set<String> = [
        "cd", "pushd", "popd", "export", "unset", "source", ".", "set", "setopt",
        "shopt", "trap", "ulimit", "umask", "alias", "local", "declare", "typeset",
        "echo", "printf", "true", "false", ":", "wait",
    ]

    /// Commands that, after a pipe, only trim what the real one prints.
    private static let filterWords: Set<String> = [
        "tail", "head", "grep", "egrep", "rg", "tee", "cat", "wc", "sort", "uniq",
        "cut", "awk", "sed", "tr", "jq", "less", "more", "xargs",
    ]

    /// Words that only change how the next word runs.
    private static let prefixWords: Set<String> = [
        "nohup", "exec", "time", "command", "builtin", "nice", "caffeinate",
    ]

    /// Split on the shell's separators — newlines, `;`, `&&`, `||`, `|` and a
    /// trailing `&` — leaving quoted text alone. `2>&1` and `>|` are
    /// redirections, not separators.
    static func segments(of script: String) -> [String] {
        let chars = Array(script)
        var parts: [String] = []
        var current = ""
        var quote: Character?
        var i = 0

        func flush() {
            parts.append(current)
            current = ""
        }

        while i < chars.count {
            let c = chars[i]
            if let open = quote {
                current.append(c)
                if c == open {
                    quote = nil
                } else if c == "\\", open == "\"", i + 1 < chars.count {
                    current.append(chars[i + 1])
                    i += 1
                }
                i += 1
                continue
            }
            let previous: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            switch c {
            case "'", "\"":
                quote = c
                current.append(c)
            case "\\":
                current.append(c)
                if let next {
                    current.append(next)
                    i += 1
                }
            case "\n", ";":
                flush()
            case "&":
                if next == "&" {
                    flush()
                    i += 1
                } else if previous == ">" || previous == "<" || next == ">" {
                    current.append(c)
                } else {
                    flush()
                }
            case "|":
                if previous == ">" {
                    current.append(c)
                } else {
                    flush()
                    if next == "|" || next == "&" { i += 1 }
                }
            default:
                current.append(c)
            }
            i += 1
        }
        flush()
        return parts
    }

    /// One link of the chain, tidied: brackets around it, leading variable
    /// assignments and prefixes like `nohup` off the front, and everything
    /// from the first redirection on cut from the back.
    private static func clean(_ segment: String) -> String {
        var words = self.words(of: segment)
        // A subshell or group around the chain leaves its brackets on the
        // first and last links, alone or glued on: `(cd web && pnpm dev)`.
        // Only an unmatched one is taken, so `${HOME}` and `$(pwd)` stay.
        while let first = words.first, first == "!" || unmatchedOpening(first) {
            let rest = first == "!" ? "" : String(first.dropFirst())
            if rest.isEmpty { words.removeFirst() } else { words[0] = rest }
        }
        while let last = words.last, unmatchedClosing(last) {
            let rest = String(last.dropLast())
            if rest.isEmpty { words.removeLast() } else { words[words.count - 1] = rest }
        }
        while let first = words.first, isAssignment(first) || prefixWords.contains(first) {
            words.removeFirst()
        }
        if let redirect = words.firstIndex(where: isRedirection) {
            words = Array(words[..<redirect])
        }
        return words.joined(separator: " ")
    }

    /// Whitespace-separated words, with quoted text kept whole and its quotes
    /// kept, so the summary shows what was typed.
    private static func words(of segment: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        for c in segment {
            if let open = quote {
                current.append(c)
                if c == open { quote = nil }
            } else if c == "'" || c == "\"" {
                quote = c
                current.append(c)
            } else if c.isWhitespace {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    private static func unmatchedOpening(_ word: String) -> Bool {
        guard let first = word.first, first == "(" || first == "{" else { return false }
        let close: Character = first == "(" ? ")" : "}"
        return word.filter { $0 == first }.count > word.filter { $0 == close }.count
    }

    private static func unmatchedClosing(_ word: String) -> Bool {
        guard let last = word.last, last == ")" || last == "}" else { return false }
        let open: Character = last == ")" ? "(" : "{"
        return word.filter { $0 == last }.count > word.filter { $0 == open }.count
    }

    private static func firstWord(of link: String) -> String {
        link.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
    }

    /// `NAME=value`, which on its own sets a variable for the command after it.
    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        let name = word[..<equals]
        guard let first = name.first, first == "_" || first.isLetter else { return false }
        return name.allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }

    /// `>`, `>>`, `2>`, `2>&1`, `&>`, `<`, `>|`, and the same glued to a path.
    private static func isRedirection(_ word: String) -> Bool {
        let body = word.drop(while: { $0.isNumber })
        return body.hasPrefix(">") || body.hasPrefix("<") || word.hasPrefix("&>")
    }
}

// ─ When to say so ───────────────────────────────────────────────────────────

/// When a command has been running long enough to tell someone, and what to
/// tell them. Kept apart from the notifications themselves so the rules can be
/// tested without a notification centre.
enum LongCommandAlerts {

    /// The ages the setting offers, in seconds. Nought turns the alerts off.
    static let choices: [TimeInterval] = [3_600, 3 * 3_600, 6 * 3_600, 12 * 3_600]
    static let defaultThreshold: TimeInterval = 3 * 3_600

    /// How many times a command's age has doubled since it passed the
    /// threshold: 0 from the threshold, 1 from twice it, 2 from four times.
    /// nil before the threshold, or with the alerts off.
    ///
    /// A ladder rather than a fixed repeat, so a forgotten command is
    /// mentioned at three hours, six, twelve, a day, two days — often while
    /// it is news, and less often the longer you have chosen to keep it.
    static func step(age: TimeInterval, threshold: TimeInterval) -> Int? {
        guard threshold > 0, age >= threshold else { return nil }
        return max(0, Int((log2(age / threshold)).rounded(.down)))
    }

    /// Which commands have reached a step they have not been mentioned at, and
    /// the record of what has been mentioned, cut down to the commands still
    /// running.
    ///
    /// A command that is already days old the first time it is seen is
    /// mentioned once, at the step it has reached, not once for every step it
    /// passed while no one was looking.
    static func plan(
        commands: [RunningCommand],
        told: [String: Int],
        threshold: TimeInterval,
        now: Date
    ) -> (due: [RunningCommand], told: [String: Int]) {
        var kept: [String: Int] = [:]
        var due: [RunningCommand] = []
        for command in commands {
            let previous = told[command.key]
            if let previous { kept[command.key] = previous }
            guard let step = step(age: command.age(asOf: now), threshold: threshold) else { continue }
            if previous.map({ step > $0 }) ?? true {
                due.append(command)
                kept[command.key] = step
            }
        }
        return (due, kept)
    }

    struct Content: Equatable {
        let title: String
        let subtitle: String
        let body: String
    }

    /// One command's notification: how long, where, and what it costs now.
    static func content(
        for command: RunningCommand,
        agent: AgentProcess,
        cpuLoad: Double,
        now: Date
    ) -> Content {
        let place = agent.projectName ?? agent.displayPath ?? "an agent"
        return Content(
            title: "Running for \(spoken(command.age(asOf: now))): \(command.summary)",
            subtitle: "\(agent.tool.displayName) in \(place)",
            body: "\(cost(cpuLoad: cpuLoad, bytes: command.residentBytes)). "
                + "The agent started it and has not stopped it."
        )
    }

    /// Several at once, as one notification: a first launch on a Mac with a
    /// week of forgotten servers should not be a week of banners.
    static func content(
        for commands: [(command: RunningCommand, agent: AgentProcess)],
        now: Date,
        shown: Int = 3
    ) -> Content {
        let lines = commands.prefix(shown).map { item in
            let place = item.agent.projectName ?? item.agent.tool.displayName
            return "\(place): \(item.command.summary) · \(spoken(item.command.age(asOf: now)))"
        }
        let more = commands.count - shown
        return Content(
            title: "\(commands.count) commands agents started are still running",
            subtitle: "",
            body: (lines + (more > 0 ? ["and \(more) more"] : [])).joined(separator: "\n")
        )
    }

    /// "Using 34% CPU and 1.2 GB", or for a command doing nothing, what it
    /// holds on to while it waits.
    static func cost(cpuLoad: Double, bytes: UInt64) -> String {
        cpuLoad >= 0.01
            ? String(format: "Using %.0f%% CPU and ", cpuLoad * 100) + bytes.byteString
            : "Idle, holding \(bytes.byteString)"
    }

    /// The same, to go in the middle of a line: "idle, holding 4.9 MB".
    static func inlineCost(cpuLoad: Double, bytes: UInt64) -> String {
        let text = cost(cpuLoad: cpuLoad, bytes: bytes)
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    /// An age in the words someone would say it: "40 minutes", "5 hours",
    /// "3 days". Whole units, rounded down — "3 hours" for 3 h 50 m is still
    /// true, "4 hours" would not be.
    static func spoken(_ interval: TimeInterval) -> String {
        let seconds = max(0, interval)
        if seconds < 3_600 {
            let minutes = max(1, Int(seconds / 60))
            return "\(minutes) minute\(minutes == 1 ? "" : "s")"
        }
        if seconds < 48 * 3_600 {
            let hours = Int(seconds / 3_600)
            return "\(hours) hour\(hours == 1 ? "" : "s")"
        }
        return "\(Int(seconds / 86_400)) days"
    }
}
