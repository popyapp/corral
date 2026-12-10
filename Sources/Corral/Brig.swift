import Darwin
import Foundation

/// brig, the microVM sandbox for coding agents — <https://brig.sh>.
///
/// brig runs each agent in a Linux VM of its own, through a runtime called
/// hull. On the Mac that leaves three kinds of process, none of which says
/// "claude" or "codex" anywhere Corral normally looks:
///
///  - `hvi boot … --sandbox-id brig-claude-code` is the VM. Every cycle the
///    guest spends lands on it, and so does the guest's memory — as footprint,
///    not as resident size: on the machine this was written on, Activity
///    Monitor put the VM at 2.9 GB, most of it compressed, while its resident
///    size read under 500 MB.
///  - `hull network-gateway --socket ~/.brig/sandbox-brig-claude-code.sock`
///    is the sandbox's own network, one per sandbox, parented to launchd.
///  - `hull exec -t … brig-claude-code -- claude` is a terminal attached to
///    the agent. It is the only one of the three with a controlling terminal,
///    and the agent's whole screen is written through it.
///
/// The agent itself — `claude`, its MCP servers, the build it started — runs
/// in the guest, where the Mac's process table cannot see it. Those are read
/// by asking the guest (`BrigMonitor`), and are never `AgentProcess`es: a guest
/// pid is a number in another kernel, and handing pid 9004 to `kill` on the
/// Mac would signal whatever unrelated process holds that number here.
enum Brig {

    static let website = URL(string: "https://brig.sh")!
    static let installCommand = "curl -fsSL https://brig.sh/install | sh"

    /// brig's own state: the session registry, per-sandbox network specs and
    /// the guest homes.
    static var stateDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".brig")
    }

    /// hull's store: instances, pulled images and boot assets.
    static var hullStore: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hull/store")
    }

    /// Where an installed binary is. A GUI app's PATH is `/usr/bin:/bin` and
    /// little else, so the places brig's installer and Homebrew use are
    /// searched by hand.
    static func executable(named name: String) -> String? {
        let home = NSHomeDirectory()
        let candidates = [
            "/usr/local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "\(home)/.local/bin/\(name)",
            "\(home)/.brig/bin/\(name)",
            "\(home)/bin/\(name)",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// A session ref as brig spells one: `claude`, `claude@refactor`. Anything
    /// else is refused before it gets near a command line — brig refuses a
    /// label it would have to rewrite, and so does Corral.
    static func isValidRef(_ ref: String) -> Bool {
        guard !ref.isEmpty, ref.count <= 128, !ref.hasPrefix("-") else { return false }
        return ref.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "@-_.".unicodeScalars.contains($0)
        }
    }

    /// The agent a ref runs: the part before the label.
    static func agent(ofRef ref: String) -> String {
        String(ref.split(separator: "@", maxSplits: 1).first ?? Substring(ref))
    }

    /// Which of Corral's tools a brig agent profile is, for its icon and
    /// colour. Nil for agents Corral has no tool for (gemini, grok, …).
    static func tool(forAgent agent: String?) -> Tool? {
        switch agent?.lowercased() {
        case "claude-code", "claude": return .claudeCode
        case "claude-desktop", "desktop": return .claudeDesktop
        case "codex": return .codex
        case "cursor": return .cursorAgent
        case "kiro", "kiro-cli": return .kiroCLI
        default: return nil
        }
    }

    /// A human name for an agent profile.
    static func displayName(forAgent agent: String?) -> String {
        guard let agent, !agent.isEmpty else { return "agent" }
        if let tool = tool(forAgent: agent) { return tool.displayName }
        switch agent.lowercased() {
        case "gemini": return "Gemini CLI"
        case "grok": return "Grok"
        case "opencode": return "opencode"
        case "herdr", "herd": return "herdr"
        default: return agent
        }
    }
}

// ─ Host processes ───────────────────────────────────────────────────────────

/// What one of brig's processes on the Mac is doing for which sandbox.
///
/// Worked out from the argument vector alone — every one of them names its
/// sandbox — so recognising them costs no subprocess and works in the CLI.
struct BrigHostProcess: Equatable {
    enum Kind: Equatable {
        /// `hvi boot`: the VM.
        case vm
        /// `hull network-gateway`: the sandbox's network.
        case gateway
        /// `hull exec`: a terminal (or a one-off command) inside the guest.
        case session(command: [String])
    }

    let kind: Kind
    /// The hull instance id, `brig-claude-code`.
    let sandbox: String

    /// The VM's facts, from its own command line.
    var memoryMiB: Int?
    var cpus: Int?
    /// `--fs tag=…,path=…` shares other than the root filesystem: the guest
    /// home first (`share0`), then any project.
    var shares: [Share] = []
    var ip: String?

