import AppKit
import SwiftUI

/// The Sandboxes tab: every brig sandbox, the VM behind it, who the agent
/// inside is signed in as, and what is running in there.
///
/// The agent list already has a row per running sandbox, from its processes on
/// the Mac. This is the rest of the picture, the part only brig and the guest
/// can tell: the network it is fenced into, the credentials it was handed, the
/// image it booted, and the processes the Mac's own process table cannot see.
struct SandboxesView: View {
    @EnvironmentObject private var model: CorralViewModel
    @EnvironmentObject private var brig: BrigMonitor

    private var snapshot: BrigSnapshot { brig.snapshot }

    /// Running sandboxes the Mac can see, keyed by hull instance id.
    private var groupsById: [String: AgentGroup] {
        Dictionary(
            model.groups.compactMap { group in group.sandbox.map { ($0.id, group) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// VMs on the Mac that brig's list does not name — hull's own, or a
    /// sandbox brig has already forgotten.
    private var unlisted: [AgentGroup] {
        let listed = Set(snapshot.sandboxes.compactMap(\.sandbox))
        return model.groups.filter { group in
            guard let tag = group.sandbox else { return false }
            return !listed.contains(tag.id)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if let banner = model.banner {
                BannerView(banner: banner)
            }
            content
        }
        .onAppear { brig.refreshNow() }
    }

    // ─ Header ───────────────────────────────────────────────────────────────

    private var header: some View {
        HStack(alignment: .center, spacing: 22) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Sandboxes")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.faint)
            }

            if snapshot.isInstalled {
                Divider().frame(height: 26).opacity(0.4)
                let sandboxGroups = model.groups.filter { $0.sandbox != nil }
                Stat(
                    value: "\(max(snapshot.running.count, sandboxGroups.count))",
                    label: "running",
                    tint: sandboxGroups.isEmpty ? .primary : Theme.Severity.active.color
                )
                Stat(value: "\(snapshot.sandboxes.count)", label: "sandboxes")
                if !sandboxGroups.isEmpty {
                    Stat(
                        value: sandboxGroups.reduce(UInt64(0)) { $0 + $1.totalResidentBytes }.byteString,
                        label: "VM memory"
                    )
                    let cpus = sandboxGroups.compactMap { $0.sandbox?.cpus }.reduce(0, +)
                    if cpus > 0 { Stat(value: "\(cpus)", label: "vCPUs") }
                }
                let inside = snapshot.running.compactMap { $0.guest?.processes.count }.reduce(0, +)
                if inside > 0 { Stat(value: "\(inside)", label: "inside") }
            }

            Spacer(minLength: 12)

            if let updated = snapshot.updatedAt, snapshot.isInstalled {
                Text("read \(Date().timeIntervalSince(updated).durationString) ago")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.faint)
                    .help("Corral reads brig every 15 seconds and the guests every 5 while this window is open.")
            }
            Button { brig.refreshNow() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Read brig and the sandboxes again now")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var subtitle: String {
        switch snapshot.install {
        case .checking:
            return "looking for brig…"
        case .missing:
            return "brig is not installed"
        case .installed:
            var parts: [String] = []
            if let version = snapshot.runtime?.brigVersion { parts.append("brig \(version)") }
            if let hull = snapshot.runtime?.hullVersion { parts.append("hull \(hull)") }
            return parts.isEmpty ? "brig" : parts.joined(separator: " · ")
        }
    }

    // ─ Content ──────────────────────────────────────────────────────────────

    @ViewBuilder
    private var content: some View {
        switch snapshot.install {
        case .checking:
            VStack(spacing: 10) {
                Spacer()
                ProgressView()
                Text("Looking for brig…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.faint)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        case .missing:
            NotInstalledView()
        case .installed:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if snapshot.sandboxes.isEmpty && unlisted.isEmpty {
                        NoSandboxes(loaded: snapshot.updatedAt != nil)
                    }
                    if let problem = snapshot.problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.Severity.stale.color)
                    }
                    ForEach(snapshot.sandboxes) { sandbox in
                        SandboxCard(
                            sandbox: sandbox,
                            group: sandbox.sandbox.flatMap { groupsById[$0] },
                            hostAccount: snapshot.hostClaudeAccount
                        )
                    }
                    ForEach(unlisted) { group in
                        UnlistedVMCard(group: group)
                    }
                    if let runtime = snapshot.runtime {
                        RuntimeCard(runtime: runtime)
                            .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            }
        }
    }
}

// ─ Not installed ────────────────────────────────────────────────────────────

private struct NotInstalledView: View {
    @State private var copied = false

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "shippingbox")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(Theme.accent(for: .brig))
            Text("brig is not installed")
                .font(.system(size: 15, weight: .medium))
            Text(
                "brig runs each coding agent in a microVM of its own — its own kernel, "
                + "its own network, its own home — so what the agent does stays out of "
                + "your Mac. Once it is installed, this tab shows every sandbox, the VM "
                + "behind it, the account the agent inside is signed in to, and what is "
                + "running in there. Running sandboxes also appear in the Agents list."
            )
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.subtle)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 460)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    NSWorkspace.shared.open(Brig.website)
                } label: {
                    Label("Open brig.sh", systemImage: "safari")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent(for: .brig))

                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(Brig.installCommand, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy Install Command",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
            }
            Text(Brig.installCommand)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Theme.faint)
                .textSelection(.enabled)
            Text("Corral looks for brig in /usr/local/bin, /opt/homebrew/bin and ~/.local/bin.")
                .font(.system(size: 10))
                .foregroundStyle(Theme.faint)
            Spacer()
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity)
    }
}

