import SwiftUI

@main
struct KoboApp: App {
    @State private var store = SessionStore()

    var body: some Scene {
        Window("Kōbō", id: "toile") {
            ToileView()
                .environment(store)
                .frame(minWidth: 900, minHeight: 600)
                .preferredColorScheme(.dark)
                .task { store.start() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.shutDownLiveSessions()
                }
                .modifier(SessionLinkHandler())
        }
        .defaultSize(width: 1280, height: 820)
        .handlesExternalEvents(matching: ["*"])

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
    }
}

/// Opens `kobo://session/<id>` in that session's window, the link Island will use from the notch.
private struct SessionLinkHandler: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onOpenURL { url in
            guard url.scheme == "kobo", url.host() == "session" else {
                return
            }
            let sessionID = url.lastPathComponent
            guard !sessionID.isEmpty, sessionID != "/" else {
                return
            }
            openWindow(value: sessionID)
        }
    }
}