    struct Share: Equatable {
        let tag: String
        let path: String
    }

    /// Recognises one of brig's processes from its executable name and
    /// arguments, or says it is not one.
    static func identify(executableName name: String, arguments: [String]) -> BrigHostProcess? {
        switch name {
        case "hvi": return vm(arguments)
        case "hull": return hull(arguments)
        default: return nil
        }
    }

    private static func vm(_ args: [String]) -> BrigHostProcess? {
        guard args.dropFirst().first == "boot" else { return nil }
        var sandbox = value(of: "--sandbox-id", in: args)
        // An older hvi with no explicit id still names its instance directory
        // in every path it was handed.
        if sandbox == nil {
            for key in ["--agent-sock", "--kernel", "--initramfs"] {
                if let path = value(of: key, in: args), let id = instanceId(inStorePath: path) {
                    sandbox = id
                    break
                }
            }
        }
        guard let sandbox, !sandbox.isEmpty else { return nil }

        var result = BrigHostProcess(kind: .vm, sandbox: sandbox)
        result.memoryMiB = value(of: "--mem-mib", in: args).flatMap(Int.init)
        result.cpus = value(of: "--cpus", in: args).flatMap(Int.init)
        result.shares = values(of: "--fs", in: args).compactMap(share(from:))
            .filter { $0.tag != "rootfs" }
        // `ip=198.18.1.2::198.18.1.1:…` in the kernel command line.
        if let cmdline = value(of: "--cmdline", in: args),
           let field = cmdline.split(separator: " ").first(where: { $0.hasPrefix("ip=") }) {
            let ip = field.dropFirst(3).split(separator: ":", omittingEmptySubsequences: false).first
            if let ip, !ip.isEmpty { result.ip = String(ip) }
        }
        return result
    }

    /// hull's flags that take a value, global and per command. Needed to tell
    /// `hull exec --cwd /root brig-x -- claude` from `hull exec brig-x`.
    private static let valueFlags: Set<String> = [
        "--store-dir", "--cwd", "--user", "-u", "--env", "-e",
    ]

    private static func hull(_ args: [String]) -> BrigHostProcess? {
        // The first word after any global flags is the command.
        var index = 1
        while index < args.count, args[index].hasPrefix("-") {
            index += valueFlags.contains(args[index]) ? 2 : 1
        }
        guard index < args.count else { return nil }
        let command = args[index]

        switch command {
        case "network-gateway":
            guard let socket = value(of: "--socket", in: args) else { return nil }
            let file = (socket as NSString).lastPathComponent
            guard file.hasPrefix("sandbox-"), file.hasSuffix(".sock") else { return nil }
            let id = String(file.dropFirst("sandbox-".count).dropLast(".sock".count))
            return id.isEmpty ? nil : BrigHostProcess(kind: .gateway, sandbox: id)

        case "exec":
            var i = index + 1
            while i < args.count {
                let arg = args[i]
                if arg == "--" { i += 1; break }
                if arg.hasPrefix("-") {
                    // `--env=FOO` carries its value; `--env FOO` does not.
                    i += (valueFlags.contains(arg) && !arg.contains("=")) ? 2 : 1
                    continue
                }
                break
            }
            guard i < args.count else { return nil }
            let instance = args[i]
            var rest = Array(args[(i + 1)...])
            if rest.first == "--" { rest.removeFirst() }
            return BrigHostProcess(kind: .session(command: rest), sandbox: instance)

        default:
            return nil
        }
    }

    // ─ Argument helpers ─────────────────────────────────────────────────────

    static func value(of flag: String, in args: [String]) -> String? {
        values(of: flag, in: args).first
    }

    static func values(of flag: String, in args: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == flag, index + 1 < args.count {
                result.append(args[index + 1])
                index += 2
                continue
            }
            if arg.hasPrefix(flag + "=") {
                result.append(String(arg.dropFirst(flag.count + 1)))
            }
            index += 1
        }
        return result
    }

    /// `tag=share0,path=/Users/me/.brig/homes/brig-claude-code`.
    private static func share(from text: String) -> Share? {
        var tag: String?
        var path: String?
        // The path is last and may itself contain commas, so everything after
        // `path=` is taken whole.
        if let range = text.range(of: "path=") {
            path = String(text[range.upperBound...])
            for field in text[..<range.lowerBound].split(separator: ",") where field.hasPrefix("tag=") {
                tag = String(field.dropFirst(4))
            }
        }
        guard let tag, let path, !path.isEmpty else { return nil }
        return Share(tag: tag, path: path)
    }

    /// `…/.hull/store/instances/<id>/agent.sock` → `<id>`.
    private static func instanceId(inStorePath path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let at = parts.firstIndex(of: "instances"), at + 1 < parts.count else { return nil }
        return parts[at + 1]
    }
}

