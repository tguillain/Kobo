import AppKit
import Foundation
import SelfUpdate

/// Where Kōbō looks for its new versions: main on GitHub when it was installed from this checkout with
/// scripts/install.sh, the GitHub releases otherwise.
enum UpdateSource {
    private static let releaseRepository = "tguillain/Kobo"
    private static let installedCommitKey = "installedCommit"

    @MainActor
    static func makeUpdater() -> SelfUpdater {
        if let repository = sourceRepository {
            return SelfUpdater(repository: repository) { UserDefaults.standard.string(forKey: installedCommitKey) }
        }
        return SelfUpdater(channel: GitHubReleaseChannel(
            repository: releaseRepository,
            appName: "Kobo",
            currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            appURL: Bundle.main.bundleURL
        ))
    }

    /// The checkout this copy was built from, if it is on this Mac and was installed with its script.
    private static var sourceRepository: URL? {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appending(path: "scripts/install.sh")
        guard FileManager.default.isExecutableFile(atPath: script.path),
              UserDefaults.standard.string(forKey: installedCommitKey) != nil else {
            return nil
        }
        return root
    }

    static var updateLog: URL {
        let logs = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Kobo")
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs.appending(path: "update.log")
    }
}

/// Checks for a new Kōbō every six hours, tells with a notification and installs on request.
@Observable
@MainActor
final class AppUpdates {
    static let shared = AppUpdates()
    let updater = UpdateSource.makeUpdater()

    private init() {
        updater.onQuitRequested = {
            NSApp.terminate(nil)
        }
        updater.onUpdateFound = { update in
            WorkflowNotifier.shared.notifyUpdate(update.summary)
        }
    }

    func start() {
        #if !DEBUG
        updater.startChecking(every: .seconds(6 * 60 * 60), after: .seconds(30))
        #endif
    }

    func check() {
        Task { await updater.check() }
    }

    func install() {
        Task { await updater.install(logFile: UpdateSource.updateLog) }
    }

    /// The menu line that says where things stand.
    var menuTitle: String {
        switch updater.status {
        case .unknown, .upToDate: "Rechercher les mises à jour…"
        case .checking: "Recherche en cours…"
        case .available(let update): "Installer la mise à jour : \(update.summary)"
        case .installing: "Installation de la mise à jour…"
        case .failed: "Rechercher les mises à jour…"
        }
    }

    var statusLine: String? {
        switch updater.status {
        case .upToDate: "Kōbō est à jour"
        case .failed(let message): "Échec : \(message)"
        default: nil
        }
    }

    func menuAction() {
        if updater.availableUpdate != nil {
            install()
        } else {
            check()
        }
    }
}