private struct NoSandboxes: View {
    let loaded: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "shippingbox")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.faint)
            Text(loaded ? "No sandboxes" : "Reading brig…")
                .font(.system(size: 13, weight: .medium))
            if loaded {
                Text("Start one in a terminal and it appears here and in the Agents list:")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.subtle)
                Text("brig run claude ~/your/project")
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}

// ─ One sandbox ──────────────────────────────────────────────────────────────

private struct SandboxCard: View {
    @EnvironmentObject private var model: CorralViewModel
    @EnvironmentObject private var brig: BrigMonitor
    let sandbox: BrigSandbox
    let group: AgentGroup?
    let hostAccount: AgentAccount?
    @State private var confirmingStop = false
    @State private var showsAllProcesses = false

    private var accent: Color { sandbox.agentTool.map(Theme.accent(for:)) ?? Theme.accent(for: .brig) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            title
            facts
            if sandbox.isRunning { inside }
            if let group, !group.all.isEmpty { onThisMac(group) }
            actions
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .fill(Theme.rowBackground.opacity(0.8))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.accent(for: .brig))
                .frame(width: 3)
                .padding(.vertical, 12)
                .padding(.leading, 1)
        }
        .confirmationDialog(
            "Stop sandbox \(sandbox.ref)?",
            isPresented: $confirmingStop,
            titleVisibility: .visible
        ) {
            Button("Stop Sandbox") { stop() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Runs \u{201C}brig stop \(sandbox.ref)\u{201D}: the VM shuts down and the "
                + "\(sandbox.agentName) inside it ends with it. The sandbox and its home "
                + "are kept, so \u{201C}brig run\u{201D} picks up where it was."
            )
        }
    }

    private func stop() {
        brig.stop(ref: sandbox.ref) { ok, message in
            model.banner = .init(kind: ok ? .success : .warning, text: message)
            model.refresh()
        }
    }

    // ─ Title ────────────────────────────────────────────────────────────────

    private var title: some View {
        HStack(alignment: .center, spacing: 12) {
            SandboxGlyph(agentTool: sandbox.agentTool, size: 22)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(sandbox.ref)
                        .font(.system(size: 14, weight: .semibold))
                        .textSelection(.enabled)
                    Pill(
                        text: sandbox.state,
                        color: sandbox.isRunning ? Theme.Severity.active.color : Theme.faint,
                        filled: sandbox.isRunning
                    )
                    Pill(text: sandbox.agentName, color: accent)
                    if sandbox.ephemeral == true {
                        Pill(text: "ephemeral", color: Theme.faint)
                            .help("brig removes this sandbox's VM when it stops; its home stays.")
                    }
                }
                Text(subtitle)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if let group {
                metric(group.totalResidentBytes.byteString, "memory")
                    .help("What the VM and its helpers cost this Mac — the VM's footprint, "
                        + "which is where the guest's memory lives.")
            }
            if let guest = sandbox.guest, let used = guest.memoryUsed, let total = guest.memoryTotal,
               total > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(used.byteString) / \(total.byteString)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .monospacedDigit()
                    let fraction = Double(used) / Double(total)
                    Meter(
                        fraction: fraction,
                        tint: Meter.tint(for: fraction),
                        height: 3,
                        track: Color.primary.opacity(0.09)
                    )
                    .frame(width: 70)
                    Text("GUEST MEMORY")
                        .font(.system(size: 8, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(Theme.faint)
                }
                .help("Memory in use inside the guest, as its own kernel counts it.")
            }
            if let started = sandbox.instance?.startTime, sandbox.isRunning {
                metric(Date().timeIntervalSince(started).durationString, "up")
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let id = sandbox.sandbox { parts.append(id) }
        if let project = sandbox.project { parts.append(Self.tilde(project)) }
        else if let home = sandbox.home { parts.append(Self.tilde(home)) }
        return parts.joined(separator: " · ")
    }

    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
            Text(label.uppercased())
                .font(.system(size: 8, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.faint)
        }
        .frame(minWidth: 52, alignment: .trailing)
    }

    // ─ Facts ────────────────────────────────────────────────────────────────

    private var facts: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 220), spacing: 18, alignment: .topLeading)],
            alignment: .leading,
            spacing: 14
        ) {
            accountFact
            machineFact
            imageFact
            networkFact
            guardFact
            mountsFact
        }
        .padding(.leading, 38)
    }

    private var accountFact: some View {
        Fact(title: "Signed in as") {
            if let account = sandbox.account {
                Line(account.email ?? account.displayName ?? "an account with no email", weight: .medium)
                if let detail = account.detail { Line(detail) }
                if sandbox.agentTool == .claudeCode, let host = hostAccount?.email,
                   let email = account.email {
                    if host.caseInsensitiveCompare(email) == .orderedSame {
                        Line("same account as Claude Code on this Mac", tint: Theme.faint)
                    } else {
                        Line("not this Mac's account (\(host))", tint: Theme.Severity.stale.color)
                            .help("Claude Code on this Mac is signed in as \(host). The sandbox has a "
                                + "home of its own, and signed in separately.")
                    }
                }
            } else if sandbox.home == nil {
                Line("unknown — brig did not say where its home is", tint: Theme.faint)
            } else {
                Line("no sign-in found in the sandbox's home", tint: Theme.faint)
                Line("the agent asks when it first runs", tint: Theme.faint)
            }
        }
    }

    private var machineFact: some View {
        Fact(title: "Machine") {
            let backend = sandbox.instance?.backend ?? sandbox.plan?.backend
            Line(["microVM", backend].compactMap { $0 }.joined(separator: " · "), weight: .medium)
            let cpus = sandbox.instance?.cpus ?? group?.sandbox?.cpus ?? sandbox.plan?.cpus
            let memory = sandbox.instance?.memoryMiB ?? group?.sandbox?.memoryMiB ?? sandbox.plan?.memoryMiB
            let limits = [
                cpus.map { "\($0) vCPU" },
                memory.map { UInt64($0 * 1_048_576).byteString + " RAM" },
            ].compactMap { $0 }
            if !limits.isEmpty { Line(limits.joined(separator: " · ")) }
            if let kernel = sandbox.guest?.kernel { Line("Linux \(kernel)") }
            if let load = sandbox.guest?.load {
                Line(String(format: "load %.2f  %.2f  %.2f", load.one, load.five, load.fifteen), mono: true)
                    .help("The guest's load average over 1, 5 and 15 minutes.")
            }
            if let pid = sandbox.instance?.pid, sandbox.isRunning {
                Line("VM pid \(pid)", tint: Theme.faint, mono: true)
            }
        }
    }

    private var imageFact: some View {
        Fact(title: "Image") {
            if let image = sandbox.image {
                Line(image.repository, weight: .medium, mono: true)
                Line([
                    image.version.map { "v\($0)" },
                    image.platform,
                    image.size.map { $0.byteString },
                ].compactMap { $0 }.joined(separator: " · "))
                Line(image.shortDigest, tint: Theme.faint, mono: true)
                    .help(image.digest)
            } else if let ref = sandbox.plan?.imageRef {
                Line(ref, weight: .medium, mono: true)
                Line("not pulled yet", tint: Theme.faint)
            } else {
                Line("—", tint: Theme.faint)
            }
            if let verify = sandbox.plan?.verifyMode {
                Line("signature check: \(verify)" + (sandbox.plan?.verifyPolicy.map { " (\($0))" } ?? ""),
                     tint: Theme.faint)
            }
        }
    }

    private var networkFact: some View {
        Fact(title: "Network") {
            let posture = sandbox.plan?.posture ?? "—"
            Line(posture == "isolated" ? "isolated — a network of its own" : posture, weight: .medium)
            if let egress = sandbox.network?.egress {
                let open = egress.lowercased() == "unfiltered"
                Line("way out: \(egress)", tint: open ? Theme.Severity.stale.color : nil)
                    .help(open
                        ? "Nothing filters where the sandbox can connect. A policy with egress "
                            + "rules (brig policy create) narrows it."
                        : "Connections out of the sandbox are filtered.")
            }
            if let ip = sandbox.instance?.ip ?? group?.sandbox?.ip {
                Line(ip + (sandbox.network?.gateway.map { " via \($0)" } ?? ""), mono: true)
            }
            if sandbox.isRunning {
                if sandbox.ports.isEmpty {
                    Line("no ports published", tint: Theme.faint)
                } else {
                    Line("ports " + sandbox.ports.joined(separator: ", "), mono: true)
                }
            }
        }
    }

    private var guardFact: some View {
        Fact(title: "Policies & credentials") {
            if let plan = sandbox.plan {
                if plan.policies.isEmpty {
                    Line("no policy bound", tint: Theme.faint)
                } else {
                    Line(plan.policies.joined(separator: ", "), weight: .medium)
                }
                if plan.credentials.isEmpty {
                    Line("no credentials handed in", tint: Theme.faint)
                }
                ForEach(plan.credentials) { credential in
                    HStack(spacing: 5) {
                        Image(systemName: credential.isResolved ? "key.fill" : "key")
                            .font(.system(size: 8.5))
                            .foregroundStyle(credential.isResolved
                                ? Theme.Severity.active.color : Theme.faint)
                        Text(credential.name)
                            .font(.system(size: 10.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(credential.isResolved ? "from keyring" : "not in the store")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.faint)
                    }
                    .help([
                        credential.delivery.map { "Delivered as \($0)" },
                        credential.secret.map { "secret \u{201C}\($0)\u{201D}" },
                        credential.reason,
                    ].compactMap { $0 }.joined(separator: " · "))
                }
            } else {
                Line("—", tint: Theme.faint)
            }
        }
    }

    private var mountsFact: some View {
        Fact(title: "Shared folders") {
            if let home = sandbox.plan?.home ?? sandbox.home.map({ BrigPlan.Mount(host: $0, guest: nil, mode: nil) }) {
                mountLine(home, label: "home")
            }
            if let project = sandbox.project {
                mountLine(
                    BrigPlan.Mount(host: project, guest: "/work/\((project as NSString).lastPathComponent)", mode: nil),
                    label: "project"
                )
            }
            if sandbox.plan?.home == nil, sandbox.home == nil, sandbox.project == nil {
                Line("—", tint: Theme.faint)
            }
        }
    }

    private func mountLine(_ mount: BrigPlan.Mount, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Self.tilde(mount.host))
                .font(.system(size: 10.5, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.head)
            Text("→ \(mount.guest ?? "?")  \(label)" + (mount.mode.map { " · \($0)" } ?? ""))
                .font(.system(size: 10))
                .foregroundStyle(Theme.faint)
        }
        .help("\(mount.host) is shared into the guest at \(mount.guest ?? "an unknown path").")
    }

    // ─ Inside the guest ─────────────────────────────────────────────────────

    private var inside: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SectionLabel(text: "Inside the sandbox", count: sandbox.guest?.processes.count)
                if let uptime = sandbox.guest?.uptime {
                    Text("guest up \(uptime.durationString)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.faint)
                        .help("By the guest's clock, which stops while the Mac sleeps.")
                }
                Spacer()
                if let processes = sandbox.guest?.processes, processes.count > Self.collapsedRows {
                    Button(showsAllProcesses ? "Show fewer" : "Show all \(processes.count)") {
                        showsAllProcesses.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.accentColor)
                }
            }

            if !sandbox.sessions.isEmpty {
                ForEach(sandbox.sessions) { session in
                    SessionLine(session: session, agentName: sandbox.agentName)
                }
            }

            if let guest = sandbox.guest {
                if guest.processesUnavailable {
                    Text("This image has no ps Corral can read, so what runs inside cannot be listed.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.faint)
                } else {
                    VStack(spacing: 2) {
                        GuestHeaderRow()
                        ForEach(visibleProcesses(guest)) { process in
                            GuestRow(process: process)
                        }
                    }
                }
            } else {
                Text("Asking the guest…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.faint)
            }
        }
        .padding(.leading, 38)
    }

    private static let collapsedRows = 8

    /// Heaviest first: the agent and whatever it started are what someone
    /// opening this wants to see, and they are the ones holding memory.
    private func visibleProcesses(_ guest: GuestReport) -> [GuestProcess] {
        let sorted = guest.processes.sorted {
            $0.residentBytes == $1.residentBytes ? $0.pid < $1.pid : $0.residentBytes > $1.residentBytes
        }
        return showsAllProcesses ? sorted : Array(sorted.prefix(Self.collapsedRows))
    }

    // ─ On the Mac ───────────────────────────────────────────────────────────

    private func onThisMac(_ group: AgentGroup) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            SectionLabel(text: "On this Mac", count: group.all.count)
            ForEach(group.all) { process in
                HostProcessRow(process: process, isVM: process.pid == group.root.pid && !(group.sandbox?.vmMissing ?? true))
            }
        }
        .padding(.leading, 38)
    }

    // ─ Actions ──────────────────────────────────────────────────────────────

    private var actions: some View {
        HStack(spacing: 8) {
            Button {
                if !brig.openShell(ref: sandbox.ref) {
                    model.banner = .init(kind: .warning, text: "Could not open a shell for \(sandbox.ref)")
                }
            } label: { Label("Open Shell", systemImage: "terminal") }
                .help("Opens Terminal with \u{201C}brig sh \(sandbox.ref)\u{201D}: a login shell inside the sandbox.")
            Button {
                if !brig.openLog(ref: sandbox.ref) {
                    model.banner = .init(kind: .warning, text: "Could not open the log for \(sandbox.ref)")
                }
            } label: { Label("Follow Log", systemImage: "text.alignleft") }
                .help("Opens Terminal with \u{201C}brig logs \(sandbox.ref) --follow\u{201D}.")
            if let home = sandbox.home {
                Button {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: home)
                } label: { Label("Reveal Home", systemImage: "folder") }
                    .help("The guest's home, \(home), which is a folder on this Mac.")
            }
            Button { copyDetails() } label: { Label("Copy Details", systemImage: "doc.on.doc") }
            Spacer()
            if sandbox.isRunning {
                Button(role: .destructive) {
                    confirmingStop = true
                } label: {
                    if brig.stopping.contains(sandbox.ref) {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text("Stopping…")
                        }
                    } else {
                        Label("Stop…", systemImage: "stop.circle")
                    }
                }
                .disabled(brig.stopping.contains(sandbox.ref))
                .help("brig stop \(sandbox.ref): shut the VM down and keep the sandbox.")
            }
        }
        .font(.system(size: 11))
        .buttonStyle(.bordered)
        .padding(.leading, 38)
    }

    private func copyDetails() {
        var lines = ["\(sandbox.ref) (\(sandbox.sandbox ?? "?")) · \(sandbox.agentName) · \(sandbox.state)"]
        if let account = sandbox.account {
            lines.append("account: \(account.email ?? "?")" + (account.detail.map { " · \($0)" } ?? ""))
        }
        if let instance = sandbox.instance {
            lines.append("vm: pid \(instance.pid.map(String.init) ?? "?") · \(instance.ip ?? "?")"
                + " · \(instance.cpus.map { "\($0) vCPU" } ?? "?")"
                + " · \(instance.memoryMiB.map { "\($0) MiB" } ?? "?")")
        }
        if let image = sandbox.image { lines.append("image: \(image.ref)") }
        if let home = sandbox.home { lines.append("home: \(home)") }
        if let project = sandbox.project { lines.append("project: \(project)") }
        if let egress = sandbox.network?.egress { lines.append("egress: \(egress)") }
        for process in sandbox.guest?.processes ?? [] {
            lines.append("  guest \(process.pid)  \(process.residentBytes.byteString)  \(process.commandLine)")
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
        model.banner = .init(kind: .success, text: "Copied details for \(sandbox.ref)")
    }
}

