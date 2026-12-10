import AppKit
import Combine
import Foundation

// ─ What the Sandboxes tab shows ─────────────────────────────────────────────

/// Everything Corral knows about brig on this Mac, as of one reading.
struct BrigSnapshot: Equatable {
    enum Install: Equatable {
        /// Not looked yet.
        case checking
        /// No `brig` binary anywhere brig's installer or Homebrew would put one.
        case missing
        case installed(path: String)
    }

    var install: Install = .checking
    var runtime: BrigRuntime?
    var sandboxes: [BrigSandbox] = []
    /// The Mac's own Claude Code sign-in, to set a sandbox's beside.
    var hostClaudeAccount: AgentAccount?
    var updatedAt: Date?
    /// Why the last reading came back short, in a sentence.
    var problem: String?

    var isInstalled: Bool {
        if case .installed = install { return true }
        return false
    }

    var running: [BrigSandbox] { sandboxes.filter(\.isRunning) }

    func sandbox(withId id: String) -> BrigSandbox? {
        sandboxes.first { $0.sandbox == id }
    }
}

/// One brig session and the sandbox behind it.
struct BrigSandbox: Identifiable, Equatable {
    let ref: String
    let agent: String?
    /// The hull instance id, `brig-claude-code`.
    let sandbox: String?
    /// `running`, `stopped`, or whatever brig says.
    let state: String
    let workspace: String?

    var home: String?
    var ephemeral: Bool?
    var plan: BrigPlan?
    var instance: HullInstance?
    var image: HullImage?
    var ports: [String] = []
    var network: NetworkSpec?
    var guest: GuestReport?
    var sessions: [GuestSession] = []
    var account: AgentAccount?

    var id: String { ref }
    var isRunning: Bool { state.lowercased() == "running" }
    var agentTool: Tool? { Brig.tool(forAgent: agent ?? Brig.agent(ofRef: ref)) }
    var agentName: String { Brig.displayName(forAgent: agent ?? Brig.agent(ofRef: ref)) }

    /// The project the sandbox was started on, when it was started on one:
    /// brig's workspace, unless that is only the guest home.
    var project: String? {
        guard let workspace, !workspace.isEmpty, workspace != home else { return nil }
        return workspace
    }
}

/// `brig plan <ref>`: what a run of this sandbox gets. Read with
/// `JSONSerialization` and every field optional — the API is `v1alpha1`, and a
/// renamed field should cost Corral one line of the tab, not the whole tab.
struct BrigPlan: Equatable {
    struct Mount: Equatable, Hashable {
        let host: String
        let guest: String?
        let mode: String?
    }

    struct Credential: Equatable, Identifiable {
        let name: String
        let delivery: String?
        let secret: String?
        let required: Bool
        let state: String?
        let reason: String?

        var id: String { name }
        var isResolved: Bool {
            guard let state = state?.lowercased() else { return false }
            return state == "resolved" || state == "ok" || state == "present"
        }
    }

    var isolation: String?
    var backend: String?
    var home: Mount?
    var project: Mount?
    var imageRef: String?
    var verifyMode: String?
    var verifyPolicy: String?
    var network: String?
    var posture: String?
    var ports: [String] = []
    var policies: [String] = []
    var noPolicy = false
    var credentials: [Credential] = []
    var memoryMiB: Int?
    var cpus: Int?
    var skills: [String] = []

    static func parse(_ data: Data) -> BrigPlan? {
        guard let fields = BrigJSON.data(data) as? [String: Any] else { return nil }
        var plan = BrigPlan()
        plan.isolation = fields["isolation"] as? String
        plan.backend = (fields["runtime"] as? [String: Any])?["backend"] as? String
        plan.home = mount(fields["home"])
        plan.project = mount(fields["project"])
        let image = fields["image"] as? [String: Any]
        plan.imageRef = image?["ref"] as? String
        let verify = fields["verify"] as? [String: Any]
        plan.verifyMode = verify?["mode"] as? String
        plan.verifyPolicy = verify?["policy"] as? String
        plan.network = fields["network"] as? String
        plan.posture = fields["posture"] as? String
        plan.ports = BrigJSON.summaries(fields["ports"])
        plan.policies = BrigJSON.summaries(fields["policies"])
        plan.skills = BrigJSON.summaries(fields["skills"])
        plan.noPolicy = (fields["noPolicy"] as? Bool) ?? plan.policies.isEmpty
        let limits = fields["limits"] as? [String: Any]
        plan.memoryMiB = limits?["mem"] as? Int
        plan.cpus = limits?["cpus"] as? Int
        plan.credentials = (fields["credentials"] as? [[String: Any]] ?? []).compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            return Credential(
                name: name,
                delivery: item["delivery"] as? String,
                secret: item["secret"] as? String,
                required: (item["required"] as? Bool) ?? false,
                state: item["state"] as? String,
                reason: item["reason"] as? String
            )
        }
        return plan
    }

    private static func mount(_ value: Any?) -> Mount? {
        guard let fields = value as? [String: Any], let host = fields["host"] as? String else {
            return nil
        }
        return Mount(host: host, guest: fields["guest"] as? String, mode: fields["mode"] as? String)
    }
}

