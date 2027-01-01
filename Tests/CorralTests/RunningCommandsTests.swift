import XCTest
@testable import Corral

/// Finding the commands an agent left running, naming them, and deciding when
/// to say so.
final class RunningCommandsTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func process(
        _ pid: pid_t,
        parent: pid_t,
        role: ProcessRole,
        args: [String] = [],
        comm: String = "zsh",
        startedAgo: TimeInterval,
        memory: UInt64 = 1_000_000
    ) -> AgentProcess {
        AgentProcess(
            pid: pid,
            ppid: parent,
            tool: .claudeCode,
            role: role,
            comm: comm,
            executablePath: nil,
            arguments: args,
            workingDirectory: "/code/storefront",
            residentBytes: memory,
            cpuSeconds: 0,
            startedAt: now.addingTimeInterval(-startedAgo),
            version: nil,
            tty: nil,
            lastTerminalActivity: nil
        )
    }

    private func agent(_ pid: pid_t = 100, startedAgo: TimeInterval = 10 * 86_400) -> AgentProcess {
        process(pid, parent: 1, role: .agent, args: ["claude"], comm: "2.1.358", startedAgo: startedAgo)
    }

    /// What Claude Code's Bash tool hands the shell: its own set-up, then the
    /// command in single quotes after `eval`.
    private func claudeShell(_ command: String) -> [String] {
        let quoted = command.replacingOccurrences(of: "'", with: "'\\''")
        return [
            "/bin/zsh", "-c",
            "source /Users/x/.claude/shell-snapshots/snapshot-zsh-abc.sh 2>/dev/null || true && "
                + "\\builtin setopt NO_EXTENDED_GLOB 2>/dev/null || true && "
                + "eval '\(quoted)' < /dev/null && pwd -P >| /tmp/claude-8fe6-cwd",
        ]
    }

    // ─ Finding them ─────────────────────────────────────────────────────────

    func testAShellTheAgentStartedIsACommandWithEverythingUnderIt() {
        let root = agent()
        let shell = process(200, parent: 100, role: .shell,
                            args: claudeShell("cd /code/app && flutter run -d booted"),
                            startedAgo: 4 * 86_400, memory: 2_000_000)
        let dart = process(201, parent: 200, role: .child, comm: "dart", startedAgo: 4 * 86_400, memory: 300_000_000)
        let vm = process(202, parent: 201, role: .child, comm: "dartvm", startedAgo: 4 * 86_400, memory: 500_000_000)
        let group = AgentGroup(root: root, children: [shell, dart, vm])

        let commands = RunningCommands.find(in: group)
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(commands[0].process.pid, 200)
        XCTAssertEqual(Set(commands[0].processes.map(\.pid)), [200, 201, 202])
        XCTAssertEqual(commands[0].residentBytes, 802_000_000)
        XCTAssertEqual(commands[0].agentPid, 100)
        XCTAssertEqual(commands[0].script, "cd /code/app && flutter run -d booted")
        XCTAssertEqual(commands[0].summary, "flutter run -d booted")
    }

    /// The things that live as long as the agent and are its own: none of
    /// them is a command anyone ran.
    func testServersAndHelpersTheAgentKeepsAreNotCommands() {
        let root = agent()
        let children = [
            process(300, parent: 100, role: .mcpServer, args: ["node", "agentpack", "mcp"], startedAgo: 10 * 86_400),
            process(301, parent: 100, role: .powerAssertion, args: ["caffeinate", "-i"], startedAgo: 60),
            process(302, parent: 100, role: .child, args: ["npm", "exec", "@isteam/mcp"], startedAgo: 10 * 86_400),
            process(303, parent: 100, role: .helper, startedAgo: 10 * 86_400),
            process(304, parent: 100, role: .agent, args: ["claude", "-p"], startedAgo: 3_600),
        ]
        XCTAssertTrue(RunningCommands.find(in: AgentGroup(root: root, children: children)).isEmpty)
    }

    /// A dev server or build tool started with the agent is its start-up; one
    /// started later is something it ran.
    func testADevServerCountsOnlyWhenStartedAfterTheAgent() {
        let root = agent(startedAgo: 86_400)
        let atStart = process(400, parent: 100, role: .tooling, args: ["npm", "exec", "x"], startedAgo: 86_400 - 5)
        let later = process(401, parent: 100, role: .devServer, args: ["node", "node_modules/.bin/vite"], startedAgo: 7_200)
        let commands = RunningCommands.find(in: AgentGroup(root: root, children: [atStart, later]))
        XCTAssertEqual(commands.map(\.process.pid), [401])
        XCTAssertEqual(commands[0].summary, "node node_modules/.bin/vite")
    }

    /// A shell a command opened is part of that command, not a second one.
    func testAShellInsideACommandIsNotAnotherCommand() {
        let root = agent()
        let outer = process(500, parent: 100, role: .shell, args: claudeShell("npm start"), startedAgo: 9_000)
        let npm = process(501, parent: 500, role: .tooling, args: ["npm", "start"], comm: "node", startedAgo: 9_000)
        let inner = process(502, parent: 501, role: .shell, args: ["sh", "-c", "vite build && node serve.mjs"], startedAgo: 9_000)
        let commands = RunningCommands.find(in: AgentGroup(root: root, children: [outer, npm, inner]))
        XCTAssertEqual(commands.map(\.process.pid), [500])
        XCTAssertEqual(commands[0].processes.count, 3)
    }

    /// A Claude Code background job runs in a session under the daemon, two
    /// levels down. Its commands belong to that session, so they count.
    func testCommandsOfAnAgentInsideTheGroupCount() {
        let daemon = process(600, parent: 1, role: .agent, args: ["claude", "daemon", "run"], startedAgo: 6 * 86_400)
        let host = process(601, parent: 600, role: .agent, args: ["claude", "bg-pty-host"], startedAgo: 6 * 86_400)
        let session = process(602, parent: 601, role: .agent, args: ["claude", "bg-spare"], startedAgo: 6 * 86_400)
        let shell = process(603, parent: 602, role: .shell, args: claudeShell("npm run dev"), startedAgo: 5 * 3_600)
        let commands = RunningCommands.find(in: AgentGroup(root: daemon, children: [host, session, shell]))
        XCTAssertEqual(commands.map(\.process.pid), [603])
        XCTAssertEqual(commands[0].agentPid, 600)
    }

    func testCommandsComeOldestFirst() {
        let root = agent()
        let young = process(701, parent: 100, role: .shell, args: claudeShell("sleep 100"), startedAgo: 60)
        let old = process(702, parent: 100, role: .shell, args: claudeShell("npm start"), startedAgo: 9_000)
        let commands = RunningCommands.find(in: AgentGroup(root: root, children: [young, old]))
        XCTAssertEqual(commands.map(\.process.pid), [702, 701])
    }

    /// Nothing inside a VM is visible, and its host processes are the
    /// machine's, so a sandbox row has no commands to report.
    func testASandboxHasNoCommands() {
        let root = agent()
        let shell = process(800, parent: 100, role: .shell, args: ["zsh", "-c", "npm start"], startedAgo: 9_000)
        var group = AgentGroup(root: root, children: [shell])
        group.sandbox = SandboxTag(
            id: "brig-claude-code", ref: "claude-code", agent: "claude-code", home: nil,
            projects: [], memoryMiB: nil, cpus: nil, ip: nil, vmMissing: false
        )
        XCTAssertTrue(RunningCommands.find(in: group).isEmpty)
    }

    /// The key carries the start time: the same pid, started again, is a
    /// different command.
    func testTheKeyTellsAReusedPidApart() {
        let root = agent()
        let first = RunningCommands.find(in: AgentGroup(root: root, children: [
            process(900, parent: 100, role: .shell, args: claudeShell("npm start"), startedAgo: 9_000),
        ]))[0]
        let second = RunningCommands.find(in: AgentGroup(root: root, children: [
            process(900, parent: 100, role: .shell, args: claudeShell("npm start"), startedAgo: 60),
        ]))[0]
        XCTAssertNotEqual(first.key, second.key)
    }

    // ─ Naming them ──────────────────────────────────────────────────────────

    func testTheCommandInsideClaudeCodesWrapperIsTakenOut() {
        let shell = process(1, parent: 100, role: .shell,
                            args: claudeShell(#"echo 'it'\''s here' && npm start"#), startedAgo: 0)
        XCTAssertEqual(RunningCommands.script(of: shell), #"echo 'it'\''s here' && npm start"#)
        XCTAssertEqual(RunningCommands.evaluated(in: "x && eval 'a '\\''b'\\'' c' < /dev/null"), "a 'b' c")
        XCTAssertNil(RunningCommands.evaluated(in: "eval 'never closes"))
        XCTAssertNil(RunningCommands.evaluated(in: "no eval here"))
    }

    func testAPlainShellGivesTheArgumentAfterItsRunFlag() {
        let login = process(1, parent: 100, role: .shell, args: ["/bin/zsh", "-lc", "cargo watch -x test"], startedAgo: 0)
        XCTAssertEqual(RunningCommands.script(of: login), "cargo watch -x test")
        let bare = process(2, parent: 100, role: .devServer, args: ["node", "server.js"], startedAgo: 0)
        XCTAssertEqual(RunningCommands.script(of: bare), "node server.js")
        let empty = process(3, parent: 100, role: .tooling, args: [], comm: "make", startedAgo: 0)
        XCTAssertEqual(RunningCommands.script(of: empty), "make")
    }

    /// The commands this was written for, as agents actually wrote them.
    func testTheSummaryIsThePartThatKeepsRunning() {
        XCTAssertEqual(
            RunningCommands.summary(of: "xcrun simctl boot booted 2>&1 | tail -1; open -a Simulator; "
                + "cd /code/storefront-app && flutter run -d booted > /tmp/flutter-run.log 2>&1"),
            "flutter run -d booted"
        )
        XCTAssertEqual(
            RunningCommands.summary(of: "cd /code/NorthRAG/landing && node scripts/serve.mjs 8765"),
            "node scripts/serve.mjs 8765"
        )
        XCTAssertEqual(
            RunningCommands.summary(of: "cd /code/physics-engine && npm ci >/dev/null 2>&1 && npm start"),
            "npm start"
        )
        XCTAssertEqual(
            RunningCommands.summary(of: "S=/tmp/s; cd $S/serve; COLLECT=1 PORT=4749 node serve.mjs > server.log 2>&1"),
            "node serve.mjs"
        )
        XCTAssertEqual(
            RunningCommands.summary(of: "export OUT=/tmp/out; node --import ./hook.mts sweep.mts corner 2>&1 | tail -20"),
            "node --import ./hook.mts sweep.mts corner"
        )
        XCTAssertEqual(RunningCommands.summary(of: "nohup python3 -m http.server 8000 &"), "python3 -m http.server 8000")
        XCTAssertEqual(RunningCommands.summary(of: "(cd web && pnpm dev)"), "pnpm dev")
        XCTAssertEqual(RunningCommands.summary(of: "{ make watch; }"), "make watch")
        XCTAssertEqual(RunningCommands.summary(of: "cd x && echo ${HOME} $(pwd)"), "echo ${HOME} $(pwd)")
    }

    /// A filter alone is the command, and quoted separators are not separators.
    func testAFilterOnItsOwnAndQuotedSeparatorsAreKept() {
        XCTAssertEqual(RunningCommands.summary(of: "tail -f server.log"), "tail -f server.log")
        XCTAssertEqual(RunningCommands.summary(of: "cd x && echo 'a; b && c'"), "echo 'a; b && c'")
        XCTAssertEqual(RunningCommands.summary(of: "watch -n 5 \"ls | wc -l\""), "watch -n 5 \"ls | wc -l\"")
        XCTAssertEqual(RunningCommands.segments(of: "a >| f && b 2>&1 || c &> g | d"), ["a >| f ", " b 2>&1 ", " c &> g ", " d"])
    }

    func testALongSummaryIsCut() {
        let long = "node " + String(repeating: "a", count: 200)
        let summary = RunningCommands.summary(of: long)
        XCTAssertEqual(summary.count, 80)
        XCTAssertTrue(summary.hasSuffix("…"))
    }

    // ─ When to say so ───────────────────────────────────────────────────────

    func testTheLadderDoublesFromTheThreshold() {
        let h: TimeInterval = 3_600
        XCTAssertNil(LongCommandAlerts.step(age: 2.9 * h, threshold: 3 * h))
        XCTAssertEqual(LongCommandAlerts.step(age: 3 * h, threshold: 3 * h), 0)
        XCTAssertEqual(LongCommandAlerts.step(age: 5 * h, threshold: 3 * h), 0)
        XCTAssertEqual(LongCommandAlerts.step(age: 6 * h, threshold: 3 * h), 1)
        XCTAssertEqual(LongCommandAlerts.step(age: 12 * h, threshold: 3 * h), 2)
        XCTAssertEqual(LongCommandAlerts.step(age: 24 * h, threshold: 3 * h), 3)
        // flutter run, found after 3.8 days: three, six, twelve, 24 and 48
        // hours are all behind it, so it is at the fifth step.
        XCTAssertEqual(LongCommandAlerts.step(age: 3.8 * 24 * h, threshold: 3 * h), 4)
        XCTAssertNil(LongCommandAlerts.step(age: 100 * h, threshold: 0), "off")
    }

    private func command(_ pid: pid_t, startedAgo: TimeInterval) -> RunningCommand {
        RunningCommands.find(in: AgentGroup(root: agent(), children: [
            process(pid, parent: 100, role: .shell, args: claudeShell("npm start"), startedAgo: startedAgo),
        ]))[0]
    }

    func testACommandIsMentionedOncePerStep() {
        let threshold: TimeInterval = 3 * 3_600
        let old = command(10, startedAgo: 4 * 3_600)
        let young = command(11, startedAgo: 600)

        let first = LongCommandAlerts.plan(commands: [old, young], told: [:], threshold: threshold, now: now)
        XCTAssertEqual(first.due.map(\.process.pid), [10])
        XCTAssertEqual(first.told, [old.key: 0])

        let again = LongCommandAlerts.plan(commands: [old, young], told: first.told, threshold: threshold, now: now)
        XCTAssertTrue(again.due.isEmpty)

        // Two hours on, the old one has doubled: six hours.
        let later = now.addingTimeInterval(2 * 3_600)
        let doubled = LongCommandAlerts.plan(commands: [old, young], told: again.told, threshold: threshold, now: later)
        XCTAssertEqual(doubled.due.map(\.process.pid), [10])
        XCTAssertEqual(doubled.told[old.key], 1)
    }

    /// Days old the first time it is seen: one mention, not five.
    func testAnOldCommandSeenForTheFirstTimeIsMentionedOnce() {
        let ancient = command(12, startedAgo: 3.8 * 86_400)
        let plan = LongCommandAlerts.plan(commands: [ancient], told: [:], threshold: 3 * 3_600, now: now)
        XCTAssertEqual(plan.due.count, 1)
        XCTAssertEqual(plan.told[ancient.key], 4)
    }

    /// A command that ended is forgotten; one still running keeps its record
    /// even while the alerts are off, so turning them back on does not repeat.
    func testTheRecordKeepsOnlyRunningCommands() {
        let running = command(13, startedAgo: 4 * 3_600)
        let told = [running.key: 0, "99@1": 3]
        let off = LongCommandAlerts.plan(commands: [running], told: told, threshold: 0, now: now)
        XCTAssertTrue(off.due.isEmpty)
        XCTAssertEqual(off.told, [running.key: 0])
    }

    // ─ What to say ──────────────────────────────────────────────────────────

    func testOneCommandsNotification() {
        let flutter = RunningCommands.find(in: AgentGroup(root: agent(), children: [
            process(20, parent: 100, role: .shell,
                    args: claudeShell("cd app && flutter run -d booted"),
                    startedAgo: 5 * 3_600 + 600, memory: 1_200_000_000),
        ]))[0]
        let text = LongCommandAlerts.content(for: flutter, agent: agent(), cpuLoad: 0.34, now: now)
        XCTAssertEqual(text.title, "Running for 5 hours: flutter run -d booted")
        XCTAssertEqual(text.subtitle, "Claude Code in storefront")
        XCTAssertTrue(text.body.hasPrefix("Using 34% CPU and "), text.body)
        XCTAssertTrue(text.body.hasSuffix("The agent started it and has not stopped it."))

        let idle = LongCommandAlerts.content(for: flutter, agent: agent(), cpuLoad: 0.001, now: now)
        XCTAssertTrue(idle.body.hasPrefix("Idle, holding "), idle.body)
    }

    func testSeveralCommandsAreOneNotification() {
        let root = agent()
        let items = (0..<5).map { i in
            (command: command(pid_t(30 + i), startedAgo: Double(4 + i) * 3_600), agent: root)
        }
        let text = LongCommandAlerts.content(for: items, now: now)
        XCTAssertEqual(text.title, "5 commands agents started are still running")
        let lines = text.body.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0], "storefront: npm start · 4 hours")
        XCTAssertEqual(lines[3], "and 2 more")
    }

    func testAgesAreSpokenInWholeUnits() {
        XCTAssertEqual(LongCommandAlerts.spoken(30), "1 minute")
        XCTAssertEqual(LongCommandAlerts.spoken(40 * 60), "40 minutes")
        XCTAssertEqual(LongCommandAlerts.spoken(3_600), "1 hour")
        XCTAssertEqual(LongCommandAlerts.spoken(3 * 3_600 + 50 * 60), "3 hours")
        XCTAssertEqual(LongCommandAlerts.spoken(47 * 3_600), "47 hours")
        XCTAssertEqual(LongCommandAlerts.spoken(3.8 * 86_400), "3 days")
    }

    func testInlineCostKeepsItsUnits() {
        let text = LongCommandAlerts.inlineCost(cpuLoad: 0, bytes: 5_000_000)
        XCTAssertTrue(text.hasPrefix("idle, holding "), text)
        XCTAssertEqual(text.dropFirst("idle, holding ".count), Substring(UInt64(5_000_000).byteString))
    }
}
