import AppKit
import Combine
import SwiftUI

/// Corral's settings, in one window, behind ⌘, where a Mac user looks first.
///
/// They used to live in two menus at once — the app menu and the menu bar
/// item — under slightly different names, with nothing behind ⌘, at all. The
/// one setting a first-time user most needs, turning on usage reporting, sat
/// in a submenu between the panel's position and the colour scheme.
///
/// An AppKit window holding a SwiftUI view rather than SwiftUI's own
/// `Settings` scene, because the menu bar item has to be able to open it, and
/// on current macOS a scene of that kind opens only from a SwiftUI view that
/// is on screen — which, for an app that mostly runs with its window closed,
/// is usually none of them.
///
/// Split into tabs along a preferences toolbar, the way every Mac app's
/// settings are: one long form had grown past the point of finding anything in
/// it. The window takes each tab's height, top edge fixed.
@MainActor
enum SettingsWindow {

    /// How `AppState.openWindow` tells this window from the main one.
    static let identifier = NSUserInterfaceItemIdentifier("CorralSettings")

    private static var window: NSWindow?

    /// Brings the window forward, on `pane` when one is given and on the tab
    /// it was left on otherwise.
    static func show(_ pane: SettingsPane? = nil) {
        if let pane { SettingsNavigation.shared.pane = pane }
        let window = self.window ?? make()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private static func make() -> NSWindow {
        let controller = SettingsController()
        let window = NSWindow(contentViewController: controller)
        window.identifier = identifier
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        let toolbar = NSToolbar(identifier: "CorralSettings")
        toolbar.delegate = controller
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        // Kept, not rebuilt, so it opens where it was left.
        window.isReleasedWhenClosed = false
        controller.fit(animated: false)
        window.center()
        // Puts the window back where it was left — at the size of whichever
        // tab it was showing then, which the fit after it puts right.
        window.setFrameAutosaveName("CorralSettings")
        controller.fit(animated: false)
        return window
    }
}

/// The settings window's tabs, in toolbar order.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case usage
    case alerts
    case history
    case updates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .usage: return "Usage"
        case .alerts: return "Alerts"
        case .history: return "History"
        case .updates: return "Updates"
        }
    }

    /// Usage wears the main window's Usage tab's symbol, so the two read as
    /// the same subject.
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .usage: return "gauge.with.needle"
        case .alerts: return "bell.badge"
        case .history: return "clock.arrow.circlepath"
        case .updates: return "arrow.down.circle"
        }
    }
}

/// Which tab the window shows. Remembered, so it reopens on the one it was
/// closed on.
@MainActor
final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()

    nonisolated static let paneKey = "settingsPane"

    @Published var pane: SettingsPane {
        didSet { UserDefaults.standard.set(pane.rawValue, forKey: Self.paneKey) }
    }

    private init() {
        pane = UserDefaults.standard.string(forKey: Self.paneKey).flatMap(SettingsPane.init) ?? .general
    }
}

/// Holds the SwiftUI form, runs the toolbar, and sizes the window to the tab.
///
/// Not `NSTabViewController`: it resizes the window only on a change of tab,
/// and a tab here changes height on its own too — the note that appears when
/// notifications are off, a status line's row going from a button to "On".
private final class SettingsController: NSViewController, NSToolbarDelegate {

    private let navigation = SettingsNavigation.shared
    private let host = NSHostingController(rootView: SettingsView())
    private var watching: AnyCancellable?

    override func loadView() {
        view = NSView()
        // Reports the form's height without pinning the window to it, so the
        // window can be animated there rather than jump.
        host.sizingOptions = [.preferredContentSize]
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        guard watching == nil else { return }
        watching = navigation.$pane.sink { [weak self] pane in self?.reflect(pane) }
    }

