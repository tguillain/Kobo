import SwiftUI

struct ToileView: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presentation = ToilePresentation.shared
    @State private var openedProject: String?
    @State private var openedTab: ProjectSheetTab = .journal
    /// Where the canvas was before it moved to keep the opened project in view.
    @State private var offsetBeforeSheet: (before: CGSize, during: CGSize)?
    @State private var toast: ToileArrangement?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { proxy in
            let sheetLeading = Self.sheetLeading(in: proxy.size.width)

            ZStack(alignment: .topLeading) {
                canvas(freeWidth: openedProject == nil ? proxy.size.width : sheetLeading)
                if openedProject == nil {
                    topBar
                        .transition(.opacity)
                    bottomBar
                        .transition(.opacity)
                }
                if let openedProject {
                    ProjectSheet(repositoryPath: openedProject, tab: $openedTab, onClose: closeProject)
                        .id(openedProject)
                        .padding(.leading, sheetLeading)
                        .padding([.top, .trailing, .bottom], Self.sheetMargin)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .onChange(of: store.requestedProject) {
                if let path = store.requestedProject {
                    let tab = store.requestedProjectTab ?? .journal
                    store.requestedProject = nil
                    store.requestedProjectTab = nil
                    open(path, tab: tab, freeWidth: sheetLeading)
                }
            }
        }
        .background {
            if store.layout.canUndoArrangement && store.ideas.editingID == nil && openedProject == nil {
                Button("Annuler le rangement", action: undoArrangement)
                    .keyboardShortcut("z", modifiers: .command)
                    .hidden()
            }
        }
        .onChange(of: store.layout.pendingArrangement) {
            if let arrangement = store.layout.pendingArrangement {
                announce(arrangement)
            }
        }
        .overlay {
            if let sessionID = presentation.panelSessionID {
                SessionPanel(sessionID: sessionID, onClose: presentation.closePanel)
            }
        }
        .background(ToileWindowObserver())
        .background(WindowChrome())
        .onChange(of: presentation.isFullScreen) { _, isFullScreen in
            // Leaving full screen with a session over the canvas: it goes on in its own window.
            if !isFullScreen, let sessionID = presentation.panelSessionID {
                presentation.panelSessionID = nil
                openWindow(value: sessionID)
            }
        }
        .ignoresSafeArea()
        .foregroundStyle(Theme.text)
    }

    @ViewBuilder
    private func canvas(freeWidth: CGFloat) -> some View {
        if !store.hasScanned {
            DotGrid()
                .overlay { ProgressView() }
        } else if store.projects.isEmpty && store.ideas.pending(in: nil).isEmpty {
            DotGrid()
                .overlay { EmptyToileView() }
        } else {
            ToileSurface(
                freeWidth: freeWidth,
                onOpenProject: { path in store.requestedProject = path },
                onBackgroundClick: { if openedProject != nil { closeProject() } }
            )
        }
    }

    private var topBar: some View {
        ZStack(alignment: .top) {
            WindowDragArea()
                .frame(height: 56)
            ToileToolbar {
                withAnimation(.snappy) {
                    _ = store.ideas.add(in: nil)
                }
            }
            HStack {
                Spacer()
                Button(action: chooseFolderForNewSession) {
                    Label("Session", systemImage: "plus")
                }
                .buttonStyle(.kobo(.primary))
                .help("Lancer une session Claude dans un dossier")
            }
            .padding(.trailing, 12)
        }
        .padding(.top, 10)
        .frame(maxWidth: .infinity)
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            if let toast {
                ArrangementToast(arrangement: toast, onUndo: undoArrangement)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if store.hasScanned, !store.projects.isEmpty {
                AskBar { path in store.requestedProject = path }
            }
        }
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
    }

    // MARK: Project page

    private static let sheetMargin: CGFloat = 16

    /// The canvas keeps the left of the window, wide enough for a project; the page takes the rest.
    private static func sheetLeading(in width: CGFloat) -> CGFloat {
        let widest: CGFloat = 1100
        let narrowest: CGFloat = 640
        let available = width - sheetMargin
        return max(sheetMargin, min(max(440, available - widest), available - narrowest))
    }

    private func open(_ path: String, tab: ProjectSheetTab, freeWidth: CGFloat) {
        let layout = store.layout
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : Theme.motion) {
            openedTab = tab
            openedProject = path
            if let offset = layout.offset(showing: path, within: freeWidth) {
                offsetBeforeSheet = (offsetBeforeSheet?.before ?? layout.offset, offset)
                layout.offset = offset
            }
        }
    }

    private func closeProject() {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : Theme.motion) {
            openedProject = nil
            // Moved by hand in the meantime: the canvas stays where the user put it.
            if let moved = offsetBeforeSheet, store.layout.offset == moved.during {
                store.layout.offset = moved.before
            }
            offsetBeforeSheet = nil
        }
    }

    // MARK: Actions

    private func announce(_ arrangement: ToileArrangement) {
        withAnimation(.snappy) {
            toast = arrangement
        }
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled {
                withAnimation(.snappy) {
                    toast = nil
                }
            }
        }
    }

    private func undoArrangement() {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.5, bounce: 0.1)) {
            toast = nil
            store.layout.undoArrangement()
        }
    }

    private func chooseFolderForNewSession() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Lancer ici"
        panel.message = "Choisis le dossier du projet"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Projects")
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        openWindow.session(store.newSession(in: url.path))
    }
}

