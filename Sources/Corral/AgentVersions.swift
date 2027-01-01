import AppKit
import Combine
import Foundation

/// How a running agent's version stands against two others: the newest copy
/// on this Mac, and the newest the publisher has released.
///
/// Two different gaps, and they ask for different things. An agent behind the
/// newest copy on this Mac started before an update landed, and a restart
/// fixes it. An agent level with this Mac but behind the release is on a Mac
/// that has not updated yet. The first is visible from files. The second is
/// too for Codex, whose own update check leaves its answer on disk; for the
/// rest it needs the publisher's answer, so it waits for a yes, like the
/// update check.
///
/// The pure parts — ordering versions, reading each answer, the rule itself —
/// live here; `AgentVersionChecker` holds the state and the dialog.
enum AgentVersions {

    /// Absent until the question has been answered, so "never asked" and "no"
    /// stay two different things.
    static let settingKey = "checksAgentVersions"
    static let lastCheckedKey = "agentVersionsLastChecked"
    static let releasesKey = "agentVersionsReleased"

    /// Claude Code ships most days, so a day-old answer is often already behind.
    static let interval: TimeInterval = 6 * 60 * 60
    /// Past this an answer says nothing about today: a Mac that has been
    /// offline for days would otherwise keep calling an old release the latest.
    static let maxAge: TimeInterval = 2 * 24 * 60 * 60
    static let timeout: TimeInterval = 15

    enum Freshness: Equatable {
        /// The publisher's latest release, or newer.
        case latest
        /// The newest copy on this Mac, but a newer release is out.
        case newestInstalled
        /// A newer copy is already on this Mac; this one started before it.
        case older
    }

    /// What a publisher said is its latest release, and when that was learnt.
    struct Release: Codable, Equatable {
        let version: String
        let at: Date
    }

    /// The rule. Nil when it cannot be said — no release known, or versions
    /// that do not order — and then the row keeps the colour it always had.
    ///
    /// `installed` is every copy on this Mac. The running one counts too, so
    /// an agent whose own directory was already pruned is still measured
    /// against what is left rather than against nothing.
    static func freshness(running: String, installed: [String], released: String?) -> Freshness? {
        guard let released, let order = compare(running, released) else { return nil }
        if order != .orderedAscending { return .latest }
        let newerOnDisk = installed.contains { compare($0, running) == .orderedDescending }
        return newerOnDisk ? .older : .newestInstalled
    }