/// A VM on the Mac that brig does not list: hull's own, or a leftover.
private struct UnlistedVMCard: View {
    let group: AgentGroup

    var body: some View {
        HStack(spacing: 12) {
            SandboxGlyph(agentTool: group.sandbox?.agentTool, size: 18)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(group.sandbox?.name ?? "VM")
                        .font(.system(size: 13, weight: .semibold))
                    Pill(text: "not in brig ls", color: Theme.Severity.stale.color)
                }
                Text(group.sandbox?.machineSummary ?? "")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.faint)
            }
            Spacer()
            Text(group.totalResidentBytes.byteString)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .fill(Theme.rowBackground.opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
        .help("A VM is running for this instance but brig does not list it — hull may be "
            + "running it on its own, or brig has lost track of it. It is in the Agents list too.")
    }
}

// ─ Runtime ──────────────────────────────────────────────────────────────────

private struct RuntimeCard: View {
    let runtime: BrigRuntime

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "brig on this Mac", count: nil)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220), spacing: 18, alignment: .topLeading)],
                alignment: .leading,
                spacing: 14
            ) {
                Fact(title: "Runtime") {
                    if let version = runtime.brigVersion { Line("brig \(version)", weight: .medium) }
                    if let hull = runtime.hullVersion {
                        Line("hull \(hull)" + (runtime.hullPath.map { " · \($0)" } ?? ""), mono: true)
                    }
                    if let kernel = runtime.kernel {
                        Line("guest kernel \(kernel)" + (runtime.assetsVersion.map { " · assets \($0)" } ?? ""))
                    }
                }
                Fact(title: "Store") {
                    if let bytes = runtime.storeBytes {
                        Line("\(bytes.byteString) on disk", weight: .medium)
                            .help("~/.hull/hull-store.sparseimage: images and instances, as allocated.")
                    }
                    if runtime.images.isEmpty { Line("no images pulled", tint: Theme.faint) }
                    ForEach(runtime.images) { image in
                        Line(
                            "\(image.repository)  \(image.size.map { $0.byteString } ?? "")",
                            mono: true
                        )
                        .help(image.ref)
                    }
                }
                if !runtime.doctor.isEmpty {
                    Fact(title: "brig doctor") {
                        ForEach(runtime.doctor) { finding in
                            HStack(alignment: .top, spacing: 5) {
                                Circle()
                                    .fill(finding.isOK
                                        ? Theme.Severity.active.color
                                        : (finding.isProblem ? Theme.Severity.abandoned.color : Theme.faint))
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 4.5)
                                Text(finding.name)
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(finding.isOK ? "" : finding.finding)
                                    .font(.system(size: 10))
                                    .foregroundStyle(Theme.faint)
                                    .lineLimit(2)
                            }
                            .help(finding.finding)
                        }
                    }
                }
            }

            if !runtime.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("AGENTS YOU CAN RUN")
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(0.7)
                        .foregroundStyle(Theme.faint)
                    FlowChips(profiles: runtime.profiles.filter { !$0.reserved })
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .fill(Color.primary.opacity(0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
    }
}

