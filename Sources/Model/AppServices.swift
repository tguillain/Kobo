import AppKit
import Observation
import ServiceManagement
import UserNotifications

/// Opening Kōbō when the user logs in, through macOS's login items.
@Observable
@MainActor
final class LoginItem {
    private(set) var isEnabled = false
    /// Registered, but the user still has to allow it in System Settings › General › Login Items.
    private(set) var needsApproval = false
    private(set) var lastError: String?

    init() {
        refresh()
    }

    func refresh() {
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
        if needsApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}

/// The macOS notification shown when a workflow ends on its own, finished or failed;
/// clicking it opens the project's workflow.
final class WorkflowNotifier: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = WorkflowNotifier()
    private static let pathKey = "repositoryPath"
    private static let updateKey = "update"
    private static let sessionKey = "sessionID"
    private static let permissionKey = "permissionID"
    private static let permissionCategory = "kobo-permission"
    private static let allowAction = "allow"
    private static let denyAction = "deny"

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.permissionCategory,
                actions: [
                    UNNotificationAction(identifier: Self.allowAction, title: "Autoriser"),
                    UNNotificationAction(identifier: Self.denyAction, title: "Refuser", options: .destructive),
                ],
                intentIdentifiers: []
            ),
        ])
    }

    /// A session waits for the user: a permission to give (with Autoriser / Refuser) or the end of Claude's turn.
    /// One notification per session, the newest replacing the last.
    func notifySession(id: String, title: String, body: String, permissionID: String?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = id
        var info: [String: String] = [Self.sessionKey: id]
        if let permissionID {
            info[Self.permissionKey] = permissionID
            content.categoryIdentifier = Self.permissionCategory
        }
        content.userInfo = info
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "session-\(id)", content: content, trigger: nil))
    }

    func clearSession(id: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["session-\(id)"])
    }

    /// Asked the first time a workflow starts, when a notification may follow.
    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    @MainActor
    func notify(_ run: WorkflowRun) {
        let content = UNMutableNotificationContent()
        let project = URL(fileURLWithPath: run.repositoryPath).lastPathComponent
        switch run.status {
        case .finished:
            content.title = "Workflow terminé · \(project)"
            content.body = "« \(run.workflow.name) » : \(run.request)"
        case .failed(let reason):
            content.title = "Workflow en échec · \(project)"
            content.body = reason
        case .running, .stopped:
            return
        }
        content.sound = .default
        content.userInfo = [Self.pathKey: run.repositoryPath]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: run.id.uuidString, content: content, trigger: nil))
    }

    func notifyUpdate(_ summary: String) {
        let content = UNMutableNotificationContent()
        content.title = "Une nouvelle version de Kōbō est prête"
        content.body = "\(summary). Clique pour l'installer."
        content.userInfo = [Self.updateKey: true]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "kobo-update", content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if info[Self.updateKey] != nil {
            await MainActor.run { AppUpdates.shared.install() }
            return
        }
        if let sessionID = info[Self.sessionKey] as? String {
            let permissionID = info[Self.permissionKey] as? String
            let action = response.actionIdentifier
            await MainActor.run {
                if let permissionID, action == Self.allowAction || action == Self.denyAction {
                    NotificationCenter.default.post(name: .koboAnswerPermission, object: nil, userInfo: [
                        "sessionID": sessionID, "permissionID": permissionID, "allow": action == Self.allowAction,
                    ])
                } else if let url = URL(string: "kobo://session/\(sessionID)") {
                    NSWorkspace.shared.open(url)
                }
            }
            return
        }
        guard let path = response.notification.request.content.userInfo[Self.pathKey] as? String,
              var components = URLComponents(string: "kobo://workflow") else {
            return
        }
        components.queryItems = [URLQueryItem(name: "path", value: path)]
        guard let url = components.url else {
            return
        }
        await MainActor.run {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Posts workflow progress to Island's local receiver, the same one Claude Code's hooks use.
enum IslandReporter {
    private static let url = URL(string: "http://127.0.0.1:47823/kobo/workflow")!

    static func post(_ event: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: event) else {
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        URLSession.shared.dataTask(with: request).resume()
    }
}

extension Notification.Name {
    /// Autoriser or Refuser was clicked on a permission notification.
    static let koboAnswerPermission = Notification.Name("koboAnswerPermission")
}
