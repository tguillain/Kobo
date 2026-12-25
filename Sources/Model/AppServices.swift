import AppKit
import Observation
import Permissions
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
    private static let longPermissionCategory = "kobo-permission-long"
    private static let allowAction = "allow"
    private static let readAction = "read"
    private static let denyAction = "deny"

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let deny = UNNotificationAction(identifier: Self.denyAction, title: "Refuser", options: .destructive)
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.permissionCategory,
                actions: [UNNotificationAction(identifier: Self.allowAction, title: "Autoriser"), deny],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: Self.longPermissionCategory,
                actions: [UNNotificationAction(identifier: Self.readAction, title: "Voir la demande", options: .foreground), deny],
                intentIdentifiers: []
            ),
        ])
    }

    /// Claude asks for a permission. It can be given from the notification only when the notification shows all of it.
    func notifyPermission(_ request: PermissionRequest, sessionID: String, title: String) {
        let asks = "Claude demande à utiliser \(request.toolName)"
        notifySession(
            id: sessionID, title: title,
            body: request.brief.map { $0.isEmpty ? asks : "\(asks) : \($0)" } ?? "\(asks). Ouvre la session pour lire la demande en entier.",
            permission: (request.id, request.brief == nil ? Self.longPermissionCategory : Self.permissionCategory)
        )
    }

    /// A session waits for the user: a permission to give or the end of Claude's turn.
    /// One notification per session, the newest replacing the last.
    func notifySession(id: String, title: String, body: String, permission: (id: String, category: String)? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = id
        var info: [String: String] = [Self.sessionKey: id]
        if let permission {
            info[Self.permissionKey] = permission.id
            content.categoryIdentifier = permission.category
        }
        content.userInfo = info
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "session-\(id)", content: content, trigger: nil))
    }

    func clearSession(id: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["session-\(id)"])
    }

    /// Asked the first time a workflow starts, when a notification may follow.
    func requestPermission() {
        #if !KOBO_DEMO
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        #endif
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
        #if !KOBO_DEMO
        guard let body = try? JSONSerialization.data(withJSONObject: event) else {
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 2)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        URLSession.shared.dataTask(with: request).resume()
        #endif
    }
}

extension Notification.Name {
    /// Autoriser or Refuser was clicked on a permission notification.
    static let koboAnswerPermission = Notification.Name("koboAnswerPermission")
}