/// What an agent group knows about the sandbox it is, when it is one.
///
/// Built from the host processes and brig's session registry only — no
/// subprocess — so the agent list and `corral --list` can both show it.
struct SandboxTag: Hashable {
    /// The hull instance id: `brig-claude-code`.
    let id: String
    /// The brig session ref: `claude-code`, `claude@refactor`. Nil for a VM
    /// hull runs on its own, which brig did not start and cannot stop.
    let ref: String?
    /// The agent profile the sandbox runs.
    let agent: String?
    /// Host path of the guest's home.
    let home: String?
    /// Host paths shared into the guest besides its home — the project.
    let projects: [String]
    let memoryMiB: Int?
    let cpus: Int?
    let ip: String?
    /// True when the group has no VM process: what is left is a gateway or a
    /// terminal whose machine has gone.
    let vmMissing: Bool

    /// The sandbox's name in the list: its ref, which is what every brig
    /// command takes.
    var name: String { ref ?? id }

    var agentTool: Tool? { Brig.tool(forAgent: agent) }
    var agentName: String { Brig.displayName(forAgent: agent) }

    /// One line describing the machine: `microVM · 4 vCPU · 4 GB · 198.18.1.2`.
    var machineSummary: String {
        var parts = ["microVM"]
        if let cpus { parts.append("\(cpus) vCPU") }
        if let memoryMiB { parts.append(UInt64(memoryMiB * 1_048_576).byteString) }
        if let ip { parts.append(ip) }
        if vmMissing { parts.append("VM not running") }
        return parts.joined(separator: " · ")
    }
}

// ─ brig's session registry ──────────────────────────────────────────────────

/// `~/.brig/sessions.json`: each ref, the sandbox it runs in and its home.
///
/// Read straight from disk, and again only when the file changes. It is
/// brig's internal state rather than an interface, so anything it does not
/// recognise is ignored rather than trusted, and `brig ls --json` stays the
/// authority wherever a subprocess is affordable.
final class BrigRegistry {
    struct Entry: Equatable {
        let ref: String
        let sandbox: String
        let home: String?
        let ephemeral: Bool?
        let runtime: String?
    }

    private let file: URL
    private var cached: (modified: Date, entries: [Entry])?
    private let lock = NSLock()

    init(file: URL = Brig.stateDirectory.appendingPathComponent("sessions.json")) {
        self.file = file
    }

    var entries: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let modified = attributes[.modificationDate] as? Date
        else {
            cached = nil
            return []
        }
        if let cached, cached.modified == modified { return cached.entries }
        let entries = (try? Data(contentsOf: file)).map(Self.parse) ?? []
        cached = (modified, entries)
        return entries
    }

    func entry(forSandbox sandbox: String) -> Entry? {
        entries.first { $0.sandbox == sandbox }
    }

    static func parse(_ data: Data) -> [Entry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        return root.compactMap { ref, value in
            guard let fields = value as? [String: Any],
                  let sandbox = fields["sandbox"] as? String
            else { return nil }
            return Entry(
                ref: ref,
                sandbox: sandbox,
                home: fields["home"] as? String,
                ephemeral: fields["ephemeral"] as? Bool,
                runtime: fields["runtime"] as? String
            )
        }
        .sorted { $0.ref < $1.ref }
    }
}

// ─ Inside the guest ─────────────────────────────────────────────────────────

/// A process inside a sandbox's VM.
///
/// Deliberately not an `AgentProcess`, and with no path back to one: its pid
/// belongs to the guest's kernel. Nothing in Corral signals it.
struct GuestProcess: Identifiable, Hashable {
    let pid: Int
    let ppid: Int
    /// Seconds since it started, by the guest's clock — which stops while the
    /// Mac sleeps, so it can read shorter than the wall clock says.
    let elapsed: TimeInterval?
    let residentBytes: UInt64
    let cpuPercent: Double
    let state: String
    let tty: String?
    let commandLine: String

    var id: Int { pid }

    /// What a person calls it: the program's name, without its path.
    var name: String {
        let first = commandLine.split(separator: " ").first.map(String.init) ?? commandLine
        return (first as NSString).lastPathComponent
    }
}

