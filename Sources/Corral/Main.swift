import AppKit
import Combine
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        // First, and with no side effects: Claude Code runs this on every
        // status update, so it has to start and finish without touching the
        // process table or drawing anything.
        if args.contains("--statusline") {
            StatusLine.run(tool: StatusLine.tool(from: args))
            return
        }
        if args.contains("--version") {
            print("Corral \(BuildInfo.display)")
            return
        }
        if args.contains("--bench") {
            CLI.bench()
            return
        }
        if args.contains("--disk") {
            CLI.disk()
            return
        }
        if args.contains("--insights") {
            var days = 30
            if let i = args.firstIndex(of: "--days"), args.count > i + 1, let n = Int(args[i + 1]) {
                days = max(1, min(n, 90))
            }
            CLI.insights(days: days, json: args.contains("--json"))
            return
        }
        if args.contains("--commands") {
            CommandsCLI.run(CommandsCLI.options(from: args))
            return
        }
        if args.contains("--list") {
            var filter: String?
            if let i = args.firstIndex(of: "--search"), args.count > i + 1 {
                filter = args[i + 1]
            }
            CLI.list(json: args.contains("--json"), search: filter)
            return
        }
        if args.contains("--help") || args.contains("-h") {
            print("""
            Corral \(BuildInfo.display) — see what your AI coding agents are doing

              Corral               open the window
              Corral --list        print running agents
              Corral --list --search <text>
                                   only agents matching a project, tool or pid
              Corral --disk        print what the tools have left on disk
              Corral --insights [--days N] [--json]
                                   habits and badges from your agent sessions
              Corral --list --json machine-readable output
              Corral --commands [--search <text>] [--project <name>]
                       [--days N] [--failed] [--limit N] [--json]
                                   commands your agents ran, newest last;
                                   needs Command history turned on
              Corral --version     print version
              Corral --statusline <claude|cursor>
                                   status line for that agent; see the menu
            """)
            return
        }
        CorralApp.main()
    }
}

struct CorralApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("Corral", id: AppState.mainWindow) {
            RootView()
                .environmentObject(AppState.shared.agents)
                .environmentObject(AppState.shared.disk)
                .environmentObject(AppState.shared.insights)
                .frame(minWidth: 880, minHeight: 540)
        }
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            // The stock item reads Info.plist directly and cannot show the
            // commit, so it is replaced rather than supplemented — two About
            // items would be worse than one incomplete one.
            CommandGroup(replacing: .appInfo) {
                Button("About Corral") { AboutPanel.show() }
                Button("Check for Updates…") { UpdateChecker.shared.check(manual: true) }
            }
            // Every setting is in one window, behind the shortcut every Mac app
            // uses. They used to sit here as five items of their own, repeated
            // under other names on the menu bar item's menu.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { SettingsWindow.show() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(before: .toolbar) { PaneCommands() }
            // One window, which reopens itself. A second copy of it, from
            // File ▸ New Window, showed the same agents twice and nothing more.
            CommandGroup(replacing: .newItem) {}
            // The stock Help item searches a help book Corral does not have.
            // What it has is an issue tracker, which is where help comes from.
            CommandGroup(replacing: .help) {
                Button("Report a Problem…") { NSWorkspace.shared.open(BuildInfo.supportURL) }
                Button("Corral on GitHub") { NSWorkspace.shared.open(BuildInfo.repositoryURL) }
            }
        }
    }
}

/// The view models outlive the window.
///
/// Corral keeps running with its window closed — the menu bar item is the whole
/// point of it being open at all — so the models cannot be `@StateObject`s owned
/// by a scene that comes and goes. The app delegate needs them too, for the
/// status item.
@MainActor
final class AppState {
    static let shared = AppState()
    let agents = CorralViewModel()
    let disk = DiskViewModel()
    let insights = InsightsViewModel()

    static let mainWindow = "main"

    /// SwiftUI's own way of opening the window, handed over by the root view
    /// the first time it appears. See `openWindow(selecting:)` for why the
    /// AppKit way is not enough.
    var windowOpener: (() -> Void)?

