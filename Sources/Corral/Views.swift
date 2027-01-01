import AppKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case agents, usage, insights, disk, sandboxes, commands

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agents: return "Agents"
        case .usage: return "Usage"
        case .insights: return "Insights"
        case .disk: return "On disk"
        case .sandboxes: return "Sandboxes"
        case .commands: return "Commands"
        }
    }

    var symbol: String {
        switch self {
        case .agents: return "cpu"
        case .usage: return "gauge.with.needle"
        case .insights: return "rosette"
        case .disk: return "internaldrive"
        case .sandboxes: return "shippingbox"
        case .commands: return "terminal"
        }
    }
}

/// The window: the two things you came for — what is running right now, and
/// what it has left behind.
struct RootView: View {
    @EnvironmentObject private var model: CorralViewModel
    @EnvironmentObject private var disk: DiskViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var pane: Pane = .agents

    var body: some View {
        ZStack {
            Theme.windowBackground
            VStack(spacing: 0) {
                Picker("", selection: $pane) {
                    ForEach(Pane.allCases) { pane in
                        Label(pane.title, systemImage: pane.symbol).tag(pane)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 660)
                .padding(.top, 11)

                switch pane {
                case .agents: ContentView()
                case .usage: UsagePane()
                case .insights: InsightsView()
                case .disk: DiskView()
                case .sandboxes: SandboxesView().environmentObject(model.brig)
                case .commands: CommandsView()
                }
            }
        }
        // A running version must never be offered for deletion, so the disk
        // side is told what the agent side can see.
        .onAppear {
            disk.runningVersions = model.runningVersions
            // The one way to make this window again after it has been closed
            // and the app has left the Dock. See `AppState.openWindow`.
            AppState.shared.windowOpener = { openWindow(id: AppState.mainWindow) }
            // brig's sandboxes are read in detail only while someone can see
            // them; see `BrigMonitor`.
            model.brig.watching = true
        }
        .onDisappear { model.brig.watching = false }
        .onChange(of: model.runningVersions) { disk.runningVersions = $0 }
        // An agent chosen from outside the window — the menu bar, a
        // notification — is shown on the tab that lists it.
        .onChange(of: model.selection) { if $0 != nil { pane = .agents } }
        // Handed to the View menu, whose ⌘1–⌘6 turn the picker above.
        .focusedSceneValue(\.pane, $pane)
    }
}

extension FocusedValues {
    private struct PaneKey: FocusedValueKey { typealias Value = Binding<Pane> }

    /// The window's pane, while that window is in front.
    var pane: Binding<Pane>? {
        get { self[PaneKey.self] }
        set { self[PaneKey.self] = newValue }
    }
}

/// View ▸ Agents, Usage, Insights, On disk, Sandboxes, Commands, on ⌘1–⌘6 in the picker's order,
/// as Safari and Xcode number their tabs. With the window closed or behind
/// Settings there is no pane to turn, and the items are dimmed.
struct PaneCommands: View {
    @FocusedBinding(\.pane) private var pane