/// hull's own record of a VM: `~/.hull/store/instances/<id>/state.json`, the
/// same document `hull inspect` prints.
struct HullInstance: Equatable {
    let id: String
    let pid: Int?
    let status: String?
    let startTime: Date?
    let ip: String?
    let mac: String?
    let backend: String?
    let imageDigest: String?
    let memoryMiB: Int?
    let cpus: Int?

    static func read(id: String, store: URL = Brig.hullStore) -> HullInstance? {
        let url = store.appendingPathComponent("instances/\(id)/state.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data, id: id)
    }

    static func parse(_ data: Data, id: String) -> HullInstance? {
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let command = fields["cmdLine"] as? [String] ?? []
        return HullInstance(
            id: (fields["id"] as? String) ?? id,
            pid: fields["pid"] as? Int,
            status: fields["status"] as? String,
            startTime: BrigJSON.date(fields["startTime"]),
            ip: fields["ip"] as? String,
            mac: fields["mac"] as? String,
            backend: fields["backend"] as? String,
            imageDigest: fields["imageDigest"] as? String,
            memoryMiB: BrigHostProcess.value(of: "--mem-mib", in: command).flatMap(Int.init),
            cpus: BrigHostProcess.value(of: "--cpus", in: command).flatMap(Int.init)
        )
    }
}

/// A pulled image: `~/.hull/store/images/<digest>/image.json`.
struct HullImage: Equatable, Identifiable {
    let ref: String
    let digest: String
    let size: Int64?
    let pulledAt: Date?
    let version: String?
    let platform: String?
    let source: String?

    var id: String { digest }

    /// `ghcr.io/brig-sh/claude-code-stock`, without the tag or the digest.
    var repository: String {
        var name = ref
        if let at = name.firstIndex(of: "@") { name = String(name[..<at]) }
        if let colon = name.lastIndex(of: ":"), !name[colon...].contains("/") {
            name = String(name[..<colon])
        }
        return name
    }

    var shortDigest: String {
        let hex = digest.replacingOccurrences(of: "sha256:", with: "")
        return String(hex.prefix(12))
    }

    static func readAll(store: URL = Brig.hullStore) -> [HullImage] {
        let dir = store.appendingPathComponent("images")
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else { return [] }
        return entries
            .compactMap { try? Data(contentsOf: $0.appendingPathComponent("image.json")) }
            .compactMap(parse)
            .sorted { ($0.pulledAt ?? .distantPast) > ($1.pulledAt ?? .distantPast) }
    }

    static func parse(_ data: Data) -> HullImage? {
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ref = fields["ref"] as? String,
              let digest = fields["digest"] as? String
        else { return nil }
        let labels = fields["labels"] as? [String: Any] ?? [:]
        return HullImage(
            ref: ref,
            digest: digest,
            size: (fields["size"] as? NSNumber)?.int64Value,
            pulledAt: BrigJSON.date(fields["pulledAt"]),
            version: labels["org.opencontainers.image.version"] as? String,
            platform: fields["platform"] as? String,
            source: labels["org.opencontainers.image.source"] as? String
        )
    }
}

/// `~/.brig/sandbox-<id>.spec`: the sandbox network's subnet, gateway and
/// whether its way out is filtered.
struct NetworkSpec: Equatable {
    var subnet: String?
    var gateway: String?
    /// `unfiltered`, or how it is filtered.
    var egress: String?

