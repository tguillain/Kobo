import SwiftUI

/// A project on the canvas: its icon and name, dragged to move it and clicked to open its page, with the sessions
/// that are awake under it, then the sleeping ones in a list, then its ideas.
struct ProjectColumn: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let project: ProjectGroup
    let onOpen: () -> Void

    @State private var isDropTarget = false
    @State private var isHeaderHovered = false
    @State private var showsLook = false
    @Namespace private var companions

    var body: some View {
        let sessions = project.sessions.map { (session: $0, state: store.state(of: $0)) }
        let waiting = sessions.filter { $0.state == .waiting }.map(\.session)
        let working = sessions.filter { $0.state == .working }.map(\.session)
        let sleeping = sessions.filter { $0.state == .sleeping }.map(\.session)
        let ideas = store.ideas.pending(in: project.path)

        VStack(alignment: .leading, spacing: 24) {
            header
                // A companion on its feet needs a little more air above its head.
                .padding(.bottom, waiting.isEmpty ? 0 : 6)
            ForEach(waiting + working) { session in
                SessionCard(session: session, companions: companions)
                    .measuredCard(session.id, in: store.layout)
                    .transition(.opacity)
            }
            if !sleeping.isEmpty {
                SleepingList(sessions: sleeping, companions: companions)
                    .transition(.opacity)
            }
            ForEach(ideas) { idea in
                IdeaNote(idea: idea)
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Theme.motion, value: sessions.map { Posture(id: $0.session.id, state: $0.state) })
        .frame(width: ToileLayout.cardWidth, alignment: .leading)
        .padding(ToileLayout.groupMargin)
        .background(isDropTarget ? Color.white.opacity(0.05) : .clear, in: .rect(cornerRadius: Theme.panelRadius, style: .continuous))
        .dropDestination(for: String.self) { items, _ in
            for item in items {
                if let id = UUID(uuidString: item) {
                    store.ideas.move(id, to: project.path)
                }
            }
            return true
        } isTargeted: { isDropTarget = $0 }
        .contextMenu {
            ProjectActions(path: project.path, sleeping: sleeping, onChooseLook: { showsLook = true })
        }
    }

    private struct Posture: Equatable {
        let id: String
        let state: SessionState
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                ProjectTile(path: project.path, size: 44)
                    .popover(isPresented: $showsLook, arrowEdge: .bottom) {
                        ProjectLookPicker(path: project.path)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name)
                        .typography(18, 22, .bold, design: .rounded)
                        .lineLimit(1)
                    subtitle
                }
            }
            .contentShape(.rect)
            .onTapGesture(perform: onOpen)
            .modifier(GroupMover(key: project.path))
            .help("Clic : ouvrir la fiche. Glisser : déplacer le projet")
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Ouvre la fiche du projet")
            .accessibilityAction(.default, onOpen)
            Spacer(minLength: 0)
        }
        .frame(height: 44)
        .contentShape(.rect)
        .overlay(alignment: .trailing) {
            // Over the end of a long name rather than taking its room all the time.
            IconButton(title: "Nouvelle session dans \(project.name)", symbol: "plus", size: 28, iconSize: 13, backdrop: .filled) {
                openWindow.session(store.newSession(in: project.path))
            }
            .background(Theme.canvas, in: .circle)
            .opacity(isHeaderHovered ? 1 : 0)
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHeaderHovered = hovering
            }
        }
    }

    /// Under the name: the workflow going on, or the sessions put away when nothing else is left.
    @ViewBuilder
    private var subtitle: some View {
        let archived = store.archivedSessions(in: project.path).count
        if let run = store.latestRun(in: project.path), run.isActive || run.hasFailed {
            Button(run.shortDescription) {
                openWindow(value: WorkflowReference(repositoryPath: project.path))
            }
            .buttonStyle(SubtitleButtonStyle())
            .help("Ouvrir le workflow")
        } else if project.sessions.isEmpty, archived > 0, store.ideas.pending(in: project.path).isEmpty {
            Text(archived == 1 ? "1 session archivée" : "\(archived) sessions archivées")
                .typography(12, 16)
                .foregroundStyle(Theme.secondaryText)
        }
    }
}

/// A line of secondary text that can be clicked.
struct SubtitleButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .typography(12, 16)
            .lineLimit(1)
            .foregroundStyle(isHovered ? Theme.text : Theme.secondaryText)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

/// What can be done with a project, on the canvas with a right click and in the « … » of its page.
struct ProjectActions: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let path: String
    let sleeping: [SessionSummary]
    let onChooseLook: () -> Void
    /// Left out where buttons already do it.
    var includesCreation = true

    var body: some View {
        if includesCreation {
            let name = URL(fileURLWithPath: path).lastPathComponent
            Button("Nouvelle session dans \(name)") {
                openWindow.session(store.newSession(in: path))
            }
            Button("Nouvelle idée dans \(name)") {
                _ = store.ideas.add(in: path)
            }
            Divider()
        }
        Button("Icône et couleur…", action: onChooseLook)
        Button("Ouvrir le workflow") {
            openWindow(value: WorkflowReference(repositoryPath: path))
        }
        Button("Afficher dans le Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
        if !sleeping.isEmpty {
            Divider()
            Button(sleeping.count == 1 ? "Archiver la session qui dort" : "Archiver les \(sleeping.count) sessions qui dorment") {
                withAnimation(.snappy) {
                    store.archive(sleeping)
                }
            }
        }
    }
}

/// Picks the drawing and the colour of a project's tile, which its companions wear too.
struct ProjectLookPicker: View {
    @Environment(SessionStore.self) private var store
    let path: String

    private static let columns = Array(repeating: GridItem(.fixed(36), spacing: 4), count: 7)

    var body: some View {
        let looks = store.looks
        let color = looks.color(of: path)
        let glyph = looks.glyph(of: path)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                GlyphTile(glyph: glyph, color: color, size: 44)
                    .accessibilityHidden(true)
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .typography(15, 20, .bold, design: .rounded)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Automatique") { looks.reset(path) }
                    .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
                    .disabled(!looks.hasChosen(path))
                    .help("Reprendre l'icône et la couleur tirées du nom du projet")
            }
            LazyVGrid(columns: Self.columns, spacing: 4) {
                ForEach(ProjectColor.allCases) { choice in
                    Button {
                        looks.setColor(choice, of: path)
                    } label: {
                        Circle()
                            .fill(choice.color)
                            .frame(width: 24, height: 24)
                            .padding(6)
                            .overlay {
                                if choice == color {
                                    Circle().strokeBorder(Theme.text, lineWidth: 2)
                                }
                            }
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.title)
                    .accessibilityAddTraits(choice == color ? .isSelected : [])
                    .help(choice.title)
                }
            }
            Hairline()
            LazyVGrid(columns: Self.columns, spacing: 4) {
                ForEach(ProjectGlyph.all) { choice in
                    IconButton(title: choice.title, symbol: choice.symbol, isOn: choice == glyph) {
                        looks.setGlyph(choice, of: path)
                    }
                    .accessibilityAddTraits(choice == glyph ? .isSelected : [])
                }
            }
        }
        .foregroundStyle(Theme.text)
        .padding(16)
    }
}