    var body: some View {
        ForEach(Array(Pane.allCases.enumerated()), id: \.element) { index, item in
            Button(item.title) { pane = item }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                .disabled(pane == nil)
        }
        Divider()
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: CorralViewModel
    @State private var confirmingReclaim = false

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(confirmingReclaim: $confirmingReclaim)
            Divider().opacity(0.5)
            if let banner = model.banner {
                BannerView(banner: banner)
            }
            if model.groups.isEmpty {
                EmptyState()
            } else {
                FilterBar()
                if model.searchHidEverything {
                    NoMatches(query: model.query) { model.query = "" }
                } else {
                    AgentList()
                }
            }
        }
        .confirmationDialog(
            "Stop \(model.staleGroups.count) idle agents?",
            isPresented: $confirmingReclaim,
            titleVisibility: .visible
        ) {
            Button("Quit them (\(model.reclaimableBytes.byteString))") {
                model.stopAllStale(force: false)
            }
            Button("Force Quit", role: .destructive) {
                model.stopAllStale(force: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "These have had no terminal activity for over an hour. "
                + "Quitting asks them to exit cleanly; Force Quit ends them immediately "
                + "and loses anything in flight."
            )
        }
    }
}

// ─ Header ───────────────────────────────────────────────────────────────────

private struct HeaderView: View {
    @EnvironmentObject private var model: CorralViewModel
    @Binding var confirmingReclaim: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 22) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Corral")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text(model.groups.isEmpty ? "nothing running" : "\(model.totals.processes) processes")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.faint)
            }

            Divider().frame(height: 26).opacity(0.4)

            // Each figure the graph can plot doubles as its selector.
            HStack(alignment: .center, spacing: 22) {
                plottable(.agents, "\(model.totals.agents)", "agents")
                plottable(.memory, model.totals.residentBytes.byteString, "memory")
                plottable(.projects, "\(model.totals.projects)", "projects")
                plottable(
                    .cpu,
                    String(format: "%.1f", model.trends.cpu.latest ?? 0),
                    "cores"
                )
                if model.totals.oldest > 0 {
                    // Nothing records a history for this one, so it is a
                    // readout rather than a selector.
                    Stat(value: model.totals.oldest.durationString, label: "oldest")
                }
            }

            Spacer(minLength: 12)

            HeaderGraph()
                .frame(minWidth: 130, maxWidth: 320, maxHeight: 40)

            if !model.staleGroups.isEmpty {
                Button {
                    confirmingReclaim = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wind")
                        Text("Reclaim \(model.reclaimableBytes.byteString)")
                            .monospacedDigit()
                    }
                    .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Severity.stale.color)
                .help(reclaimHelp)
            }

            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh now — the list updates every 2 seconds anyway")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func plottable(_ metric: TrendMetric, _ value: String, _ label: String) -> some View {
        Button {
            model.trendMetric = metric
        } label: {
            Stat(value: value, label: label, selected: model.trendMetric == metric)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help("Plot \(metric.label.lowercased()) in the graph")
    }

    /// The button says how much it frees; the tooltip has to say what it will
    /// do, to what, and why those and not the others.
    private var reclaimHelp: String {
        let count = model.staleGroups.count
        let names = model.staleGroups.prefix(4).map { model.label(for: $0) }
        let listed = names.joined(separator: ", ")
        let more = count > names.count ? " and \(count - names.count) more" : ""
        return "Quit \(count) agent\(count == 1 ? "" : "s") that have written "
            + "nothing to their terminal for over an hour, freeing "
            + "\(model.reclaimableBytes.byteString): \(listed)\(more).\n\n"
            + "Each is asked to exit cleanly, together with the child processes "
            + "it started — dev servers, MCP servers, the caffeinate that has "
            + "been keeping this Mac awake. Agents that are working, and any "
            + "waiting on a build they started, are never included."
    }
}

/// The header's one graph.
///
/// It sits in the gap on the right rather than under the numbers because a
/// chart 68 points wide is a decoration; one this size can actually be read.
/// Which figure it plots is chosen by clicking that figure, and clicking the
/// graph itself changes how far back it looks.
private struct HeaderGraph: View {
    @EnvironmentObject private var model: CorralViewModel
    /// The column under the pointer, when there is one.
    @State private var probe: TrendGraph.Probe?

    var body: some View {
        let metric = model.trendMetric
        let columns = model.trends.series(for: metric).columns(model.trendRange)
        let recorded = columns.compactMap { $0 }.count

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(metric.label.uppercased())
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(Theme.trend)
                Text(model.trendRange.label)
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Theme.faint)
                Spacer(minLength: 4)
                // The graph has no axis, so this number is what gives the bars
                // a scale. Under the pointer it becomes the reading for that
                // column instead — docked rather than floating, because a chip
                // following the cursor would cover the twenty points of plot it
                // is trying to explain, and because it appears instantly rather
                // than after a tooltip's delay.
                Text(probeReading(metric) ?? reading(metric))
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(probe == nil ? Theme.subtle : Theme.trend)
            }

            if recorded >= 3 {
                TrendGraph(
                    columns: columns,
                    range: model.trendRange,
                    zeroBased: metric.zeroBased,
                    onProbe: { probe = $0 }
                )
                .frame(maxWidth: .infinity)
            } else {
                // Two samples is a segment, not a trend. Saying it is still
                // filling is better than drawing a shape that means nothing.
                HStack {
                    Text("collecting…")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.faint)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .pressable(cornerRadius: 7) { model.cycleTrendRange() }
        .pointerCursor()
        .help(
            "\(metric.label) over the last \(model.trendRange.label), in "
            + "30-second steps. Point at a column to read its value and when it "
            + "was. Click to switch between 15m, 1h and 3h; click a figure on "
            + "the left to plot it instead. A missing column is a stretch when "
            + "Corral was not running."
        )
    }

    /// The live value, in the metric's own units.
    private func reading(_ metric: TrendMetric) -> String {
        format(model.trends.series(for: metric).latest ?? 0, metric)
    }

    /// What the hovered column held, and how far back it sits.
    private func probeReading(_ metric: TrendMetric) -> String? {
        guard let probe else { return nil }
        // The rightmost column is the live one; calling it "10s ago" would be
        // precision the grid does not have.
        let when = probe.age < model.trendRange.sliceSeconds
            ? "now"
            : "\(probe.age.durationString) ago"
        return "\(format(probe.value, metric)) · \(when)"
    }

    private func format(_ value: Double, _ metric: TrendMetric) -> String {
        switch metric {
        case .cpu: return String(format: "%.2f cores", value)
        case .memory: return UInt64(max(0, value)).byteString
        case .agents, .projects: return String(format: "%.0f", value)
        }
    }
}