/// The agent profiles brig knows, as a wrapped line of chips.
private struct FlowChips: View {
    let profiles: [BrigRuntime.Profile]

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 120), spacing: 6, alignment: .leading)],
            alignment: .leading,
            spacing: 6
        ) {
            ForEach(profiles) { profile in
                HStack(spacing: 5) {
                    SandboxGlyph(agentTool: Brig.tool(forAgent: profile.name), size: 11, badge: false)
                    Text(profile.name)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                    if profile.unpublished {
                        Text("unpublished")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.faint)
                    }
                }
                .help("brig run \(profile.name)"
                    + (profile.aliases.isEmpty ? "" : " — also \(profile.aliases.joined(separator: ", "))")
                    + (profile.image.map { "\n\($0)" } ?? ""))
            }
        }
    }
}

// ─ Small parts ──────────────────────────────────────────────────────────────

/// The agent's own icon, with a small box on its corner to say it is in a
/// sandbox. A profile Corral has no tool for gets the box alone.
struct SandboxGlyph: View {
    let agentTool: Tool?
    var size: CGFloat = 18
    var badge = true

    var body: some View {
        if let agentTool {
            ToolGlyph(tool: agentTool, size: size)
                .overlay(alignment: .bottomTrailing) {
                    if badge {
                        Image(systemName: "shippingbox.fill")
                            .font(.system(size: max(7, size * 0.42)))
                            .foregroundStyle(Theme.accent(for: .brig))
                            .padding(1.5)
                            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                            .offset(x: size * 0.18, y: size * 0.18)
                    }
                }
        } else {
            Image(systemName: Tool.brig.symbol)
                .font(.system(size: size * 0.85))
                .foregroundStyle(Theme.accent(for: .brig))
                .frame(width: size, height: size)
        }
    }
}

