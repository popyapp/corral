import Foundation

/// One of the AI coding tools Corral knows how to recognise.
///
/// The list is deliberately small and explicit. A generic "anything that looks
/// like an agent" heuristic would sweep up every `node` process on the machine,
/// and the whole point of this app is that you can trust what it shows you
/// before you kill it.
enum Tool: String, CaseIterable, Identifiable, Codable {
    case claudeCode
    case claudeDesktop
    case codex
    case cursor
    case cursorAgent
    case copilot
    case windsurf
    /// Kiro's terminal agent — `kiro-cli chat` in a project, or `kiro-cli acp`
    /// driven by another program.
    case kiroCLI
    /// Kiro Crew, the desktop app that runs a fleet of Kiro CLI agents.
    case kiroCrew
    /// The Kiro IDE.
    case kiro
    /// Google's Antigravity IDE. Its agents run inside the app rather than as
    /// processes of their own.
    case antigravity
    /// A brig sandbox: a microVM with an agent inside it. The row is the
    /// machine — its VM, its network, the terminals attached to it — and the
    /// agent's own processes are in the guest. See `Brig`.
    case brig

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .claudeDesktop: return "Claude"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .cursorAgent: return "Cursor Agent"
        case .copilot: return "Copilot"
        case .windsurf: return "Windsurf"
        case .kiroCLI: return "Kiro CLI"
        case .kiroCrew: return "Kiro Crew"
        case .kiro: return "Kiro"
        case .antigravity: return "Antigravity"
        case .brig: return "brig"
        }
    }

    /// Grouping label — the desktop app and its CLI are one product to a user.
    var vendor: String {
        switch self {
        case .claudeCode, .claudeDesktop: return "Claude"
        case .codex: return "Codex"
        case .cursor, .cursorAgent: return "Cursor"
        case .copilot: return "Copilot"
        case .windsurf: return "Windsurf"
        // One account, one pool of credits, whichever of the three spends it.
        case .kiroCLI, .kiroCrew, .kiro: return "Kiro"
        case .antigravity: return "Antigravity"
        case .brig: return "brig"
        }
    }

    /// SF Symbol shown in the list.
    var symbol: String {
        switch self {
        case .claudeCode: return "terminal"
        case .claudeDesktop: return "bubble.left.and.bubble.right"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .cursor, .cursorAgent: return "cursorarrow.rays"
        case .copilot: return "airplane"
        case .windsurf: return "wind"
        case .kiroCLI: return "terminal"
        case .kiroCrew: return "person.3"
        case .kiro: return "hammer"
        case .antigravity: return "sparkles"
        case .brig: return "shippingbox"
        }
    }

    /// True for tools that run one instance per project directory, where the
    /// working directory is the thing that identifies the instance.
    var isProjectScoped: Bool {
        switch self {
        case .claudeCode, .codex, .cursorAgent, .kiroCLI: return true
        case .claudeDesktop, .cursor, .copilot, .windsurf, .kiroCrew, .kiro, .antigravity, .brig:
            return false
        }
    }
}

/// What a process is doing inside its tool: the agent itself, a helper the app
/// spawned, or an MCP server the agent started.
enum ProcessRole: String, Codable {
    case agent
    case helper
    case renderer
    case mcpServer
    /// A long-running server the agent started while working on the project —
    /// `next dev`, `vite`, `rails s`. These outlive the task that started them,
    /// hold ports, and are routinely the largest thing in a group.
    case devServer
    /// Compilers, test runners, language servers, package managers. Supporting
    /// work rather than something you left running on purpose.
    case tooling
    case shell
    /// `caffeinate`. Claude Code spawns one per session to stop the Mac
    /// sleeping mid-task — which means a pile of forgotten agents is also a
    /// Mac that never sleeps. Worth calling out by name.
    case powerAssertion
    /// A brig sandbox's network, `hull network-gateway`: one per sandbox.
    case sandboxGateway
    /// A terminal attached to a sandbox, `hull exec … -- claude`. The agent's
    /// screen is written through it, which is what makes its idle time honest.
    case sandboxSession
    case child

    var label: String {
        switch self {
        case .agent: return "agent"
        case .helper: return "helper"
        case .renderer: return "renderer"
        case .mcpServer: return "MCP server"
        case .devServer: return "dev server"
        case .tooling: return "tooling"
        case .shell: return "shell"
        case .powerAssertion: return "keeps Mac awake"
        case .sandboxGateway: return "network gateway"
        case .sandboxSession: return "attached terminal"
        case .child: return "child"
        }
    }

    var symbol: String {
        switch self {
        case .agent: return "circle.fill"
        case .helper: return "puzzlepiece.extension"
        case .renderer: return "rectangle.on.rectangle"
        case .mcpServer: return "point.3.connected.trianglepath.dotted"
        case .devServer: return "server.rack"
        case .tooling: return "hammer"
        case .shell: return "chevron.right.square"
        case .powerAssertion: return "eye"
        case .sandboxGateway: return "network"
        case .sandboxSession: return "terminal"
        case .child: return "arrow.turn.down.right"
        }
    }
}