struct BannerView: View {
    @EnvironmentObject private var model: CorralViewModel
    let banner: CorralViewModel.Banner

    var body: some View {
        let color: Color = banner.kind == .success
            ? Theme.Severity.active.color
            : Theme.Severity.stale.color
        HStack(spacing: 8) {
            Image(systemName: banner.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            Text(banner.text).font(.system(size: 11.5))
            Spacer()
            Button {
                model.banner = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(color.opacity(0.10))
    }
}

// ─ Filter bar ───────────────────────────────────────────────────────────────

private struct FilterBar: View {
    @EnvironmentObject private var model: CorralViewModel

    var body: some View {
        HStack(spacing: 6) {
            chip(title: "All", count: model.groups.count, tool: nil)
            ForEach(model.presentTools) { tool in
                chip(title: tool.displayName, count: model.count(of: tool), tool: tool)
            }
            Spacer(minLength: 10)
            SortMenu()
            StateLegendButton()
            SearchField(text: $model.query, placeholder: "Project, tool, pid…")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }

    private func chip(title: String, count: Int, tool: Tool?) -> some View {
        let selected = model.toolFilter == tool
        let color = tool.map(Theme.accent(for:)) ?? Color.primary
        return Button {
            model.toolFilter = selected ? nil : tool
        } label: {
            HStack(spacing: 5) {
                if let tool { Image(systemName: tool.symbol).font(.system(size: 9)) }
                Text(title).font(.system(size: 11, weight: .medium))
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(selected ? color : Theme.faint)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color.opacity(selected ? 0.15 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(color.opacity(selected ? 0.4 : 0), lineWidth: 1)
            )
            .foregroundStyle(selected ? color : Theme.subtle)
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }
}

/// How the list is ordered.
///
/// Four orders, each with its own obvious direction, so choosing one does not
/// also mean choosing a direction. Choosing the one already in use reverses it
/// — the table-header idiom, minus the table.
private struct SortMenu: View {
    @EnvironmentObject private var model: CorralViewModel

    var body: some View {
        Menu {
            ForEach(AgentSort.allCases) { option in
                Button {
                    model.apply(sort: option)
                } label: {
                    if model.sort == option {
                        Label(
                            "\(option.label) — \(direction(option))",
                            systemImage: model.sortReversed ? "arrow.up" : "arrow.down"
                        )
                    } else {
                        Label(option.label, systemImage: option.symbol)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: model.sortReversed ? "arrow.up" : "arrow.down")
                    .font(.system(size: 9, weight: .semibold))
                Text(model.sort.label)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Theme.subtle)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointerCursor()
        .help("Sorted by \(model.sort.label.lowercased()), \(direction(model.sort)). "
            + "Pick the same one again to reverse it.")
    }

    /// What the current arrow means, in words — "largest first" is a thing you
    /// can read, an arrow on its own is a thing you have to work out.
    private func direction(_ option: AgentSort) -> String {
        guard model.sortReversed else { return option.naturalDirection }
        switch option {
        case .uptime: return "newest first"
        case .memory: return "smallest first"
        case .cpu: return "quietest first"
        case .project: return "Z to A"
        }
    }
}

/// What the coloured dot means, in the app rather than in a README nobody has
/// open. Five states that look similar at a glance need somewhere to be
/// explained, and the honest limits of the detection belong in the same place.
private struct StateLegendButton: View {
    @State private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(Theme.faint)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help("What the status colours mean")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            StateLegend()
        }
    }
}

private struct StateLegend: View {
    private static let rows: [(AgentState, String)] = [
        (.working, "Using the CPU, or writing to its terminal right now."),
        (.waiting, "Parked, but a build, test run or MCP server it started is busy. Waiting on its own work."),
        (.idle, "Nothing for under an hour. Normal between prompts."),
        (.stale, "Nothing for an hour to a day. Worth a look."),
        (.abandoned, "Nothing for over a day. Almost certainly forgotten."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Agent status")
                .font(.system(size: 12, weight: .semibold))

            VStack(alignment: .leading, spacing: 9) {
                ForEach(Self.rows, id: \.0) { state, description in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Theme.color(for: state))
                            .frame(width: 7, height: 7)
                            .padding(.top, 4)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(state.label)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.color(for: state))
                            Text(description)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.subtle)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 6) {
                Text("How it is measured")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Theme.faint)
                Text(
                    "Corral watches two things: CPU use, and the last write to the "
                    + "agent's terminal. It cannot see the network, so an agent "
                    + "waiting on a reply from the model is doing neither. CLI agents "
                    + "animate a thinking indicator while they wait, which counts as "
                    + "output — so that gap usually stays green."
                )
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.subtle)
                .fixedSize(horizontal: false, vertical: true)
                Text(
                    "An agent with no controlling terminal has only CPU to go on, and "
                    + "its idle time can only reach back to when Corral opened. Those "
                    + "rows say so when you hover them, and are never bulk-stopped."
                )
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.subtle)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 330)
    }
}

// ─ List ─────────────────────────────────────────────────────────────────────

private struct AgentList: View {
    @EnvironmentObject private var model: CorralViewModel

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(model.visibleGroups) { group in
                    AgentRow(group: group)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
        }
    }
}

private struct AgentRow: View {
    @EnvironmentObject private var model: CorralViewModel
    @ObservedObject private var versions = AgentVersionChecker.shared
    let group: AgentGroup
    @State private var hovering = false
    @State private var pressed = false
    @State private var confirmingStop = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Always the group's activity, never the root process alone — see
    /// `GroupActivity`.
    private var activity: GroupActivity { model.groupActivity(for: group) }
    private var state: AgentState { activity.state }
    private var stateColor: Color { Theme.color(for: state) }
    private var accent: Color { Theme.accent(for: group.root.tool) }
    private var isExpanded: Bool { model.expanded.contains(group.root.pid) }
    /// What brig's monitor knows about this row, when it is a sandbox.
    private var sandbox: BrigSandbox? { model.sandbox(for: group) }