    /// Bring the window back, from wherever it was asked for — the menu bar
    /// item, a double-click on the rail, a row in the status menu.
    ///
    /// The app may be out of the Dock by now (see
    /// `applicationShouldTerminateAfterLastWindowClosed`), so the tile comes
    /// back first. An existing window is ordered front. A closed one has to
    /// be made again, and `newWindowForTab:` — which did that while the app
    /// stayed in the Dock — goes nowhere once it has left: the responder
    /// chain it travels has no window in it. SwiftUI's `openWindow` action
    /// creates the scene's window directly, so that is what is used, with
    /// the old action as the fallback for a launch where no view has handed
    /// it over yet. Activation waits a turn of the run loop, because a policy
    /// change and an activation in the same breath lose the activation.
    func openWindow(selecting pid: pid_t? = nil) {
        if let pid { agents.selection = pid }
        NSApp.setActivationPolicy(.regular)
        // The main window, not whichever window is in front: with Settings open,
        // "Open Corral" would otherwise bring Settings forward and stop there.
        if let window = NSApp.windows.first(where: {
            $0.canBecomeMain && $0.isVisible && $0.identifier != SettingsWindow.identifier
        }) {
            window.makeKeyAndOrderFront(nil)
        } else if let windowOpener {
            windowOpener()
        } else {
            NSApp.sendAction(#selector(NSApplication.newWindowForTab(_:)), to: nil, from: nil)
        }
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible })?
                .makeKeyAndOrderFront(nil)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: StatusItemController?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        MainActor.assumeIsolated {
            // Before the first window is drawn, so a dark-mode launch never
            // flashes light.
            AppearanceController.shared.apply()

            // The menu bar item is now optional, so it is created and destroyed
            // from the setting rather than owned outright.
            PanelSettings.shared.$showsMenuBarItem
                .removeDuplicates()
                .sink { [weak self] shows in
                    MainActor.assumeIsolated {
                        if shows {
                            guard self?.statusItem == nil else { return }
                            self?.statusItem = StatusItemController(
                                model: AppState.shared.agents
                            )
                        } else {
                            self?.statusItem?.removeFromStatusBar()
                            self?.statusItem = nil
                        }
                    }
                }
                .store(in: &cancellables)

            EdgePanelController.shared.apply(model: AppState.shared.agents)

            // Asks the first time, then checks only if the answer was yes.
            UpdateChecker.shared.start()
            // The same, for the agents' versions; waits for the question above.
            AgentVersionChecker.shared.start()
            // Before the first banner, so a click on one is never missed.
            LongCommandWatch.shared.start()
            // Catches up on the transcripts written while Corral was closed,
            // if the history is on.
            CommandHistoryModel.shared.start()
        }

        // Closing the last window is when Corral leaves the Dock. See
        // `applicationShouldTerminateAfterLastWindowClosed`.
        NotificationCenter.default
            .publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] notification in
                guard let window = notification.object as? NSWindow, window.canBecomeMain
                else { return }
                MainActor.assumeIsolated { self?.leaveTheDockIfNothingIsOpen(closing: window) }
            }
            .store(in: &cancellables)
    }

    /// The token ledger saves on a timer, and quitting is the one moment the
    /// next tick will never come.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppState.shared.agents.flushTokens() }
    }

    /// Closing the window puts Corral in the background rather than quitting.
    /// A monitor you have to keep a window open for is not a monitor; the menu
    /// bar item stays, and Quit is on its menu.
    ///
    /// Background means background: the Dock icon goes too. An app that keeps
    /// a Dock tile with no window behind it is the thing people force-quit to
    /// tidy up, and the usage panel on the screen edge and the menu bar item
    /// are the two ways back in. Opening the window from either brings the
    /// tile back for as long as the window is open, so ⌘-Tab works while
    /// there is something to switch to.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @MainActor
    private func leaveTheDockIfNothingIsOpen(closing window: NSWindow) {
        // Asked after the close has happened: the notification arrives before
        // the window is gone, so it would still count itself.
        DispatchQueue.main.async {
            let stillOpen = NSApp.windows.contains {
                $0 !== window && $0.canBecomeMain && $0.isVisible
            }
            guard !stillOpen else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Reopening — from the Dock while it is there, or from `open -a Corral`
    /// once it is not — brings a window back, and the Dock tile with it.
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows: Bool
    ) -> Bool {
        if !hasVisibleWindows {
            NSApp.setActivationPolicy(.regular)
            MainActor.assumeIsolated { AppState.shared.agents.selection = nil }
        }
        return true
    }
}