/// A live process belonging to one of the tools above.
struct AgentProcess: Identifiable, Hashable {
    let pid: pid_t
    let ppid: pid_t
    let tool: Tool
    let role: ProcessRole

    /// `p_comm` — truncated to 16 chars by the kernel, and for Claude Code it
    /// is the *version number*, because the binary is `versions/2.1.235`. That
    /// is exactly why Activity Monitor is useless here.
    let comm: String
    let executablePath: String?
    let arguments: [String]

    /// The process's current working directory — for a project-scoped tool this
    /// is the answer to "which one of these is which".
    let workingDirectory: String?

    let residentBytes: UInt64
    let cpuSeconds: Double
    let startedAt: Date

    /// Version string when we can work one out (Claude Code encodes it in the
    /// binary path; Electron apps carry it in the framework path).
    let version: String?

    /// Controlling terminal (`/dev/ttys004`), when the process has one.
    let tty: String?
    /// Last write to that terminal. For a CLI agent this is the honest answer
    /// to "when did this last do anything" — and unlike a CPU-delta sample it
    /// is a fact on disk, so it is still true the first time Corral looks.
    let lastTerminalActivity: Date?

    var id: pid_t { pid }

    var uptime: TimeInterval { Date().timeIntervalSince(startedAt) }

    /// The last path component of the working directory — what a human calls
    /// the project.
    var projectName: String? {
        guard let cwd = workingDirectory, cwd != "/" else { return nil }
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    var displayPath: String? {
        guard let cwd = workingDirectory else { return nil }
        let home = NSHomeDirectory()
        return cwd.hasPrefix(home) ? "~" + cwd.dropFirst(home.count) : cwd
    }

    /// What to show as the row's title.
    var title: String {
        if let version { return "\(tool.displayName) \(version)" }
        return tool.displayName
    }

    func hash(into hasher: inout Hasher) { hasher.combine(pid) }
    static func == (a: AgentProcess, b: AgentProcess) -> Bool { a.pid == b.pid }
}

/// An agent plus everything it spawned, which is how you actually want to think
/// about it: killing the agent should account for its MCP servers too.
struct AgentGroup: Identifiable {
    let root: AgentProcess
    let children: [AgentProcess]
    /// Set when the group is a brig sandbox rather than an agent on the Mac.
    /// Its processes are the machine's; what runs inside is the guest's.
    var sandbox: SandboxTag? = nil

    var id: pid_t { root.pid }

    var all: [AgentProcess] { [root] + children }
    var totalResidentBytes: UInt64 { all.reduce(0) { $0 + $1.residentBytes } }
    var totalCPUSeconds: Double { all.reduce(0) { $0 + $1.cpuSeconds } }
}

/// How busy a process has been since the previous sample.
///
/// There is no kernel notion of "idle" for a process, so we derive it: sample
/// cumulative CPU time, and if it has barely moved between samples the process
/// is parked waiting for input. `idleSince` is the first sample at which that
/// became true and stayed true.
struct Activity {
    /// Fraction of one core used since the last sample, 0…1+ (can exceed 1 on
    /// multi-threaded work).
    let cpuLoad: Double
    /// When CPU use dropped below the threshold and stayed there. nil until we
    /// have two samples, and it only ever reaches back to when Corral started
    /// watching.
    let quietSince: Date?
    /// Last write to the controlling terminal, if there is one. This is the
    /// better signal: it predates Corral, so an agent you abandoned on Tuesday
    /// reads as "idle 3d" the moment you open the app.
    let lastTerminalActivity: Date?

    var isIdle: Bool { quietSince != nil }

    /// How long this has been doing nothing, from the longest-horizon evidence
    /// available. nil when we do not yet know — never a guess.
    var idleFor: TimeInterval? { idleFor(asOf: Date()) }

    /// The same, against a given instant.
    ///
    /// The reference date is a parameter rather than a `Date()` call inside,
    /// because a property that reads the clock cannot be tested: the cases that
    /// matter here are an agent abandoned two days ago and one quiet for
    /// fifty-nine minutes, and neither can be produced on demand.
    func idleFor(asOf now: Date) -> TimeInterval? {
        guard isIdle else { return nil }
        if let terminal = lastTerminalActivity {
            return now.timeIntervalSince(terminal)
        }
        return quietSince.map { now.timeIntervalSince($0) }
    }

    /// True when `idleFor` comes from the terminal rather than from however
    /// long Corral has happened to be open.
    var idleIsMeasuredFromTerminal: Bool {
        isIdle && lastTerminalActivity != nil
    }
}

/// How the list is ordered.
///
/// Each order has an obvious direction — the biggest consumer, the busiest, the
/// one you left running longest — so picking one applies that direction rather
/// than making you set it separately. Picking the one already in use reverses
/// it, for the times you want the other end.
enum AgentSort: String, CaseIterable, Identifiable, Codable {
    /// Longest-running first. The default: the thing you forgot about is the
    /// thing you came here to find.
    case uptime
    case memory
    case cpu
    case project