    /// The toolbar's selection and the title follow the tab, whoever chose it.
    private func reflect(_ pane: SettingsPane) {
        guard let window = view.window else { return }
        window.title = pane.title
        window.toolbar?.selectedItemIdentifier = NSToolbarItem.Identifier(pane.rawValue)
    }

    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        super.preferredContentSizeDidChange(for: viewController)
        fit(animated: view.window?.isVisible == true)
    }

    /// The form's own size, before SwiftUI has reported one. Proposed no
    /// height at all: the form is fixed at its own, and the frame around it
    /// that pins it to the top would otherwise take whatever is offered.
    private var formSize: NSSize {
        let reported = host.preferredContentSize
        if reported.width > 0, reported.height > 0 { return reported }
        return host.sizeThatFits(in: NSSize(width: SettingsView.width, height: 0))
    }

    /// Resizes the window to the tab, keeping its top edge where it is — the
    /// toolbar stays under the pointer that just clicked it.
    func fit(animated: Bool) {
        guard let window = view.window else { return }
        let size = formSize
        guard size.width > 0, size.height > 0 else { return }
        let old = window.frame
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin.x = old.minX
        frame.origin.y = old.maxY - frame.height
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.size.height = min(frame.height, visible.height)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        guard frame != old else { return }
        window.setFrame(frame, display: true, animate: animated)
    }

    // MARK: Toolbar

    private var identifiers: [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map { NSToolbarItem.Identifier($0.rawValue) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let pane = SettingsPane(rawValue: itemIdentifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(choose(_:))
        return item
    }

    @objc private func choose(_ sender: NSToolbarItem) {
        guard let pane = SettingsPane(rawValue: sender.itemIdentifier.rawValue) else { return }
        navigation.pane = pane
    }
}

/// What the window shows: the chosen tab's form.
struct SettingsView: View {
    static let width: CGFloat = 480

    @ObservedObject private var navigation = SettingsNavigation.shared

    /// Bumped whenever the window comes forward. The status lines live in other
    /// apps' settings files, which can change behind Corral's back, so what
    /// each row says is read again rather than remembered.
    @State private var looked = 0

    var body: some View {
        Group {
            switch navigation.pane {
            case .general: GeneralSettings()
            case .usage: UsageSettings(looked: looked) { looked += 1 }
            case .alerts: AlertSettings()
            case .history: HistorySettings()
            case .updates: UpdateSettings()
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        // Top-aligned while the window animates to the new tab's height.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard (note.object as? NSWindow)?.identifier == SettingsWindow.identifier else { return }
            looked += 1
            // Turned off or on in System Settings since the last look.
            LongCommandWatch.shared.refreshAuthorization()
            CommandHistoryModel.shared.search()
        }
    }
}

/// The usage panel, the menu bar item, the colour scheme.
private struct GeneralSettings: View {
    @ObservedObject private var panels = PanelSettings.shared
    @ObservedObject private var appearance = AppearanceController.shared

    var body: some View {
        Form {
            Section("Display") {
                Picker("Usage panel", selection: Binding(
                    get: { panels.placement },
                    set: { choice in
                        // The same rule the menus enforced: never turn off the
                        // last way back into the app.
                        if choice == .off && !panels.showsMenuBarItem { return NSSound.beep() }
                        panels.placement = choice
                    }
                )) {
                    ForEach(PanelPlacement.allCases) { Text($0.label).tag($0) }
                }

                Toggle(isOn: Binding(
                    get: { panels.showsMenuBarItem },
                    set: { on in
                        if !on && panels.wouldStrandTheApp(turningOffMenuBar: true) {
                            return NSSound.beep()
                        }
                        panels.showsMenuBarItem = on
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show in menu bar")
                        if panels.placement == .off {
                            Text("Stays on while the usage panel is off — otherwise there "
                                + "would be no way back into Corral.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .disabled(panels.showsMenuBarItem && panels.wouldStrandTheApp(turningOffMenuBar: true))

                Picker("Appearance", selection: $appearance.mode) {
                    ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                }
            }
        }
    }
}

/// Where the account figures come from: the status lines, and Kiro's servers.
private struct UsageSettings: View {
    let looked: Int
    let lookAgain: () -> Void

    @ObservedObject private var kiro = KiroAccountSettings.shared

    var body: some View {
        Form {
            Section {
                ForEach(StatusLineSetup.Target.all, id: \.tool) { target in
                    ReportingRow(target: target, looked: looked, lookAgain: lookAgain)
                }
            } header: {
                Text("Status line")
            } footer: {
                Text("Claude Code and Cursor tell a status line what is left of the account "
                    + "and how full each session is, and Corral can be that status line. "
                    + "Each asks first, shows the exact setting, and keeps a copy of the file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Kiro") {
                Toggle(isOn: Binding(
                    get: { kiro.isEnabled },
                    set: { on in on ? KiroAccountSetup.offer() : KiroAccountSetup.turnOff() }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(KiroAccountSetup.title)
                        Text("Asks Kiro's servers what the account has left, every five "
                            + "minutes — one of the three things in Corral that use the network, "
                            + "so it asks before it starts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// Notifications about commands left running.
private struct AlertSettings: View {
    @ObservedObject private var longCommands = LongCommandWatch.shared

    var body: some View {
        Form {
            Section("Long-running commands") {
                Picker(selection: $longCommands.threshold) {
                    Text("Never").tag(0.0)
                    ForEach(LongCommandAlerts.choices, id: \.self) { seconds in
                        Text("After \(LongCommandAlerts.spoken(seconds))").tag(seconds)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notify")
                        Text("A dev server, a flutter run, a watcher: commands an agent "
                            + "starts and leaves running. Corral notifies you when one passes "
                            + "this age, and again each time its age doubles. Each banner can "
                            + "stop its command; the agent keeps running.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if longCommands.isEnabled, longCommands.authorization == .denied {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Notifications for Corral are off in System Settings, so only "
                            + "the list marks these commands.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// The command history: on or off, how long, and deleting it.
private struct HistorySettings: View {
    @ObservedObject private var history = CommandHistoryModel.shared
    @State private var confirmingDelete = false

    var body: some View {
        Form {
            Section("Command history") {
                Toggle(isOn: Binding(
                    get: { history.isEnabled },
                    set: { history.setEnabled($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep a history of agents' commands")
                        Text("Every command Claude Code and Codex run — with where and when it "
                            + "ran and whether it worked, never prompts or output — kept in a "
                            + "file on this Mac and searchable in the Commands tab (⌘6). Tokens "
                            + "and passwords that announce themselves are masked first.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Picker("Keep commands for", selection: $history.retentionDays) {
                    ForEach(CommandHistoryModel.retentionChoices, id: \.self) { days in
                        Text(CommandHistoryModel.retentionLabel(days)).tag(days)
                    }
                }
                .disabled(!history.isEnabled)
            }

            Section {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(history.total > 0
                        ? "\(history.total.formatted()) commands, \(history.bytesOnDisk.byteString)"
                        : "Nothing kept.")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Delete History…") { confirmingDelete = true }
                        .disabled(history.total == 0)
                }
                .confirmationDialog(
                    "Delete all \(history.total.formatted()) commands?",
                    isPresented: $confirmingDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete History", role: .destructive) { history.deleteAll() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(history.isEnabled
                        ? "The commands already kept are deleted and not read back in. New ones "
                            + "are still added while the history is on."
                        : "The commands already kept are deleted.")
                }
            }
        }
    }
}

/// Corral's own updates, and the agents' latest versions.
private struct UpdateSettings: View {
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var agentVersions = AgentVersionChecker.shared

    var body: some View {
        Form {
            Section("Corral") {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { updates.isEnabled == true },
                        set: { updates.setEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Check for updates automatically")
                            Text("Asks GitHub for the latest release when Corral opens and "
                                + "once a day. Nothing else is sent, and nothing is installed.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(updates.summary())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button("Check Now") { updates.check(manual: true) }
                        .disabled(updates.status == .checking)
                }
            }

            Section("Agents") {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Toggle(isOn: Binding(
                        get: { agentVersions.isEnabled == true },
                        set: { agentVersions.setEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ask for the latest agent versions")
                            Text("Colours each version green at the latest release and amber "
                                + "when a newer one is out. Asks npm, Cursor and Kiro every six "
                                + "hours, only for the agents installed here. Codex's own update "
                                + "check is read from its file either way, with nothing sent.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(agentVersions.summary())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button("Check Now") { agentVersions.check() }
                        .disabled(agentVersions.isEnabled != true || agentVersions.status == .checking)
                }
            }
        }
    }
}

/// One agent's status line: whether it reports, and the button that sets it up
/// when it does not.
private struct ReportingRow: View {
    let target: StatusLineSetup.Target
    /// Changes whenever the row should look at the file again. Being an input,
    /// a new value is enough to make SwiftUI read the state afresh.
    let looked: Int
    let lookAgain: () -> Void

    var body: some View {
        let state = StatusLineSetup.state(of: target)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(target.name)
                Text(target.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch state {
            case .installed:
                Label("On", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.Severity.active.color)
            case .absent:
                Button("Set Up…") {
                    StatusLineSetup.offer(target)
                    lookAgain()
                }
            case .taken, .unreadable:
                Button("Details…") {
                    StatusLineSetup.offer(target)
                    lookAgain()
                }
            }
        }
    }
}