    static func read(sandbox: String, directory: URL = Brig.stateDirectory) -> NetworkSpec? {
        let url = directory.appendingPathComponent("sandbox-\(sandbox).spec")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(text)
    }

    static func parse(_ text: String) -> NetworkSpec {
        var spec = NetworkSpec()
        var bare: [String] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if let eq = trimmed.firstIndex(of: "=") {
                let key = trimmed[..<eq], value = String(trimmed[trimmed.index(after: eq)...])
                switch key {
                case "subnet": spec.subnet = value
                case "gateway": spec.gateway = value
                case "egress": spec.egress = value
                default: break
                }
            } else {
                bare.append(trimmed)
            }
        }
        if spec.egress == nil, !bare.isEmpty { spec.egress = bare.joined(separator: ", ") }
        return spec
    }
}

/// The parts of brig that are not one sandbox's: the binaries, the store,
/// the agents it can run and what `brig doctor` thinks of the host.
struct BrigRuntime: Equatable {
    struct Profile: Equatable, Identifiable {
        let name: String
        let aliases: [String]
        let kind: String?
        let image: String?
        let builtIn: Bool
        let unpublished: Bool
        let reserved: Bool
        var id: String { name }
    }

    struct Finding: Equatable, Identifiable {
        let name: String
        let state: String
        let finding: String
        var id: String { name }
        var isOK: Bool { state.lowercased() == "ok" }
        /// `--` is brig's "not applicable / not started"; only `fail`-like
        /// states are problems.
        var isProblem: Bool {
            let s = state.lowercased()
            return s != "ok" && s != "--" && s != "-"
        }
    }

    var brigVersion: String?
    var hullPath: String?
    var hullVersion: String?
    var kernel: String?
    var assetsVersion: String?
    var storeBytes: Int64?
    var images: [HullImage] = []
    var profiles: [Profile] = []
    var doctor: [Finding] = []
}

// ─ JSON helpers ─────────────────────────────────────────────────────────────

enum BrigJSON {
    /// The `data` of brig's envelope: `{"apiVersion", "kind", "data"}`.
    static func data(_ bytes: Data) -> Any? {
        guard let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            return nil
        }
        return root["data"]
    }

    /// A list of things whose shape Corral does not know, each as one line.
    static func summaries(_ value: Any?) -> [String] {
        guard let items = value as? [Any] else { return [] }
        return items.compactMap(summary)
    }

    static func summary(_ item: Any) -> String? {
        if let text = item as? String { return text }
        if let number = item as? NSNumber { return number.stringValue }
        guard let fields = item as? [String: Any] else { return nil }
        // A port: `3000 → 3000/tcp`.
        let guest = fields["guest"] ?? fields["guestPort"] ?? fields["port"]
        let host = fields["host"] ?? fields["hostPort"]
        if let guest {
            let proto = (fields["proto"] ?? fields["protocol"]).map { "/\($0)" } ?? ""
            if let host { return "\(host) → \(guest)\(proto)" }
            return "\(guest)\(proto)"
        }
        if let name = fields["name"] as? String { return name }
        return fields.keys.sorted().map { "\($0)=\(fields[$0] ?? "")" }.joined(separator: " ")
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain = ISO8601DateFormatter()

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String, !text.hasPrefix("0001-") else { return nil }
        return fractional.date(from: text) ?? plain.date(from: text)
    }
}

// ─ Running brig ─────────────────────────────────────────────────────────────

/// Runs brig's and hull's own commands, read-only ones only, with nothing on
/// stdin and a deadline: a CLI that wanted to ask something would otherwise
/// wait for an answer from a terminal Corral does not have.
enum BrigCommand {
    struct Result {
        let status: Int32
        let output: Data
        var text: String { String(decoding: output, as: UTF8.self) }
    }

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 6) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        // Corral reading brig every few seconds is not someone using brig.
        // brig and hull both honour this for the one invocation, ahead of
        // whatever answer is recorded, and write nothing down — so a user who
        // turned telemetry on is not counted once per refresh. A shell opened
        // from Corral (`BrigTerminal`) is the user's own, and follows their
        // setting.
        environment["DO_NOT_TRACK"] = "1"
        process.environment = environment
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return Result(status: process.terminationStatus, output: data)
    }
}