private struct Fact<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(Theme.faint)
                .padding(.bottom, 1)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Line: View {
    let text: String
    var weight: Font.Weight = .regular
    var tint: Color?
    var mono = false

    init(_ text: String, weight: Font.Weight = .regular, tint: Color? = nil, mono: Bool = false) {
        self.text = text
        self.weight = weight
        self.tint = tint
        self.mono = mono
    }

    var body: some View {
        Text(text)
            .font(.system(size: mono ? 10.5 : 11, weight: weight, design: mono ? .monospaced : .default))
            .foregroundStyle(tint ?? (weight == .regular ? Theme.subtle : .primary))
            .lineLimit(2)
            .truncationMode(.middle)
            .textSelection(.enabled)
    }
}

private struct SectionLabel: View {
    let text: String
    let count: Int?

    var body: some View {
        HStack(spacing: 5) {
            Text(text.uppercased())
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(Theme.faint)
            if let count {
                Text("\(count)")
                    .font(.system(size: 8.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.faint)
            }
        }
    }
}

private struct SessionLine: View {
    let session: GuestSession
    let agentName: String

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text([agentName, session.version].compactMap { $0 }.joined(separator: " "))
                .font(.system(size: 11, weight: .medium))
            if let status = session.status {
                Text(status)
                    .font(.system(size: 10.5))
                    .foregroundStyle(statusColor)
            }
            if let cwd = session.cwd {
                Text(cwd)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.faint)
            }
            Text(verbatim: "guest pid \(session.pid)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.faint)
            Spacer()
            if let updated = session.updatedAt {
                Text("updated \(Date().timeIntervalSince(updated).durationString) ago")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.faint)
            }
        }
        .help("The session file \(agentName) keeps in the guest's home"
            + (session.name.map { " — \($0)" } ?? "") + ".")
    }

    private var statusColor: Color {
        switch session.status?.lowercased() {
        case "busy", "working", "running", "streaming": return Theme.Severity.active.color
        case "waiting", "blocked": return Theme.waiting
        default: return Theme.faint
        }
    }
}