/// The glass bar at the top of the canvas: a new idea, and the ways to tidy.
private struct ToileToolbar: View {
    @Environment(SessionStore.self) private var store
    let onNewIdea: () -> Void

    var body: some View {
        let layout = store.layout

        HStack(spacing: 8) {
            IconButton(title: "Nouvelle idée", symbol: Icon.note, size: 40, help: "Noter une idée sur la toile (⌘I)", action: onNewIdea)
                .keyboardShortcut("i", modifiers: .command)
            Menu {
                ForEach(ToileArrangement.allCases, id: \.self) { arrangement in
                    Toggle(arrangement.title, isOn: Binding(
                        get: { layout.arrangement == arrangement },
                        set: { _ in layout.requestArrangement(arrangement) }
                    ))
                }
                Divider()
                Button("Revenir à la toile libre", action: undo)
                    .disabled(!layout.canUndoArrangement)
            } label: {
                IconLabel(symbol: "square.grid.2x2", size: 40, isOn: layout.canUndoArrangement)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Ranger la toile")
            .help("Ranger la toile par projet, par état ou par date")
            if layout.canUndoArrangement {
                IconButton(title: "Revenir à la toile libre", symbol: "arrow.uturn.backward", size: 40, help: "Remettre la toile comme avant le rangement (⌘Z)", action: undo)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: Theme.buttonHeight)
        .glassBar(in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Toile")
    }

    private func undo() {
        withAnimation(.spring(duration: 0.5, bounce: 0.1)) {
            store.layout.undoArrangement()
        }
    }
}

/// Said once the canvas is tidied, with the way back.
private struct ArrangementToast: View {
    let arrangement: ToileArrangement
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text("\(Text("Toile rangée \(arrangement.doneMessage).").fontWeight(.semibold)) Rien n'a été supprimé.")
                .typography(13, 18)
            Button("Annuler ⌘Z", action: onUndo)
                .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
        }
        .padding(.leading, 18)
        .padding(.trailing, 7)
        .frame(height: 44)
        .glassBar(in: .capsule)
        .accessibilityElement(children: .contain)
    }
}

private struct EmptyToileView: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        VStack(spacing: 12) {
            CompanionView(state: .sleeping, color: Theme.secondaryText, size: 96)
                .padding(.bottom, 8)
            Text("Aucune session lancée en ligne de commande")
                .typography(18, 22, .bold, design: .rounded)
            Text("Kōbō montre les sessions Claude Code lancées hors de Claude Desktop.")
                .typography(13, 18)
                .foregroundStyle(Theme.secondaryText)
            if store.hiddenDesktopSessionCount > 0 {
                Button("Afficher les \(store.hiddenDesktopSessionCount) sessions de Claude Desktop") {
                    store.showClaudeDesktopSessions = true
                }
                .buttonStyle(.kobo(.primary))
                .padding(.top, 8)
            }
        }
        .multilineTextAlignment(.center)
        .padding(40)
    }
}