/// Opens a brig command in Terminal: a shell in the sandbox, its log.
///
/// Through a `.command` file rather than AppleScript, so Corral never asks for
/// permission to control Terminal. The file holds one `exec` of brig with
/// fixed, quoted arguments; the ref has been checked against brig's own
/// alphabet before it gets here.
enum BrigTerminal {
    static func open(brig: String, arguments: [String]) -> Bool {
        guard arguments.allSatisfy({ !$0.contains("'") && !$0.contains("\n") }) else { return false }
        let quoted = ([brig] + arguments).map { "'\($0)'" }.joined(separator: " ")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Corral", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "brig-" + arguments.joined(separator: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "@", with: "_")
        let file = dir.appendingPathComponent("\(name).command")
        let script = "#!/bin/sh\nexec \(quoted)\n"
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            return false
        }
        return NSWorkspace.shared.open(file)
    }
}

// ─ The monitor ──────────────────────────────────────────────────────────────

/// Keeps `BrigSnapshot` current, off the main thread and only while someone
/// is looking.
///
/// The agent list itself needs none of this: it recognises brig's processes
/// from their arguments. What this adds — the guest's processes, the account,
/// the network, the plan — costs a subprocess or two per sandbox, so it runs
/// only while Corral's window is open, every few seconds for the guest and
/// less often for the rest. With the window closed Corral only checks, now and
/// then, whether brig is installed at all.
@MainActor
final class BrigMonitor: ObservableObject {
    @Published private(set) var snapshot = BrigSnapshot()
    /// Refs being stopped right now, so their button can say so.
    @Published private(set) var stopping: Set<String> = []

    /// Set while the main window is open.
    var watching = false {
        didSet { if watching && !oldValue { tick(force: true) } }
    }

    static let guestInterval: TimeInterval = 5
    static let fullInterval: TimeInterval = 15
    static let slowInterval: TimeInterval = 300
    static let installInterval: TimeInterval = 60

    private let collector = BrigCollector()
    private let queue = DispatchQueue(label: "com.popyapp.corral.brig", qos: .utility)
    private var busy = false
    private var lastInstall = Date.distantPast
    private var lastFull = Date.distantPast
    private var lastGuest = Date.distantPast
    private var lastSlow = Date.distantPast
    /// Set by the test seam: a fixed reading that nothing replaces.
    private var frozen = false

    init() {}

    #if DEBUG
    /// Test seam: a fixed reading, and nothing read from the machine.
    init(snapshotForTesting snapshot: BrigSnapshot) {
        self.snapshot = snapshot
        frozen = true
    }
    #endif

    var brigPath: String? {
        if case .installed(let path) = snapshot.install { return path }
        return nil
    }

    /// Called on every refresh of the agent list. Decides whether anything is
    /// due, and if so does it on its own queue.
    func tick(force: Bool = false) {
        guard !busy, !frozen else { return }
        let now = Date()
        let installDue = force || now.timeIntervalSince(lastInstall) >= Self.installInterval
            || snapshot.install == .checking
        let fullDue = watching && (force || now.timeIntervalSince(lastFull) >= Self.fullInterval)
        let guestDue = watching && (fullDue || now.timeIntervalSince(lastGuest) >= Self.guestInterval)
            && !snapshot.running.isEmpty
        let slowDue = watching && (force || now.timeIntervalSince(lastSlow) >= Self.slowInterval)
        guard installDue || fullDue || guestDue || slowDue else { return }

        busy = true
        if installDue { lastInstall = now }
        if fullDue { lastFull = now }
        if guestDue || fullDue { lastGuest = now }
        if slowDue { lastSlow = now }

        let previous = snapshot
        let collector = collector
        queue.async { [weak self] in
            let next = collector.collect(
                previous: previous, full: fullDue, guest: guestDue || fullDue, slow: slowDue
            )
            DispatchQueue.main.async {
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.busy = false
                    if next != self.snapshot { self.snapshot = next }
                }
            }
        }
    }

    func refreshNow() { tick(force: true) }

    /// `brig stop <ref>`: stop the sandbox and keep it. The only way Corral
    /// stops one — signalling the VM directly would leave brig's own records
    /// saying it is still running.
    func stop(ref: String, completion: @escaping (_ ok: Bool, _ message: String) -> Void) {
        guard let brig = brigPath, Brig.isValidRef(ref), !stopping.contains(ref) else {
            completion(false, "brig is not available to stop \(ref)")
            return
        }
        stopping.insert(ref)
        queue.async { [weak self] in
            let result = BrigCommand.run(brig, ["stop", ref], timeout: 90)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.stopping.remove(ref)
                    let ok = result?.status == 0
                    completion(ok, ok ? "Stopped sandbox \(ref)" : "brig could not stop \(ref)")
                    self?.refreshNow()
                }
            }
        }
    }

    func openShell(ref: String) -> Bool {
        guard let brig = brigPath, Brig.isValidRef(ref) else { return false }
        return BrigTerminal.open(brig: brig, arguments: ["sh", ref])
    }

    func openLog(ref: String) -> Bool {
        guard let brig = brigPath, Brig.isValidRef(ref) else { return false }
        return BrigTerminal.open(brig: brig, arguments: ["logs", ref, "--follow"])
    }
}