private struct GuestHeaderRow: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("PID").frame(width: 52, alignment: .leading)
            Text("COMMAND").frame(maxWidth: .infinity, alignment: .leading)
            Text("CPU").frame(width: 44, alignment: .trailing)
            Text("MEMORY").frame(width: 70, alignment: .trailing)
            Text("UP").frame(width: 46, alignment: .trailing)
        }
        .font(.system(size: 8, weight: .semibold))
        .tracking(0.6)
        .foregroundStyle(Theme.faint)
        .padding(.horizontal, 8)
    }
}

private struct GuestRow: View {
    let process: GuestProcess
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(process.pid)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Theme.faint)
                .frame(width: 52, alignment: .leading)
            HStack(spacing: 6) {
                Text(process.name)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                if process.commandLine != process.name {
                    Text(process.commandLine)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Theme.faint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let tty = process.tty {
                    Pill(text: tty, color: Theme.faint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(String(format: "%.1f%%", process.cpuPercent))
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(process.cpuPercent >= 5 ? Theme.Severity.active.color : Theme.subtle)
                .frame(width: 44, alignment: .trailing)
            Text(process.residentBytes.byteString)
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .frame(width: 70, alignment: .trailing)
            Text(process.elapsed.map { $0.durationString } ?? "—")
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.subtle)
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.05 : 0))
        )
        .onHover { hovering = $0 }
        .help("\(process.commandLine)\nguest pid \(process.pid), parent \(process.ppid) · \(process.state)"
            + "\nA process in the guest's kernel: Corral lists it, and never signals it.")
    }
}

