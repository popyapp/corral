import AppKit
import UserNotifications

/// Tells you when a command an agent started has been running for hours.
///
/// The list already shows every agent; what it did not show is the `flutter
/// run` an agent sent to the background three days ago, still keeping a
/// simulator and a Dart VM busy for a task that ended the same afternoon.
/// Nobody looks at the list often enough to catch that, so Corral says it:
/// once when a command passes the age set in Settings, and again each time
/// its age doubles.
///
/// A notification about one command can stop it from the banner. A pid is
/// reused, so the banner carries the command's start time too, and the stop
/// goes through only if the same process is still running.
@MainActor
final class LongCommandWatch: NSObject, ObservableObject {

    static let shared = LongCommandWatch()

    static let thresholdKey = "longCommandAlertSeconds"
    static let toldKey = "longCommandAlertsTold"
    static let category = "corral.longCommand"
    static let stopAction = "corral.longCommand.stop"
    static let thread = "corral.longCommands"

    /// How long a command runs before Corral says so, in seconds. Nought means
    /// never. Remembered; absent means the default.
    @Published var threshold: TimeInterval {
        didSet { UserDefaults.standard.set(threshold, forKey: Self.thresholdKey) }
    }

    /// What macOS has let Corral do. nil until it has been asked, and always
    /// nil where there are no notifications to send — see `canNotify`.
    @Published private(set) var authorization: UNAuthorizationStatus?

    var isEnabled: Bool { threshold > 0 }

    /// The age at which a command is called long, alerts on or off: the row
    /// still marks one when the banners are off.
    var markAfter: TimeInterval { isEnabled ? threshold : LongCommandAlerts.defaultThreshold }

    /// Which step of the ladder each command has been mentioned at, by its key.
    private var told: [String: Int]
    private var nextReview: Date

    /// Checking every two seconds, as the list refreshes, would find nothing
    /// new: the ladder's smallest step is an hour.
    private static let reviewInterval: TimeInterval = 30

    /// Notifications belong to an app bundle. Run as a bare executable —
    /// `swift run`, the tests, the command line — Corral has none, and asking
    /// the notification centre for itself from there raises an exception.
    static var canNotify: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private override init() {
        let defaults = UserDefaults.standard
        threshold = defaults.object(forKey: Self.thresholdKey) == nil
            ? LongCommandAlerts.defaultThreshold
            : max(0, defaults.double(forKey: Self.thresholdKey))
        told = (defaults.dictionary(forKey: Self.toldKey) as? [String: Int]) ?? [:]
        // The first look waits a few seconds: a command's CPU is a difference
        // between two samples, and on the first refresh every one reads idle.
        nextReview = Date().addingTimeInterval(10)
        super.init()
    }

    /// At launch: take the banners' clicks, and offer the stop button on them.
    func start() {
        guard Self.canNotify else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let stop = UNNotificationAction(
            identifier: Self.stopAction,
            title: "Stop Command",
            options: [.destructive]
        )
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.category,
                actions: [stop],
                intentIdentifiers: [],
                options: []
            ),
        ])
        refreshAuthorization()
    }

    func refreshAuthorization() {
        guard Self.canNotify else { return }
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            self.authorization = settings.authorizationStatus
        }
    }

    /// Called on every refresh of the list; looks at most every thirty seconds.
    func review(
        groups: [AgentGroup],
        commands: [pid_t: [RunningCommand]],
        cpuLoad: (RunningCommand) -> Double,
        now: Date = Date()
    ) {
        // Without notifications there is nothing to decide; the row marks long
        // commands on its own.
        guard Self.canNotify, now >= nextReview else { return }
        nextReview = now.addingTimeInterval(Self.reviewInterval)

        let all = commands.values.flatMap { $0 }
        let plan = LongCommandAlerts.plan(
            commands: all,
            told: told,
            threshold: isEnabled ? threshold : 0,
            now: now
        )
        if plan.told != told {
            told = plan.told
            UserDefaults.standard.set(told, forKey: Self.toldKey)
        }
        guard !plan.due.isEmpty else { return }

        let roots = Dictionary(groups.map { ($0.root.pid, $0.root) }, uniquingKeysWith: { a, _ in a })
        let due = plan.due
            .compactMap { command in roots[command.agentPid].map { (command: command, agent: $0) } }
            .sorted { $0.command.startedAt < $1.command.startedAt }
        guard !due.isEmpty else { return }

        let request: UNNotificationRequest
        if due.count == 1, let only = due.first {
            let text = LongCommandAlerts.content(
                for: only.command, agent: only.agent, cpuLoad: cpuLoad(only.command), now: now
            )
            let step = LongCommandAlerts.step(
                age: only.command.age(asOf: now), threshold: threshold
            ) ?? 0
            request = Self.request(
                id: "long-\(only.command.key)-\(step)",
                content: text,
                category: Self.category,
                info: ["agent": Int(only.agent.pid), "command": only.command.key]
            )
        } else {
            request = Self.request(
                id: "long-batch-\(Int(now.timeIntervalSince1970))",
                content: LongCommandAlerts.content(for: due, now: now),
                category: nil,
                info: ["agent": Int(due[0].agent.pid)]
            )
        }
        post(request)
    }

    private static func request(
        id: String,
        content text: LongCommandAlerts.Content,
        category: String?,
        info: [String: Any]
    ) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = text.title
        if !text.subtitle.isEmpty { content.subtitle = text.subtitle }
        content.body = text.body
        content.sound = .default
        content.threadIdentifier = thread
        content.userInfo = info
        if let category { content.categoryIdentifier = category }
        return UNNotificationRequest(identifier: id, content: content, trigger: nil)
    }

    /// macOS asks the first time there is something to say, so the question
    /// arrives next to the reason for it rather than at launch.
    private func post(_ request: UNNotificationRequest) {
        guard Self.canNotify else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            self.authorization = status
            guard status == .authorized || status == .provisional else { return }
            try? await center.add(request)
        }
    }

    /// A banner was clicked, or its stop button pressed.
    fileprivate func respond(action: String, agent: pid_t?, command key: String?) {
        let model = AppState.shared.agents
        if action == Self.stopAction {
            guard let agent, let key,
                  let command = model.runningCommands(forAgent: agent).first(where: { $0.key == key })
            else {
                model.announce("That command has already ended.")
                return
            }
            model.stop(command, force: false)
            return
        }
        guard action == UNNotificationDefaultActionIdentifier else { return }
        if let agent, model.group(withPid: agent) != nil {
            model.expanded.insert(agent)
            AppState.shared.openWindow(selecting: agent)
        } else {
            AppState.shared.openWindow()
        }
    }
}

extension LongCommandWatch: UNUserNotificationCenterDelegate {

    /// Shown even while Corral is in front: the window may be on another tab,
    /// or behind the editor the banner is meant to interrupt.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let agent = (info["agent"] as? Int).map { pid_t($0) }
        let key = info["command"] as? String
        Task { @MainActor in
            LongCommandWatch.shared.respond(action: action, agent: agent, command: key)
            completionHandler()
        }
    }
}