    /// Orders the version shapes the agents use: `2.1.358`, Cursor's dated
    /// builds, `2026.12.23-045d656`, and pre-releases such as
    /// `0.181.0-alpha.22`. The numbers decide; a suffix only has to match.
    /// Two builds of one day with different suffixes cannot be put in order,
    /// and neither can anything that is not numbers, so both are nil rather
    /// than a guess.
    static func compare(_ a: String, _ b: String) -> ComparisonResult? {
        guard let lhs = parse(a), let rhs = parse(b) else { return nil }
        for i in 0..<max(lhs.numbers.count, rhs.numbers.count) {
            let l = i < lhs.numbers.count ? lhs.numbers[i] : 0
            let r = i < rhs.numbers.count ? rhs.numbers[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        switch (lhs.build, rhs.build) {
        case let (ls?, rs?):
            return ls == rs ? .orderedSame : nil
        // A pre-release comes before the release of the same number:
        // `0.181.0-alpha.22` is not yet `0.181.0`. Any other suffix — a
        // build hash — says nothing about order.
        case let (ls?, nil):
            return isPreRelease(ls) ? .orderedAscending : .orderedSame
        case let (nil, rs?):
            return isPreRelease(rs) ? .orderedDescending : .orderedSame
        case (nil, nil):
            return .orderedSame
        }
    }

    private static func isPreRelease(_ suffix: String) -> Bool {
        suffix.range(of: #"^(alpha|beta|rc|preview|nightly|next|canary)"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isVersion(_ text: String) -> Bool { parse(text) != nil }

    private static func parse(_ text: String) -> (numbers: [Int], build: String?)? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        var build: String?
        if let dash = text.firstIndex(of: "-") {
            build = String(text[text.index(after: dash)...])
            text = String(text[..<dash])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard !parts.isEmpty, numbers.count == parts.count else { return nil }
        return (numbers, build?.isEmpty == true ? nil : build)
    }

    // ─ Sources ──────────────────────────────────────────────────────────────

    /// One agent whose version Corral can measure: where its copies live on
    /// this Mac, and where its latest release is learnt.
    struct Source {
        enum Lookup {
            /// The agent's own update check left its answer in a file.
            /// Reading it sends nothing, so it needs no yes.
            case file((_ home: URL) -> Release?)
            /// Only the publisher knows: one request, after a yes.
            case remote(URL, (Data, _ claudeChannel: String) -> String?)
        }

        let tool: Tool
        /// Every copy on this Mac, by version.
        let installed: (_ home: URL) -> [String]
        let lookup: Lookup

        var endpoint: URL? {
            if case .remote(let url, _) = lookup { return url }
            return nil
        }

        var isRemote: Bool { endpoint != nil }
        var host: String { endpoint?.host ?? "" }

        func isInstalled(home: URL) -> Bool { !installed(home).isEmpty }
    }

    static let sources: [Source] = [
        // The dist-tags the native installer and npm both follow: `latest`,
        // and `stable`, a week or so behind, for people who chose it.
        Source(
            tool: .claudeCode,
            installed: { versionFolders(in: $0.appendingPathComponent(".local/share/claude/versions")) },
            lookup: .remote(
                URL(string: "https://registry.npmjs.org/-/package/@anthropic-ai/claude-code/dist-tags")!,
                { data, channel in claudeRelease(fromDistTags: data, channel: channel) })
        ),
        // Cursor publishes no version endpoint; its install script names the
        // build it downloads, and that script is what installs the CLI.
        Source(
            tool: .cursorAgent,
            installed: { versionFolders(in: $0.appendingPathComponent(".local/share/cursor-agent/versions")) },
            lookup: .remote(
                URL(string: "https://cursor.com/install")!,
                { data, _ in String(data: data, encoding: .utf8).flatMap(cursorRelease(fromInstallScript:)) })
        ),
        // Codex checks for itself, every twenty hours while it runs, against
        // the source that matches how it was installed — Homebrew's cask for a
        // Homebrew copy, GitHub's latest release otherwise — and writes down
        // what it found.
        Source(
            tool: .codex,
            installed: { codexInstalled(home: $0) },
            lookup: .file { home in
                FileManager.default.contents(atPath: home.appendingPathComponent(".codex/version.json").path)
                    .flatMap(codexRelease(fromVersionFile:))
            }
        ),
        // The manifest of the newest release, from the host Kiro CLI's own
        // updater reads. The full index beside it is 1.7 MB; this is 8 KB.
        Source(
            tool: .kiroCLI,
            installed: { home in
                kiroInstalled(apps: [
                    "/Applications/Kiro CLI.app",
                    home.appendingPathComponent("Applications/Kiro CLI.app").path,
                ])
            },
            lookup: .remote(
                URL(string: "https://desktop-release.q.us-east-1.amazonaws.com/latest/manifest.json")!,
                { data, _ in kiroRelease(fromManifest: data) })
        ),
    ]

    static func source(for tool: Tool) -> Source? { sources.first { $0.tool == tool } }

    // ─ What is on this Mac ──────────────────────────────────────────────────

    /// One folder per installed copy, named by its version — the shape that
    /// also gives the running version away in the executable path. Hidden
    /// entries and anything that is not a version, a lock file or a
    /// half-finished download, are left out.
    static func versionFolders(in directory: URL, rename: (String) -> String = { $0 }) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.map(rename).filter(isVersion)
    }

    /// Every Codex on this Mac, however it was installed. A Mac can carry more
    /// than one — a Homebrew copy and an npm one — and the newest of them is
    /// what an agent is measured against.
    static func codexInstalled(home: URL, prefixes: [String] = ["/opt/homebrew", "/usr/local"]) -> [String] {
        let packages = home.appendingPathComponent(".codex/packages")
        var versions = ["standalone", "app-server-daemon"].flatMap {
            versionFolders(
                in: packages.appendingPathComponent("\($0)/releases"), rename: strippingTargetTriple)
        }
        for prefix in prefixes {
            let root = URL(fileURLWithPath: prefix)
            versions += versionFolders(in: root.appendingPathComponent("Caskroom/codex"))
            versions += versionFolders(
                in: root.appendingPathComponent("Cellar/codex"), rename: strippingHomebrewRevision)
        }
        var packageDirectories = prefixes.map { "\($0)/lib/node_modules/@openai/codex" } + [
            home.appendingPathComponent(".npm-global/lib/node_modules/@openai/codex").path,
            home.appendingPathComponent(".bun/install/global/node_modules/@openai/codex").path,
            home.appendingPathComponent("Library/pnpm/global/5/node_modules/@openai/codex").path,
        ]
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        for node in (try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? [] {
            packageDirectories.append(nvm.appendingPathComponent("\(node)/lib/node_modules/@openai/codex").path)
        }
        versions += packageDirectories.compactMap(npmPackageVersion(atDirectory:))
        return versions
    }

    /// Kiro CLI is one app bundle, updated in place, so its copy on this Mac
    /// is whatever the bundle says now.
    static func kiroInstalled(apps: [String]) -> [String] {
        apps.compactMap { ToolCatalog.shortVersion(ofInfoPlist: $0 + "/Contents/Info.plist") }.filter(isVersion)
    }

    /// The `version` in an npm package's manifest. npm installs Codex's binary
    /// as a second package whose version names the platform,
    /// `0.180.0-darwin-arm64`; that part is not the version.
    static func npmPackageVersion(atDirectory directory: String) -> String? {
        guard let data = FileManager.default.contents(atPath: directory + "/package.json"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String
        else { return nil }
        let bare = version.replacingOccurrences(
            of: #"-(darwin|linux|win32)-(arm64|x64)$"#, with: "", options: .regularExpression)
        return isVersion(bare) ? bare : nil
    }

    /// `0.180.0-aarch64-apple-darwin` → `0.180.0`: the standalone installer
    /// names each release folder by version and target.
    static func strippingTargetTriple(_ folder: String) -> String {
        folder.replacingOccurrences(
            of: #"-(aarch64|x86_64|arm64)-(apple-darwin|unknown-linux-(musl|gnu))$"#,
            with: "", options: .regularExpression)
    }

    /// `0.180.0_1` → `0.180.0`: Homebrew's revision of the same release.
    static func strippingHomebrewRevision(_ folder: String) -> String {
        folder.replacingOccurrences(of: #"_[0-9]+$"#, with: "", options: .regularExpression)
    }

    // ─ Publishers' answers ──────────────────────────────────────────────────

    /// npm's dist-tags for Claude Code: `{"latest": "2.1.358", "stable": …}`.
    /// The channel the person chose in Claude Code decides which one is
    /// "the latest" for them; a channel npm does not list falls back to
    /// `latest`.
    static func claudeRelease(fromDistTags data: Data, channel: String) -> String? {
        guard let tags = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let version = (tags[channel] as? String) ?? (tags["latest"] as? String)
        return version.flatMap { isVersion($0) ? $0 : nil }
    }

    /// `autoUpdatesChannel` from Claude Code's settings: `stable`, or the
    /// default, `latest`.
    static func claudeChannel(settings: Data?) -> String {
        guard let settings,
              let object = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
              let channel = object["autoUpdatesChannel"] as? String,
              channel == "stable"
        else { return "latest" }
        return channel
    }

    /// The build Cursor's install script downloads:
    /// `downloads.cursor.com/lab/2026.12.23-045d656/${OS}/…`. More than one
    /// build named, which the script has never done, gives the newest.
    static func cursorRelease(fromInstallScript text: String) -> String? {
        let pattern = #"downloads\.cursor\.com/lab/([0-9]{4}\.[0-9]{2}\.[0-9]{2}-[0-9a-f]+)/"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        let builds = regex.matches(in: text, range: range).compactMap { match -> String? in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
        return builds.max { compare($0, $1) == .orderedAscending }
    }

    /// Codex's `~/.codex/version.json`:
    /// `{"latest_version": "0.180.0", "last_checked_at": "2026-12-24T…Z"}`.
    /// The release is only as fresh as Codex's last look, so that is its date.
    static func codexRelease(fromVersionFile data: Data) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["latest_version"] as? String, isVersion(version),
              let stamp = object["last_checked_at"] as? String,
              let at = internetDate(stamp)
        else { return nil }
        return Release(version: version, at: at)
    }

    /// Kiro's release manifest: `{"version": "3.14.0", "packages": [...]}`.
    /// Counted only when it carries a build for the Mac on the stable channel,
    /// which is what Kiro CLI's updater would install here.
    static func kiroRelease(fromManifest data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String, isVersion(version),
              let packages = object["packages"] as? [[String: Any]],
              packages.contains(where: {
                  $0["os"] as? String == "macos" && ($0["channel"] as? String ?? "stable") == "stable"
              })
        else { return nil }
        return version
    }

    /// RFC 3339 as Rust's chrono writes it, with up to nine digits of
    /// fractional seconds — more than `ISO8601DateFormatter` will take — so
    /// the fraction is dropped first.
    private static func internetDate(_ text: String) -> Date? {
        let whole = text.replacingOccurrences(of: #"\.[0-9]+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: whole)
    }
}

/// The switch, the check and what it found.
@MainActor
final class AgentVersionChecker: ObservableObject {
    static let shared = AgentVersionChecker()

    enum Status: Equatable {
        case idle
        case checking
        case checked(at: Date)
        case failed(String, at: Date)
    }

    typealias Release = AgentVersions.Release

    /// Nil until asked. Covers only what needs the network; an answer an
    /// agent left on disk is read either way.
    @Published private(set) var isEnabled: Bool?
    @Published private(set) var status: Status = .idle
    /// What the publishers said — kept per agent, so one host that failed
    /// does not make another's answer look fresher than it is.
    @Published private(set) var releases: [Tool: Release] = [:]

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var timer: Timer?
    private var pending = 0
    private var failures: [String] = []
    /// Which round of requests is current. Turning the check off and on again
    /// while answers are out starts a new round, and the old answers must not
    /// count towards it.
    private var round = 0

    /// What is on disk changes only when an agent updates, while rows ask on
    /// every refresh, so it is read again at most every half minute.
    private var installed: [Tool: [String]] = [:]
    private var onDisk: [Tool: Release] = [:]
    private var diskReadAt: Date?

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = AgentVersions.timeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: AgentVersions.settingKey) == nil
            ? nil : defaults.bool(forKey: AgentVersions.settingKey)
        if isEnabled == true { releases = Self.loadReleases() }
    }

    // ─ The rule, for a row ──────────────────────────────────────────────────

    /// Nil whenever the colour should stay as it was: an agent Corral cannot
    /// measure, a release nobody may ask for, or an answer too old to trust.
    func freshness(tool: Tool, version: String?, now: Date = Date()) -> AgentVersions.Freshness? {
        guard let version, let release = trustedRelease(of: tool, now: now) else { return nil }
        return AgentVersions.freshness(
            running: version, installed: readDisk(now: now).installed[tool] ?? [], released: release.version)
    }

    func release(of tool: Tool) -> String? { trustedRelease(of: tool, now: Date())?.version }

    /// The newest copy on this Mac, for the row's tooltip.
    func newestInstalled(of tool: Tool) -> String? {
        (readDisk(now: Date()).installed[tool] ?? []).max { AgentVersions.compare($0, $1) == .orderedAscending }
    }

    private func trustedRelease(of tool: Tool, now: Date) -> Release? {
        guard let source = AgentVersions.source(for: tool) else { return nil }
        let release: Release?
        switch source.lookup {
        case .file:
            release = readDisk(now: now).onDisk[tool]
        case .remote:
            release = isEnabled == true ? releases[tool] : nil
        }
        guard let release, now.timeIntervalSince(release.at) < AgentVersions.maxAge else { return nil }
        return release
    }

    private func readDisk(now: Date) -> (installed: [Tool: [String]], onDisk: [Tool: Release]) {
        if diskReadAt.map({ now.timeIntervalSince($0) > 30 }) ?? true {
            var installed: [Tool: [String]] = [:]
            var onDisk: [Tool: Release] = [:]
            for source in AgentVersions.sources {
                installed[source.tool] = source.installed(home)
                if case .file(let read) = source.lookup { onDisk[source.tool] = read(home) }
            }
            self.installed = installed
            self.onDisk = onDisk
            diskReadAt = now
        }
        return (installed, onDisk)
    }

    // ─ The question and the schedule ────────────────────────────────────────

    /// The agents that need a request and are installed here.
    private var askable: [AgentVersions.Source] {
        AgentVersions.sources.filter { $0.isRemote && $0.isInstalled(home: home) }
    }

    /// At launch. Asks only when there is something to ask about — one of the
    /// agents that needs a request is installed — and never on top of the
    /// update question: when that one is about to be asked, it hands over
    /// after.
    func start() {
        switch isEnabled {
        case nil:
            guard !UpdateChecker.shared.isAboutToAsk else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in askIfUnanswered() }
        case true?:
            checkIfDue()
            schedule()
        case false?:
            break
        }
    }

    /// The question, once — and only if an agent that needs a request is on
    /// this Mac.
    func askIfUnanswered() {
        guard isEnabled == nil else { return }
        let sources = askable
        guard !sources.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = "Ask for the latest agent versions?"
        alert.informativeText = """
            Corral can colour each agent's version: green when it is the latest \
            release, amber when it is the newest copy on this Mac but a newer one \
            is out. Codex writes down what its own update check found, so Corral \
            reads that without asking anyone. For the others it has to ask the \
            publisher, when Corral opens and every six hours while it stays open.

            That is one HTTPS request to each of \(Self.hostList(sources)), only \
            for the agents installed here. Nothing about your agents, projects or \
            usage goes with it; each host sees a request from your address, as it \
            would for any page you open. Corral never downloads or installs anything.

            You can change this in Settings.
            """
        alert.addButton(withTitle: "Ask")
        alert.addButton(withTitle: "Don't Ask")
        NSApp.activate(ignoringOtherApps: true)
        setEnabled(alert.runModal() == .alertFirstButtonReturn)
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: AgentVersions.settingKey)
        isEnabled = on
        timer?.invalidate()
        timer = nil
        if on {
            check()
            schedule()
        } else {
            // An answer nobody refreshes goes stale without saying so; with
            // asking off, those colours go back to what they were.
            releases = [:]
            UserDefaults.standard.removeObject(forKey: AgentVersions.releasesKey)
            round += 1
            status = .idle
        }
    }

    /// Hourly, asking only once the interval has passed: a timer that long
    /// would lose the time the Mac spent asleep.
    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { AgentVersionChecker.shared.checkIfDue() }
        }
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: AgentVersions.lastCheckedKey) as? Date
        guard last.map({ Date().timeIntervalSince($0) >= AgentVersions.interval }) ?? true else { return }
        check()
    }