private struct HostProcessRow: View {
    let process: AgentProcess
    let isVM: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isVM ? "cpu" : process.role.symbol)
                .font(.system(size: 9))
                .foregroundStyle(Theme.faint)
                .frame(width: 14)
            Text(process.comm)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
            Pill(text: isVM ? "virtual machine" : process.role.label,
                 color: isVM ? Theme.accent(for: .brig) : Theme.faint)
            Text(verbatim: "pid \(process.pid)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.faint)
            if let tty = process.tty, !isVM {
                Text(tty)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.faint)
            }
            Spacer()
            Text(process.residentBytes.byteString)
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.subtle)
        }
        .help(([process.executablePath ?? process.comm] + process.arguments.dropFirst())
            .joined(separator: " "))
    }
}

// ─ In the Agents list ───────────────────────────────────────────────────────

/// What a sandbox row opens into in the Agents list: the machine, who is
/// signed in, what runs in the guest, and what it is made of on the Mac.
struct SandboxDetail: View {
    @EnvironmentObject private var model: CorralViewModel
    let group: AgentGroup
    let tag: SandboxTag

    private var sandbox: BrigSandbox? { model.sandbox(for: group) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 26) {
                field(tag.vmMissing ? "PID" : "VM PID", "\(group.root.pid)")
                if let ip = tag.ip ?? sandbox?.instance?.ip { field("Guest IP", ip) }
                if let cpus = tag.cpus { field("vCPU", "\(cpus)") }
                if let memory = tag.memoryMiB { field("RAM", UInt64(memory * 1_048_576).byteString) }
                if let tty = group.root.tty { field("Terminal", tty) }
                field("Started", group.root.startedAt.formatted(date: .abbreviated, time: .shortened))
            }