    /// Where the running version stands. A sandbox's number is its image's,
    /// not a copy on this Mac, so it is never measured.
    private var freshness: AgentVersions.Freshness? {
        guard group.sandbox == nil else { return nil }
        return versions.freshness(tool: group.root.tool, version: group.root.version)
    }

    /// Green at the latest release, amber when this Mac has nothing newer but
    /// the publisher does, and the tool's own colour otherwise — including a
    /// version a newer copy on this Mac has already overtaken.
    private var versionColor: Color {
        switch freshness {
        case .latest?: return Theme.Severity.active.color
        case .newestInstalled?: return Theme.Severity.stale.color
        case .older?, nil: return accent
        }
    }

    private var versionHelp: String {
        let tool = group.root.tool
        switch freshness {
        case .latest?:
            return "The latest release."
        case .newestInstalled?:
            let release = versions.release(of: tool).map { " (\($0))" } ?? ""
            return "The newest copy on this Mac, but a newer release\(release) is out."
        case .older?:
            let newest = versions.newestInstalled(of: tool).map { " (\($0))" } ?? ""
            return "A newer copy\(newest) is already on this Mac. This agent started before it; "
                + "a new session runs it."
        case nil:
            return ""
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            summary
            if isExpanded {
                VStack(spacing: 0) {
                    Divider().opacity(0.35).padding(.leading, 46)
                    DetailPanel(group: group)
                }
                .transition(.opacity)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .fill(Theme.rowBackground.opacity(hovering ? 1 : 0.75))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                        .fill(Theme.pressedShade.opacity(pressed ? 1 : 0))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.rowCorner, style: .continuous)
                .strokeBorder(
                    model.selection == group.root.pid ? accent.opacity(0.55) : Theme.hairline,
                    lineWidth: 1
                )
        )
        .overlay(alignment: .leading) {
            // A colour spine: the tool, readable at a glance down the list.
            RoundedRectangle(cornerRadius: 2)
                .fill(accent)
                .frame(width: 3)
                .padding(.vertical, 10)
                .padding(.leading, 1)
        }
        .onHover { hovering = $0 }
        .confirmationDialog(
            group.sandbox == nil
                ? "Stop \(model.label(for: group))?"
                : "Stop sandbox \(model.label(for: group))?",
            isPresented: $confirmingStop,
            titleVisibility: .visible
        ) {
            if group.sandbox != nil {
                // One way only: brig's. See `CorralViewModel.stopSandbox`.
                Button("Stop Sandbox") { model.stop(group, force: false) }
                    .disabled(group.sandbox?.ref == nil)
            } else {
                Button("Quit") { model.stop(group, force: false) }
                Button("Force Quit", role: .destructive) { model.stop(group, force: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(stopMessage)
        }
        .contextMenu {
            if let tag = group.sandbox {
                Button("Stop Sandbox") { model.stop(group, force: false) }
                    .disabled(tag.ref == nil)
                if let ref = tag.ref {
                    Button("Open Shell in Terminal") { _ = model.brig.openShell(ref: ref) }
                }
                Divider()
                Button("Reveal Home in Finder") { model.revealInFinder(group) }
                    .disabled(tag.home == nil && group.root.workingDirectory == nil)
                Button("Copy Details") { model.copyDetails(group) }
            } else {
                Button("Quit") { model.stop(group, force: false) }
                Button("Force Quit") { model.stop(group, force: true) }
                Divider()
                Button("Reveal Project in Finder") { model.revealInFinder(group) }
                Button("Copy Details") { model.copyDetails(group) }
            }
        }
    }

    private var stopMessage: String {
        if let tag = group.sandbox {
            guard let ref = tag.ref else {
                return "brig did not start this VM, so brig cannot stop it, and Corral "
                    + "will not pull a VM out from under the runtime that runs it."
            }
            return "Runs \u{201C}brig stop \(ref)\u{201D}: the VM shuts down, freeing "
                + "\(group.totalResidentBytes.byteString), and \(tag.agentName) inside it ends "
                + "with it. The sandbox and its home are kept."
        }
        let childCount = group.children.count
        let children = childCount == 0
            ? ""
            : " and \(childCount) child process\(childCount == 1 ? "" : "es") it started"
        return "This ends the agent\(children), freeing \(group.totalResidentBytes.byteString). "
            + "Quit lets it exit cleanly; Force Quit is immediate and loses anything in flight."
    }

    // ─ Summary line ─────────────────────────────────────────────────────────

    private var summary: some View {
        HStack(spacing: 12) {
            // Everything but Stop is one button, so the press shows the moment
            // it lands and a drag off the row cancels. Stop stays outside it:
            // nesting it would make the one control you must never hit by
            // mistake part of the target that opens the details.
            Button(action: toggleDetails) {
                HStack(spacing: 12) {
                    if let tag = group.sandbox {
                        SandboxGlyph(agentTool: tag.agentTool, size: 18)
                            .frame(width: 22)
                    } else {
                        ToolGlyph(
                            tool: group.root.tool,
                            executablePath: group.root.executablePath,
                            terminal: group.root.tty != nil,
                            size: 18
                        )
                        .frame(width: 22)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            // The project is the identity. The tool and version are
                            // context — the exact inversion of what Activity Monitor
                            // shows you, which is a version number and nothing else.
                            Text(model.label(for: group))
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            if group.root.tool.isProjectScoped, group.root.projectName == nil {
                                Pill(text: "no project", color: Theme.faint)
                            }
                            Pill(text: group.root.title, color: versionColor)
                                .help(versionHelp)
                            if let pill = longCommandPill {
                                Pill(text: pill.text, color: pill.color, filled: true)
                                    .help(pill.help)
                            }
                            if let tag = group.sandbox {
                                Pill(
                                    text: tag.agentName,
                                    color: tag.agentTool.map(Theme.accent(for:)) ?? Theme.subtle
                                )
                                if tag.vmMissing {
                                    Pill(text: "VM gone", color: Theme.Severity.stale.color)
                                }
                            }
                        }
                        HStack(spacing: 6) {
                            Text(pathLine)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(Theme.faint)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }

                        // For a sandbox, who the agent inside is signed in as —
                        // its own home, so often not the account on the Mac.
                        if let account = sandbox?.account {
                            HStack(spacing: 5) {
                                Text("ACCOUNT")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Theme.faint)
                                Text(account.email ?? account.displayName ?? "signed in")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.faint)
                                    .lineLimit(1)
                                if let detail = account.detail {
                                    Text(detail)
                                        .font(.system(size: 9))
                                        .foregroundStyle(Theme.faint)
                                }
                            }
                        }

                        // The last thing the agent said or did, from the log the tool
                        // writes for itself. Only some tools keep one, so the row has
                        // to read correctly without this line as well as with it.
                        if let note = model.sessionActivity(for: group) {
                            HStack(spacing: 5) {
                                // Set apart by weight and case, not by fading it
                                // further: below `faint` a label stops being legible.
                                Text(note.fromSubagent ? "SUBAGENT" : "LAST")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Theme.faint)
                                Text(note.summary)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.faint)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text(Date().timeIntervalSince(note.at).durationString)
                                    .font(.system(size: 9))
                                    .foregroundStyle(Theme.faint)
                            }
                        }
                    }

                    Spacer(minLength: 8)

                    contextMetric
                    tokenMetric
                    metric(group.totalResidentBytes.byteString, "memory")
                    metric(group.root.uptime.durationString, "up")
                    stateBadge

                    // A disclosure *indicator*, not a button. It used to be the only
                    // way to open the details, which put an 18-point target next to
                    // Stop — the one control in the row you must never hit by mistake.
                    // The whole bar opens the details now, so this only has to say
                    // that it can be opened.
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(Theme.faint.opacity(hovering ? 1 : 0.6))
                        .frame(width: 14)
                }
                .padding(.leading, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(pressed: $pressed))
            .accessibilityHint(isExpanded ? "Hide details" : "Show child processes and paths")

            Button {
                confirmingStop = true
            } label: {
                Image(systemName: "stop.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(hovering ? Theme.Severity.abandoned.color : Theme.faint)
                    // A comfortable target, and its own shape so the padding
                    // is clickable rather than just decorative.
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(stopHelp)
            .padding(.trailing, 14)
        }
    }

    /// Opens or closes the details, animated here at the click and nowhere
    /// else. The list is rebuilt every two seconds, and a refresh must never
    /// slide rows about; the chevron and the panel share this one transaction,
    /// so they turn and fade as one. With Reduce Motion the panel just appears.
    private func toggleDetails() {
        model.selection = group.root.pid
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            model.toggleExpanded(group.root.pid)
        }
    }