    // ─ The check ────────────────────────────────────────────────────────────

    /// One request per installed agent that needs one, all at once.
    func check() {
        guard isEnabled == true else { return }
        if case .checking = status { return }
        let sources = askable
        guard !sources.isEmpty else {
            status = .idle
            return
        }
        status = .checking
        round += 1
        let thisRound = round
        pending = sources.count
        failures = []
        UserDefaults.standard.set(Date(), forKey: AgentVersions.lastCheckedKey)

        let channel = AgentVersions.claudeChannel(
            settings: try? Data(contentsOf: home.appendingPathComponent(".claude/settings.json")))

        for source in sources {
            guard case .remote(let url, let read) = source.lookup else { continue }
            var request = URLRequest(url: url)
            // Some hosts refuse a request without one; this one says no more
            // than the name.
            request.setValue("Corral", forHTTPHeaderField: "User-Agent")
            let tool = source.tool
            let host = source.host
            session.dataTask(with: request) { data, response, error in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let version = code == 200 ? data.flatMap { read($0, channel) } : nil
                let reason = error?.localizedDescription
                    ?? (code == 200 ? "\(host)'s answer could not be read." : "\(host) answered \(code).")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        AgentVersionChecker.shared.collect(
                            round: thisRound, tool: tool, version: version, failure: reason)
                    }
                }
            }.resume()
        }
    }

    /// An answer from a round that is over — the check was turned off, or off
    /// and on again, while it was out — is dropped.
    private func collect(round answered: Int, tool: Tool, version: String?, failure: String) {
        guard answered == round, isEnabled == true else { return }
        let now = Date()
        if let version {
            releases[tool] = Release(version: version, at: now)
        } else {
            failures.append(failure)
        }
        pending -= 1
        guard pending <= 0 else { return }
        Self.saveReleases(releases)
        status = failures.isEmpty ? .checked(at: now) : .failed(failures.joined(separator: " "), at: now)
    }

    // ─ Settings ─────────────────────────────────────────────────────────────

    /// One line on where things stand.
    func summary(now: Date = Date()) -> String {
        func ago(_ at: Date) -> String {
            let age = now.timeIntervalSince(at)
            return age < 90 ? "just now" : "\(age.durationString) ago"
        }
        switch status {
        case .idle:
            guard isEnabled == true else { return "Off. Nothing is sent." }
            return releases.isEmpty ? "Not checked yet." : "Latest: \(releaseList)."
        case .checking:
            return "Asking now."
        case .checked(let at):
            return "Latest: \(releaseList). Checked \(ago(at))."
        case .failed(let reason, let at):
            return "\(reason) Tried \(ago(at))."
        }
    }

    private var releaseList: String {
        AgentVersions.sources.compactMap { source in
            releases[source.tool].map { "\(source.tool.displayName) \($0.version)" }
        }.joined(separator: ", ")
    }

    private static func hostList(_ sources: [AgentVersions.Source]) -> String {
        let hosts = sources.map(\.host)
        guard hosts.count > 1 else { return hosts.first ?? "" }
        return hosts.dropLast().joined(separator: ", ") + " and " + hosts.last!
    }

    // ─ Persistence ──────────────────────────────────────────────────────────

    private static func loadReleases() -> [Tool: Release] {
        guard let data = UserDefaults.standard.data(forKey: AgentVersions.releasesKey),
              let stored = try? JSONDecoder().decode([String: Release].self, from: data)
        else { return [:] }
        var releases: [Tool: Release] = [:]
        for (key, release) in stored {
            if let tool = Tool(rawValue: key) { releases[tool] = release }
        }
        return releases
    }

    private static func saveReleases(_ releases: [Tool: Release]) {
        let stored = Dictionary(uniqueKeysWithValues: releases.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: AgentVersions.releasesKey)
        }
    }
}