            if let account = sandbox?.account {
                field(
                    "Signed in as",
                    [account.email, account.detail].compactMap { $0 }.joined(separator: " · ")
                )
            }
            if let home = tag.home { field("Home", home, monospaced: true) }
            ForEach(tag.projects, id: \.self) { field("Project", $0, monospaced: true) }

            if let guest = sandbox?.guest {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: "Inside the sandbox", count: guest.processes.count)
                    ForEach(sandbox?.sessions ?? []) { session in
                        SessionLine(session: session, agentName: tag.agentName)
                    }
                    if guest.processesUnavailable {
                        Text("This image has no ps Corral can read.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.faint)
                    } else {
                        GuestHeaderRow()
                        ForEach(
                            Array(guest.processes
                                .sorted { $0.residentBytes > $1.residentBytes }
                                .prefix(8))
                        ) { process in
                            GuestRow(process: process)
                        }
                        if guest.processes.count > 8 {
                            Text("and \(guest.processes.count - 8) more — all of them on the Sandboxes tab")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.faint)
                        }
                    }
                }
                .padding(.top, 2)
            } else if tag.ref != nil {
                Text("What runs inside is read from the guest every few seconds while this window is open.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.faint)
            }

            VStack(alignment: .leading, spacing: 5) {
                SectionLabel(text: "On this Mac", count: group.all.count)
                ForEach(group.all) { process in
                    HostProcessRow(process: process, isVM: process.pid == group.root.pid && !tag.vmMissing)
                }
            }
            .padding(.top, 2)

            HStack(spacing: 8) {
                if let ref = tag.ref {
                    Button("Open Shell") {
                        if !model.brig.openShell(ref: ref) {
                            model.banner = .init(kind: .warning, text: "Could not open a shell for \(ref)")
                        }
                    }
                    .help("Opens Terminal with \u{201C}brig sh \(ref)\u{201D}.")
                }
                Button("Reveal Home") { model.revealInFinder(group) }
                    .disabled(tag.home == nil && group.root.workingDirectory == nil)
                Button("Copy Details") { model.copyDetails(group) }
                Spacer()
            }
            .font(.system(size: 11))
            .buttonStyle(.bordered)
            .padding(.top, 2)
        }
        .padding(.horizontal, 46)
        .padding(.vertical, 12)
    }

    private func field(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(Theme.faint)
            Text(value)
                .font(.system(size: 11, design: monospaced ? .monospaced : .default))
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }
}