/// One reading of a sandbox's guest: what runs there and how full it is.
struct GuestReport: Equatable {
    var processes: [GuestProcess] = []
    /// True when the image has no `ps` Corral can read.
    var processesUnavailable = false
    var memoryTotal: UInt64?
    var memoryAvailable: UInt64?
    var load: (one: Double, five: Double, fifteen: Double)?
    var uptime: TimeInterval?
    var kernel: String?
    var takenAt = Date()

    var memoryUsed: UInt64? {
        guard let memoryTotal, let memoryAvailable else { return nil }
        return memoryTotal > memoryAvailable ? memoryTotal - memoryAvailable : 0
    }

    static func == (a: GuestReport, b: GuestReport) -> Bool {
        a.processes == b.processes && a.memoryTotal == b.memoryTotal
            && a.memoryAvailable == b.memoryAvailable && a.uptime == b.uptime
            && a.kernel == b.kernel && a.processesUnavailable == b.processesUnavailable
    }

    /// The one shell script Corral runs in a guest. Read-only, one exec per
    /// reading, and it names itself first so its own `sh` and `ps` can be
    /// left out of the list they print.
    static let probeScript = [
        "echo \"@self $$\"",
        "ps -eo pid=,ppid=,etimes=,rss=,pcpu=,stat=,tty=,args= 2>/dev/null || echo @nops",
        "echo @mem", "cat /proc/meminfo 2>/dev/null",
        "echo @load", "cat /proc/loadavg 2>/dev/null",
        "echo @uptime", "cat /proc/uptime 2>/dev/null",
        "echo @kernel", "uname -r 2>/dev/null",
    ].joined(separator: "; ")

    static func parse(_ text: String, at date: Date = Date()) -> GuestReport {
        var report = GuestReport(takenAt: date)
        var selfPid: Int?
        var section = "ps"
        var rows: [GuestProcess] = []
        var meminfo: [String: UInt64] = [:]

        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            if line.hasPrefix("@self ") {
                selfPid = Int(line.dropFirst(6).trimmingCharacters(in: .whitespaces))
                continue
            }
            if line == "@nops" { report.processesUnavailable = true; continue }
            if line.hasPrefix("@"), !line.contains(" ") {
                section = String(line.dropFirst())
                continue
            }
            switch section {
            case "ps":
                if let row = process(from: line) { rows.append(row) }
            case "mem":
                let parts = line.split(whereSeparator: { $0 == ":" || $0 == " " })
                if parts.count >= 2, let kb = UInt64(parts[1]) {
                    meminfo[String(parts[0])] = kb * 1024
                }
            case "load":
                let parts = line.split(separator: " ").compactMap { Double($0) }
                if parts.count >= 3 { report.load = (parts[0], parts[1], parts[2]) }
            case "uptime":
                report.uptime = line.split(separator: " ").first.flatMap { Double($0) }
            case "kernel":
                report.kernel = line.trimmingCharacters(in: .whitespaces)
            default:
                break
            }
        }

        report.memoryTotal = meminfo["MemTotal"]
        report.memoryAvailable = meminfo["MemAvailable"] ?? meminfo["MemFree"]
        report.processes = rows.filter { row in
            // Kernel threads are kthreadd (pid 2) and its children: a hundred
            // rows of `kworker` that say nothing about the agent.
            guard row.pid != 2, row.ppid != 2 else { return false }
            // The probe itself.
            if let selfPid, row.pid == selfPid || row.ppid == selfPid { return false }
            return true
        }
        return report
    }

    /// `  9004    71  111460 427216  1.6 Ssl+ pts/0    claude`
    private static func process(from line: String) -> GuestProcess? {
        var fields: [Substring] = []
        var rest = Substring(line)
        // Seven fixed columns, then the command line with its spaces intact.
        for _ in 0..<7 {
            rest = rest.drop(while: { $0 == " " })
            guard let end = rest.firstIndex(of: " ") else { return nil }
            fields.append(rest[..<end])
            rest = rest[end...]
        }
        let command = rest.trimmingCharacters(in: .whitespaces)
        guard let pid = Int(fields[0]), let ppid = Int(fields[1]), !command.isEmpty else {
            return nil
        }
        let tty = fields[6] == "?" ? nil : String(fields[6])
        return GuestProcess(
            pid: pid,
            ppid: ppid,
            elapsed: Double(fields[2]),
            residentBytes: (UInt64(fields[3]) ?? 0) * 1024,
            cpuPercent: Double(fields[4]) ?? 0,
            state: String(fields[5]),
            tty: tty,
            commandLine: command
        )
    }
}

// ─ Who the agent in a sandbox is signed in as ───────────────────────────────