    /// The second line: where the agent works, or for a sandbox what the
    /// machine is.
    private var pathLine: String {
        if let tag = group.sandbox {
            let place = group.root.displayPath
                ?? tag.home.map { $0.hasPrefix(NSHomeDirectory()) ? "~" + $0.dropFirst(NSHomeDirectory().count) : $0 }
            return [tag.machineSummary, place].compactMap { $0 }.joined(separator: " · ")
        }
        return group.root.displayPath ?? group.root.executablePath ?? "—"
    }

    /// Commands the agent started and left running past the alert age: how
    /// many, and how long the oldest has run. Amber at first, red after a
    /// day. The details list them, each with its own Stop.
    private var longCommandPill: (text: String, color: Color, help: String)? {
        let now = Date()
        let long = model.longCommands(for: group, now: now)
        guard let oldest = long.first else { return nil }
        let age = oldest.age(asOf: now)
        let text = long.count == 1
            ? "command \(age.durationString)"
            : "\(long.count) commands \(age.durationString)"
        let color = age >= 86_400 ? Theme.Severity.abandoned.color : Theme.Severity.stale.color
        let lines = long.map { command in
            "\(command.summary) — \(command.age(asOf: now).durationString), "
                + LongCommandAlerts.inlineCost(
                    cpuLoad: model.load(of: command), bytes: command.residentBytes
                )
        }
        let help = (["Still running, started by this agent:"] + lines
            + ["Open the row to stop one without stopping the agent."])
            .joined(separator: "\n")
        return (text, color, help)
    }