/// The reading itself, on the monitor's queue. Holds the caches that make the
/// repeated readings cheap.
///
/// Unchecked because it is only ever touched from that one serial queue, and
/// the monitor never starts a reading while one is running.
final class BrigCollector: @unchecked Sendable {
    private var plans: [String: BrigPlan] = [:]
    private var accounts: [String: (modified: Date?, account: AgentAccount?)] = [:]

    func collect(previous: BrigSnapshot, full: Bool, guest: Bool, slow: Bool) -> BrigSnapshot {
        var next = previous
        guard let brig = Brig.executable(named: "brig") else {
            return BrigSnapshot(install: .missing, updatedAt: Date())
        }
        // Found, or found again. What else is read is still up to the caller:
        // with the window closed this is the whole reading, and the window
        // opening asks for the rest.
        next.install = .installed(path: brig)

        if slow {
            next.runtime = runtime(brig: brig)
            next.hostClaudeAccount = AgentAccount.hostClaude()
        }

        if full {
            next.problem = nil
            if let listed = list(brig: brig) {
                next.sandboxes = listed.map { entry in
                    var sandbox = entry
                    let old = previous.sandboxes.first { $0.ref == entry.ref }
                    sandbox.guest = old?.guest
                    return details(for: sandbox, brig: brig)
                }
            } else {
                next.problem = "brig ls did not answer"
            }
            next.updatedAt = Date()
        }

        if guest, let hull = next.runtime?.hullPath ?? Brig.executable(named: "hull") {
            for index in next.sandboxes.indices where next.sandboxes[index].isRunning {
                guard let id = next.sandboxes[index].sandbox else { continue }
                if let report = probe(hull: hull, instance: id) {
                    next.sandboxes[index].guest = report
                }
                if let home = next.sandboxes[index].home {
                    next.sandboxes[index].sessions = GuestSession.readClaude(home: home)
                }
            }
            if !full { next.updatedAt = Date() }
        }
        return next
    }

    // ─ Pieces ───────────────────────────────────────────────────────────────

    private func list(brig: String) -> [BrigSandbox]? {
        guard let result = BrigCommand.run(brig, ["--json", "ls"]), result.status == 0,
              let data = BrigJSON.data(result.output) as? [String: Any]
        else { return nil }
        let registry = BrigRegistry().entries
        let entries = data["sandboxes"] as? [[String: Any]] ?? []
        return entries.compactMap { item in
            guard let ref = item["ref"] as? String else { return nil }
            let sandbox = item["sandbox"] as? String
            let known = registry.first { $0.ref == ref }
            var result = BrigSandbox(
                ref: ref,
                agent: item["agent"] as? String,
                sandbox: sandbox ?? known?.sandbox,
                state: (item["state"] as? String) ?? "unknown",
                workspace: item["workspace"] as? String
            )
            result.home = known?.home
            result.ephemeral = known?.ephemeral
            return result
        }
    }