    var id: String { rawValue }

    var label: String {
        switch self {
        case .uptime: return "Uptime"
        case .memory: return "Memory"
        case .cpu: return "CPU"
        case .project: return "Project"
        }
    }

    /// What the arrow in the menu means for this order when it is not reversed.
    var naturalDirection: String {
        switch self {
        case .uptime: return "oldest first"
        case .memory: return "largest first"
        case .cpu: return "busiest first"
        case .project: return "A to Z"
        }
    }

    var symbol: String {
        switch self {
        case .uptime: return "clock"
        case .memory: return "memorychip"
        case .cpu: return "gauge.with.dots.needle.50percent"
        case .project: return "textformat.abc"
        }
    }
}

/// What an agent group is doing, in the terms someone deciding whether to kill
/// it actually thinks in.
///
/// The distinction that matters is not "is this process on the CPU right now" —
/// an agent is parked on a read almost all the time, including in the middle of
/// a task. It is "has anything happened lately, anywhere in this group".
enum AgentState: String {
    /// Fewer than two samples so far. Says so rather than guessing.
    case starting
    /// Using the CPU, or writing to its terminal right now.
    case working
    /// The agent itself is parked, but something it started is busy — a build,
    /// a test run, an MCP server. Waiting on your own tool is not idleness.
    case waiting
    /// Quiet for under an hour. Normal between prompts.
    case idle
    /// Quiet for an hour to a day.
    case stale
    /// Quiet for over a day.
    case abandoned

    var label: String {
        switch self {
        case .starting: return "new"
        case .working: return "working"
        case .waiting: return "waiting"
        case .idle: return "idle"
        case .stale: return "idle"
        case .abandoned: return "abandoned"
        }
    }

    /// True for the states where the agent is getting something done, and so
    /// must never be swept up by a bulk stop.
    var isBusy: Bool { self == .working || self == .waiting }
}

/// The whole group's activity, which is the only honest unit: an agent waiting
/// on a `swift build` it started is working, even though its own process has
/// used no CPU for two minutes.
struct GroupActivity {
    /// How long output must have been absent before recent output stops
    /// counting as "working".
    ///
    /// CLI agents animate a spinner while they wait on the model, which touches
    /// the terminal every few hundred milliseconds — so this window covers a
    /// long think without needing to see the network, which we cannot do.
    static let recentOutputWindow: TimeInterval = 30

    /// A child must be using at least this much of one core to count as work.
    /// Set above a sleeping MCP server's heartbeat and well below a compile.
    static let childBusyThreshold = 0.01

    let root: Activity
    /// The hardest-working thing the agent started, when anything is.
    let busiestChild: (role: ProcessRole, load: Double)?
    let state: AgentState

    var idleFor: TimeInterval? { root.idleFor }
    var idleIsMeasuredFromTerminal: Bool { root.idleIsMeasuredFromTerminal }

    /// Order matters: each rule is stronger evidence than the one below it.
    ///
    /// `root.idleFor` being nil is the "we have not watched long enough" case,
    /// not an active one — a process seen for the first time reports
    /// `.starting` rather than borrowing the colour of a working agent.
    static func classify(
        root: Activity,
        idleThreshold: Double,
        busiestChild: (role: ProcessRole, load: Double)?,
        now: Date = Date()
    ) -> AgentState {
        if root.cpuLoad >= idleThreshold { return .working }
        if let wrote = root.lastTerminalActivity,
           now.timeIntervalSince(wrote) < recentOutputWindow {
            return .working
        }
        if let child = busiestChild, child.load >= childBusyThreshold { return .waiting }
        guard let idle = root.idleFor(asOf: now) else { return .starting }
        if idle < 3_600 { return .idle }
        if idle < 86_400 { return .stale }
        return .abandoned
    }
}

// ─ Formatting ───────────────────────────────────────────────────────────────

extension UInt64 {
    var byteString: String {
        ByteCountFormatter.string(fromByteCount: Int64(self), countStyle: .memory)
    }
}

extension Int64 {
    var byteString: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

extension TimeInterval {
    /// Compact duration: 5.4d, 3.2h, 14m, 42s. Long-running agents are the
    /// point of the app, so days come first and stay readable.
    var durationString: String {
        let s = max(0, self)
        if s >= 86_400 { return String(format: "%.1fd", s / 86_400) }
        if s >= 3_600 { return String(format: "%.1fh", s / 3_600) }
        if s >= 60 { return String(format: "%.0fm", s / 60) }
        return String(format: "%.0fs", s)
    }

    /// CPU time reads better in minutes than in fractional days.
    var cpuTimeString: String {
        let s = max(0, self)
        if s >= 3_600 { return String(format: "%.1fh", s / 3_600) }
        if s >= 60 { return String(format: "%.1fm", s / 60) }
        return String(format: "%.1fs", s)
    }
}
