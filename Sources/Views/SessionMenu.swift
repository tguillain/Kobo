import SwiftUI

/// Right-click on a session, wherever it is shown: open it, rename it, put it away.
private struct SessionMenu: ViewModifier {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: SessionSummary

    @State private var isRenaming = false
    @State private var newTitle = ""

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("Ouvrir") {
                    openWindow.session(session.id)
                }
                Button("Renommer…") {
                    newTitle = session.title
                    isRenaming = true
                }
                if store.hasCustomTitle(session) {
                    Button("Reprendre le nom de Claude") {
                        store.rename(session, to: "")
                    }
                }
                Divider()
                if store.isArchived(session) {
                    Button("Remettre sur la toile") {
                        store.unarchive(session)
                    }
                } else {
                    Button("Archiver") {
                        withAnimation(.snappy) {
                            store.archive([session])
                        }
                    }
                }
            }
            .alert("Renommer la session", isPresented: $isRenaming) {
                TextField("Nom", text: $newTitle)
                Button("Renommer") {
                    store.rename(session, to: newTitle)
                }
                .keyboardShortcut(.defaultAction)
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Le nouveau nom n'apparaît que dans Kōbō.")
            }
    }
}

extension View {
    func sessionMenu(_ session: SessionSummary) -> some View {
        modifier(SessionMenu(session: session))
    }
}