    private var stopHelp: String {
        if let tag = group.sandbox {
            return tag.ref.map { "Stop this sandbox with brig stop \($0)" }
                ?? "brig did not start this VM, so Corral does not stop it"
        }
        let count = group.children.count
        guard count > 0 else { return "Stop this agent" }
        return "Stop this agent and the \(count) process\(count == 1 ? "" : "es") "
            + "it started"
    }

    /// How full this agent's conversation is, in the row itself.
    ///
    /// The Usage tab lists the same numbers together, which answers "where am I
    /// across everything". This answers the other question, the one you have
    /// while looking at one agent: is *this* the one that is about to need
    /// compacting. Coloured rather than plain, because at a glance the colour is
    /// the whole message and the number is the detail.
    ///
    /// Absent for tools that do not record it, and for an agent whose log could
    /// not be told from its neighbour's. A row reads correctly without it.
    @ViewBuilder
    private var contextMetric: some View {
        if let use = model.sessionContext(for: group) {
            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.0f%%", (use.fraction * 100).rounded()))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Meter.tint(for: use.fraction))
                Meter(
                    fraction: use.fraction,
                    tint: Meter.tint(for: use.fraction),
                    height: 3,
                    track: Color.primary.opacity(0.09)
                )
                .frame(width: 44)
                Text("CONTEXT")
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(Theme.faint)
            }
            .frame(minWidth: 52, alignment: .trailing)
            .help(contextDetail(use))
        }
    }