    private func details(for input: BrigSandbox, brig: String) -> BrigSandbox {
        var sandbox = input
        if Brig.isValidRef(sandbox.ref) {
            if let result = BrigCommand.run(brig, ["--json", "plan", sandbox.ref]),
               let plan = BrigPlan.parse(result.output) {
                plans[sandbox.ref] = plan
            }
            sandbox.plan = plans[sandbox.ref]
            if sandbox.isRunning,
               let result = BrigCommand.run(brig, ["--json", "network", "ls", sandbox.ref]),
               let data = BrigJSON.data(result.output) as? [String: Any] {
                sandbox.ports = BrigJSON.summaries(data["ports"])
            }
        }
        if sandbox.home == nil { sandbox.home = sandbox.plan?.home?.host }
        if let id = sandbox.sandbox {
            sandbox.instance = HullInstance.read(id: id)
            sandbox.network = NetworkSpec.read(sandbox: id)
            if let digest = sandbox.instance?.imageDigest {
                sandbox.image = HullImage.readAll().first { $0.digest == digest }
            }
        }
        if let home = sandbox.home {
            sandbox.account = account(agent: sandbox.agent, home: home)
            sandbox.sessions = GuestSession.readClaude(home: home)
        }
        return sandbox
    }

    /// Re-read only when the config file changed; Claude Code's is ~100 KB.
    private func account(agent: String?, home: String) -> AgentAccount? {
        let candidates = [".claude/.claude.json", ".claude.json", ".codex/auth.json",
                          ".gemini/google_accounts.json"]
            .map { URL(fileURLWithPath: home).appendingPathComponent($0).path }
        let modified = candidates.compactMap {
            (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }.max()
        let key = "\(agent ?? "")|\(home)"
        if let cached = accounts[key], cached.modified == modified { return cached.account }
        let account = AgentAccount.read(agent: agent, home: home)
        accounts[key] = (modified, account)
        return account
    }

    private func probe(hull: String, instance: String) -> GuestReport? {
        guard Brig.isValidRef(instance) else { return nil }
        guard let result = BrigCommand.run(
            hull, ["exec", instance, "--", "sh", "-c", GuestReport.probeScript], timeout: 4
        ), result.status == 0 else { return nil }
        return GuestReport.parse(result.text)
    }

    private func runtime(brig: String) -> BrigRuntime {
        var runtime = BrigRuntime()
        if let result = BrigCommand.run(brig, ["--json", "version"]),
           let data = BrigJSON.data(result.output) as? [String: Any] {
            runtime.brigVersion = data["version"] as? String
        }
        runtime.hullPath = Brig.executable(named: "hull")
        if let hull = runtime.hullPath, let result = BrigCommand.run(hull, ["version"]) {
            // `hull v0.2.0 (d0eab08, …)`
            runtime.hullVersion = result.text.split(separator: " ").dropFirst().first.map(String.init)
        }
        if let result = BrigCommand.run(brig, ["--json", "agent", "ls"]),
           let items = BrigJSON.data(result.output) as? [[String: Any]] {
            runtime.profiles = items.compactMap { item in
                guard let name = item["name"] as? String else { return nil }
                return BrigRuntime.Profile(
                    name: name,
                    aliases: item["aliases"] as? [String] ?? [],
                    kind: item["kind"] as? String,
                    image: item["image"] as? String,
                    builtIn: (item["builtIn"] as? Bool) ?? false,
                    unpublished: (item["unpublished"] as? Bool) ?? false,
                    reserved: (item["reserved"] as? Bool) ?? false
                )
            }
        }
        // `doctor` exits non-zero when anything is short of ok, and still
        // prints its findings: the output is read whatever the status.
        if let result = BrigCommand.run(brig, ["--json", "doctor"]),
           let items = BrigJSON.data(result.output) as? [[String: Any]] {
            runtime.doctor = items.compactMap { item in
                guard let name = item["name"] as? String else { return nil }
                return BrigRuntime.Finding(
                    name: name,
                    state: (item["state"] as? String) ?? "",
                    finding: (item["finding"] as? String) ?? ""
                )
            }
        }
        let store = Brig.hullStore
        if let data = try? Data(contentsOf: store.appendingPathComponent("assets/bundle.json")),
           let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            runtime.assetsVersion = fields["version"] as? String
            runtime.kernel = (fields["kernel"] as? [String: Any])?["version"] as? String
        }
        runtime.images = HullImage.readAll(store: store)
        // The store is a sparse disk image; what it takes is what is allocated.
        let image = store.deletingLastPathComponent().appendingPathComponent("hull-store.sparseimage")
        if let values = try? image.resourceValues(forKeys: [.totalFileAllocatedSizeKey]),
           let size = values.totalFileAllocatedSize {
            runtime.storeBytes = Int64(size)
        }
        return runtime
    }
}
