import SwiftUI


struct KoboApp: App {
    @State private var store = SessionStore()
    @State private var loginItem = LoginItem()
    @AppStorage("gptMockups") private var gptMockups = true

    var body: some Scene {
        Window("Kōbō", id: "toile") {
            ToileView()
                .environment(store)
                .frame(minWidth: 900, minHeight: 600)
                .preferredColorScheme(.dark)
                .task {
                    WorkflowNotifier.shared.setUp()
                    store.start()
                    AppUpdates.shared.start()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.shutDownLiveSessions()
                }
                .modifier(SessionLinkHandler(store: store))
        }
        .defaultSize(width: 1280, height: 820)
        .windowStyle(.hiddenTitleBar)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CommandGroup(after: .toolbar) {
                Toggle("Sessions Claude Desktop", isOn: $store.showClaudeDesktopSessions)
                Toggle("Maquettes posées sur les cartes", isOn: $store.showPinnedPreviews)
                Divider()
                Picker("Permissions des nouvelles sessions", selection: $store.newSessionPermissionMode) {
                    Text("Auto, comme Claude Desktop").tag("auto")
                    Text("Accepter les modifications de fichiers").tag("acceptEdits")
                    Text("Demander à chaque fois").tag("manual")
                }
                Divider()
            }
            CommandGroup(after: .appInfo) {
                Button(AppUpdates.shared.menuTitle) {
                    AppUpdates.shared.menuAction()
                }
                .disabled(AppUpdates.shared.updater.status == .checking || AppUpdates.shared.updater.status == .installing)
                if let line = AppUpdates.shared.statusLine {
                    Text(line)
                }
            }
            CommandGroup(after: .appSettings) {
                Toggle("Me notifier quand une session m'attend", isOn: $store.notifiesWhenSessionWaits)
                if GPTDesigner.codexExecutable != nil {
                    Toggle("Maquettes dessinées par GPT", isOn: $gptMockups)
                }
                Toggle("Ouvrir Kōbō à l'ouverture de session", isOn: Binding(
                    get: { loginItem.isEnabled },
                    set: { loginItem.setEnabled($0) }
                ))
            }
        }

        WindowGroup("Session", for: String.self) { $sessionID in
            if let sessionID {
                SessionWindow(sessionID: sessionID)
                    .environment(store)
                    .frame(minWidth: 620, minHeight: 480)
                    .preferredColorScheme(.dark)
            }
        }
        .defaultSize(width: 920, height: 780)
        .handlesExternalEvents(matching: [])

        WindowGroup("Tableau", for: BoardReference.self) { $reference in
            if let reference {
                BoardWindow(reference: reference)
                    .environment(store)
                    .frame(minWidth: 700, minHeight: 500)
                    .preferredColorScheme(.dark)
            }
        }
        .defaultSize(width: 1400, height: 900)
        .handlesExternalEvents(matching: [])

        WindowGroup("Workflow", for: WorkflowReference.self) { $reference in
            if let reference {
                WorkflowWindow(reference: reference)
                    .environment(store)
                    .frame(minWidth: 1000, minHeight: 600)
                    .preferredColorScheme(.dark)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .handlesExternalEvents(matching: [])
    }
}

/// Opens `kobo://session/<id>` in that session's window (the link Island uses from the notch),
/// `kobo://board/<id>?folder=<path>` in a board window, `kobo://workflow?path=<path>` in a workflow editor, and `kobo://project?path=<path>` as a project page on the canvas.
private struct SessionLinkHandler: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let store: SessionStore

    func body(content: Content) -> some View {
        content.onOpenURL { url in
            guard url.scheme == "kobo" else {
                return
            }
            if url.host() == "board",
               let folder = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "folder" })?.value,
               !url.lastPathComponent.isEmpty {
                openWindow(value: BoardReference(sessionID: url.lastPathComponent, folder: folder))
                return
            }
            if url.host() == "workflow",
               let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value {
                openWindow(value: WorkflowReference(repositoryPath: path))
                return
            }
            if url.host() == "project",
               let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value {
                store.requestedProjectTab = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "tab" })?.value.flatMap(ProjectSheetTab.init(rawValue:))
                store.requestedProject = path
                return
            }
            guard url.host() == "session" else {
                return
            }
            let sessionID = url.lastPathComponent
            guard !sessionID.isEmpty, sessionID != "/" else {
                return
            }
            openWindow.session(sessionID)
        }
    }
}