    /// What this agent has spent since it started, with its hour-by-hour
    /// history on hover — see `TokenMetric`. Absent for a tool whose logs
    /// record no spend, and until the first count lands.
    @ViewBuilder
    private var tokenMetric: some View {
        if let usage = model.tokens(for: group), !usage.total.isEmpty {
            TokenMetric(model: model, group: group, usage: usage)
        }
    }

    private func contextDetail(_ use: ContextUse) -> String {
        let tokens = "\(use.usedTokens) of \(use.windowTokens) tokens"
        return use.windowIsCertain
            ? "\(tokens), as the session reported it"
            : "\(tokens). The window size was taken from your configured model, "
                + "not from the session."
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

    private var stateBadge: some View {
        VStack(alignment: .trailing, spacing: 1) {
            HStack(spacing: 4) {
                Circle().fill(stateColor).frame(width: 6, height: 6)
                Text(badgeValue)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(stateColor)
            }
            Text(badgeLabel)
                .font(.system(size: 8, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.faint)
        }
        .frame(minWidth: 66, alignment: .trailing)
        .help(stateHelp)
    }

    private var badgeValue: String {
        switch state {
        case .starting:
            return "—"
        case .working:
            // A percentage only when there is one worth printing; an agent
            // streaming a reply spends almost no CPU doing it, and "0%" next
            // to "working" reads as a contradiction.
            return activity.root.cpuLoad >= AgentInventory.idleThreshold
                ? String(format: "%.0f%%", activity.root.cpuLoad * 100)
                : "now"
        case .waiting:
            return String(format: "%.0f%%", (activity.busiestChild?.load ?? 0) * 100)
        case .idle, .stale, .abandoned:
            return activity.idleFor?.durationString ?? "—"
        }
    }

    /// For a waiting group the label names *what* it is waiting on, which is
    /// the useful half: "dev server" and "tooling" call for different reactions.
    private var badgeLabel: String {
        switch state {
        case .working:
            return activity.root.cpuLoad >= AgentInventory.idleThreshold ? "cpu" : "working"
        case .waiting:
            return activity.busiestChild?.role.label ?? "waiting"
        default:
            return state.label
        }
    }

    /// The whole explanation, in the place someone will look for it. Provenance
    /// is part of it: an idle time measured from the terminal is real history,
    /// one measured from Corral's own uptime is not.
    private var stateHelp: String {
        switch state {
        case .starting:
            return "Just appeared — Corral needs a second sample before it can "
                + "say whether this is working or parked."
        case .working:
            if activity.root.cpuLoad >= AgentInventory.idleThreshold {
                return "Using \(String(format: "%.0f%%", activity.root.cpuLoad * 100)) "
                    + "of one core right now."
            }
            if group.sandbox != nil {
                return "Writing to \(group.root.tty ?? "its terminal") right now — the "
                    + "terminal attached to the sandbox, where the agent inside draws its screen."
            }
            return "Writing to \(group.root.tty ?? "its terminal") right now — "
                + "streaming a reply, or animating its thinking indicator."
        case .waiting:
            let role = activity.busiestChild?.role.label ?? "a child process"
            return "The agent itself is parked, but the \(role) it started is "
                + "using the CPU. It is waiting on its own work, not idle."
        case .idle, .stale, .abandoned:
            let where_ = group.root.tty ?? "its terminal"
            let provenance = activity.idleIsMeasuredFromTerminal
                ? "No output to \(where_) for this long — measured from the "
                    + "terminal, so it counts time before Corral was open."
                : "Quiet since Corral started watching. It may have been idle "
                    + "far longer; with no controlling terminal there is no "
                    + "earlier evidence to read."
            let advice = state == .abandoned
                ? " Over a day — almost certainly forgotten."
                : (state == .stale ? " Worth a look." : "")
            return provenance + advice
        }
    }
}

// ─ Detail panel ─────────────────────────────────────────────────────────────

private struct DetailPanel: View {
    @EnvironmentObject private var model: CorralViewModel
    let group: AgentGroup

    var body: some View {
        if let tag = group.sandbox {
            SandboxDetail(group: group, tag: tag)
        } else {
            agentDetail
        }
    }

    private var agentDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 26) {
                field("PID", "\(group.root.pid)")
                field("Parent", "\(group.root.ppid)")
                if let tty = group.root.tty { field("Terminal", tty) }
                field("CPU time", group.root.cpuSeconds.cpuTimeString)
                // Its counterpart from the agent's own logs: kept the same way,
                // a running total since the process started.
                if let usage = model.tokens(for: group), !usage.total.isEmpty {
                    field(
                        usage.total.isCredits ? "Credits" : "Tokens",
                        TokenFormat.compact(usage.total)
                    )
                }
                field("Started", group.root.startedAt.formatted(date: .abbreviated, time: .shortened))
            }

            if let path = group.root.executablePath {
                field("Executable", path, monospaced: true)
            }
            if !group.root.arguments.isEmpty {
                field("Command", group.root.arguments.joined(separator: " "), monospaced: true)
            }

            let commands = model.visibleCommands(for: group)
            if !commands.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("RUNNING COMMANDS (\(commands.count))")
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(0.7)
                        .foregroundStyle(Theme.faint)
                    ForEach(commands) { command in
                        CommandRow(command: command)
                    }
                }
                .padding(.top, 2)
            }

            if !group.children.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("CHILD PROCESSES (\(group.children.count))")
                        .font(.system(size: 8.5, weight: .semibold))
                        .tracking(0.7)
                        .foregroundStyle(Theme.faint)
                    ForEach(group.children) { child in
                        ChildRow(child: child)
                    }
                }
                .padding(.top, 2)
            }

            HStack(spacing: 8) {
                Button("Reveal Project") { model.revealInFinder(group) }
                    .disabled(group.root.workingDirectory == nil)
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

/// One command the agent started and has not finished, with its own Stop.
///
/// Stopping it ends the command and everything under it — `flutter run` and
/// the Dart VM, `npm start` and its server — and leaves the agent alone; the
/// agent sees its command end, as it would if the command had failed.
private struct CommandRow: View {
    @EnvironmentObject private var model: CorralViewModel
    @ObservedObject private var watch = LongCommandWatch.shared
    let command: RunningCommand
    @State private var confirming = false

    var body: some View {
        let now = Date()
        let age = command.age(asOf: now)
        let load = model.load(of: command)
        HStack(spacing: 8) {
            Image(systemName: "terminal")
                .font(.system(size: 9))
                .foregroundStyle(Theme.faint)
                .frame(width: 14)
            Text(command.summary)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(command.script)
            Spacer(minLength: 8)
            Text(String(format: "%.0f%%", load * 100))
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.subtle)
                .help("CPU, the command and everything it started")
            Text(command.residentBytes.byteString)
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.subtle)
            Text(age.durationString)
                .font(.system(size: 10.5, weight: age >= watch.markAfter ? .semibold : .regular, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(ageColor(age))
                .frame(minWidth: 34, alignment: .trailing)
                .help("Running since \(command.startedAt.formatted(date: .abbreviated, time: .shortened))")
            Button("Stop") { confirming = true }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .help("Stop this command (\(command.processes.count) process"
                    + "\(command.processes.count == 1 ? "" : "es")); the agent keeps running")
        }
        .confirmationDialog(
            "Stop \(command.summary)?",
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            Button("Stop Command") { model.stop(command, force: false) }
            Button("Force Quit", role: .destructive) { model.stop(command, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Ends the command and the \(command.processes.count) process"
                + "\(command.processes.count == 1 ? "" : "es") under it, freeing "
                + "\(command.residentBytes.byteString). The agent keeps running and sees "
                + "the command end.")
        }
    }

    private func ageColor(_ age: TimeInterval) -> Color {
        if age >= 86_400 { return Theme.Severity.abandoned.color }
        if age >= watch.markAfter { return Theme.Severity.stale.color }
        return Theme.subtle
    }
}

private struct ChildRow: View {
    let child: AgentProcess

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: child.role.symbol)
                .font(.system(size: 9))
                .foregroundStyle(Theme.faint)
                .frame(width: 14)
            Text(child.comm)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
            Pill(text: child.role.label, color: roleColor)
            // Verbatim: a pid is an identifier, not a quantity, and the localised
            // form put a thousands separator in it ("pid 63.355").
            Text(verbatim: "pid \(child.pid)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.faint)
            Spacer()
            Text(child.residentBytes.byteString)
                .font(.system(size: 10.5, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.subtle)
        }
    }

    private var roleColor: Color {
        switch child.role {
        case .mcpServer: return Theme.accent(for: .codex)
        case .powerAssertion: return Theme.Severity.stale.color
        default: return Theme.faint
        }
    }
}

// ─ Empty state ──────────────────────────────────────────────────────────────

private struct EmptyState: View {
    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "checkmark.circle")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.Severity.active.color)
            Text("Nothing running")
                .font(.system(size: 15, weight: .medium))
            Text("No Claude, Codex, Cursor, Kiro or Antigravity processes, and no brig sandboxes, are using your machine.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.faint)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