/// The account an agent is signed in to, read from its own config.
///
/// A sandbox has a home of its own, so the agent in it signs in on its own —
/// and often as someone else: a work account in the sandbox, a personal one on
/// the Mac. Only names are read: the email, the organisation, the plan. No
/// token is kept, and nothing is sent anywhere.
struct AgentAccount: Equatable {
    let email: String?
    let organization: String?
    /// `claude_team`, `plus`, `pro` — as the tool writes it.
    let plan: String?
    let displayName: String?

    var isEmpty: Bool { email == nil && organization == nil && plan == nil }

    /// `Acme · Team`, `Plus`.
    var detail: String? {
        let parts = [organization, plan.map(Self.planLabel)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func planLabel(_ raw: String) -> String {
        switch raw {
        case "claude_team": return "Team"
        case "claude_enterprise": return "Enterprise"
        case "claude_max": return "Max"
        case "claude_pro": return "Pro"
        default:
            let cleaned = raw.replacingOccurrences(of: "claude_", with: "")
                .replacingOccurrences(of: "_", with: " ")
            return cleaned.prefix(1).uppercased() + cleaned.dropFirst()
        }
    }

    /// The account for an agent profile whose home is at `home`.
    static func read(agent: String?, home: String) -> AgentAccount? {
        let root = URL(fileURLWithPath: home)
        switch Brig.tool(forAgent: agent) {
        case .codex:
            return codex(at: root.appendingPathComponent(".codex/auth.json"))
        default:
            break
        }
        if agent?.lowercased() == "gemini" {
            return gemini(at: root.appendingPathComponent(".gemini/google_accounts.json"))
        }
        // Claude Code, and the fallback for a profile Corral does not know:
        // brig points CLAUDE_CONFIG_DIR at `~/.claude`, and a plain install
        // keeps the file beside it.
        for path in [".claude/.claude.json", ".claude.json"] {
            if let account = claude(at: root.appendingPathComponent(path)) { return account }
        }
        return nil
    }

    /// The Mac's own Claude Code account, to compare a sandbox's with.
    static func hostClaude() -> AgentAccount? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty,
           let account = claude(at: URL(fileURLWithPath: dir).appendingPathComponent(".claude.json")) {
            return account
        }
        return claude(at: home.appendingPathComponent(".claude.json"))
    }

    static func claude(at url: URL) -> AgentAccount? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return claude(from: data)
    }

    /// `oauthAccount` in Claude Code's config. Only the four names are taken.
    static func claude(from data: Data) -> AgentAccount? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["oauthAccount"] as? [String: Any]
        else { return nil }
        let account = AgentAccount(
            email: nonEmpty(oauth["emailAddress"]),
            organization: nonEmpty(oauth["organizationName"]),
            plan: nonEmpty(oauth["organizationType"]),
            displayName: nonEmpty(oauth["displayName"])
        )
        return account.isEmpty ? nil : account
    }

    static func codex(at url: URL) -> AgentAccount? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = root["tokens"] as? [String: Any],
              let token = tokens["id_token"] as? String
        else { return nil }
        let account = AgentAccount(
            email: CodexAccount.email(inIdentityToken: token),
            organization: nil,
            plan: CodexAccount.plan(inIdentityToken: token),
            displayName: nil
        )
        return account.isEmpty ? nil : account
    }

    static func gemini(at url: URL) -> AgentAccount? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let email = nonEmpty(root["active"])
        else { return nil }
        return AgentAccount(email: email, organization: nil, plan: nil, displayName: nil)
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }
}

/// An agent session the guest's tool keeps a file for — Claude Code writes one
/// per running process into `~/.claude/sessions/<pid>.json`, and the guest home
/// is a folder on the Mac. Only the descriptive fields are read; the key file
/// beside it, which holds a peer token, is never opened.
struct GuestSession: Identifiable, Equatable {
    let pid: Int
    let version: String?
    let cwd: String?
    let status: String?
    let name: String?
    let startedAt: Date?
    let updatedAt: Date?

    var id: Int { pid }

    static func readClaude(home: String) -> [GuestSession] {
        let dir = URL(fileURLWithPath: home).appendingPathComponent(".claude/sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else { return [] }
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap(parse) }
            .sorted { $0.pid < $1.pid }
    }

    static func parse(_ data: Data) -> GuestSession? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = root["pid"] as? Int
        else { return nil }
        func date(_ key: String) -> Date? {
            (root[key] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        }
        return GuestSession(
            pid: pid,
            version: root["version"] as? String,
            cwd: root["cwd"] as? String,
            status: root["status"] as? String,
            name: root["name"] as? String,
            startedAt: date("startedAt"),
            updatedAt: date("updatedAt") ?? date("statusUpdatedAt")
        )
    }
}
