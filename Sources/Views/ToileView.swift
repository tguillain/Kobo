import SwiftUI

struct ToileView: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var openedProject: String?
    @State private var openedTab: ProjectSheetTab = .journal

    var body: some View {
        @Bindable var store = store

        ZStack {
            DotGrid()
                .ignoresSafeArea()

            if !store.hasScanned {
                ProgressView()
            } else if store.projects.isEmpty {
                EmptyToileView()
            } else {
                ScrollView([.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: 32) {
                        ForEach(store.projects) { project in
                            ProjectColumn(project: project) {
                                openedTab = .journal
                                withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
                                    openedProject = project.path
                                }
                            }
                        }
                    }
                    .padding(40)
                }
            }
        }
        .overlay {
            if let openedProject {
                ProjectSheetOverlay(repositoryPath: openedProject, initialTab: openedTab) {
                    withAnimation(.snappy) {
                        self.openedProject = nil
                    }
                }
                .id("\(openedProject)|\(openedTab.rawValue)")
            }
        }
        .onChange(of: store.requestedProject) {
            if let path = store.requestedProject {
                store.requestedProject = nil
                openedTab = store.requestedProjectTab ?? .journal
                withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
                    openedProject = path
                }
            }
        }
        .navigationTitle("Kōbō")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    chooseFolderForNewSession()
                } label: {
                    Label("Nouvelle session", systemImage: "plus")
                }
                .help("Lancer une session Claude dans un dossier")
            }
            if !store.pinnedPreviews.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Toggle(isOn: $store.showPinnedPreviews) {
                        Label("Maquettes visibles", systemImage: "photo.on.rectangle")
                    }
                    .toggleStyle(.button)
                    .help("Afficher les maquettes posées sur les cartes")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $store.showClaudeDesktopSessions) {
                    Label("Sessions Claude Desktop", systemImage: "macwindow")
                }
                .toggleStyle(.button)
                .help("Afficher aussi les sessions lancées depuis Claude Desktop")
            }
        }
    }
}

extension ToileView {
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
        openWindow(value: store.newSession(in: url.path))
    }
}

private struct EmptyToileView: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        VStack(spacing: 18) {
            CompanionView(state: .sleeping, color: Color(hex: 0x6E6CF6), size: 96)
            Text("Aucune session lancée en ligne de commande")
                .font(Theme.rounded(22))
            Text("Kōbō montre les sessions Claude Code lancées hors de Claude Desktop.")
                .foregroundStyle(Theme.secondaryText)
            if store.hiddenDesktopSessionCount > 0 {
                Button("Afficher les \(store.hiddenDesktopSessionCount) sessions de Claude Desktop") {
                    store.showClaudeDesktopSessions = true
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
        .padding(40)
    }
}

private struct ProjectColumn: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let project: ProjectGroup
    let onOpen: () -> Void

    @State private var showsAllSleeping = false
    private static let collapsedSleepingCount = 3

    var body: some View {
        let style = ProjectStyle(projectName: project.name)
        let waiting = sessions(in: .waiting)
        let working = sessions(in: .working)
        let sleeping = sessions(in: .sleeping)
        let visibleSleeping = showsAllSleeping ? sleeping : Array(sleeping.prefix(Self.collapsedSleepingCount))

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button(action: onOpen) {
                    HStack(spacing: 10) {
                ProjectTile(name: project.name, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name)
                        .font(Theme.rounded(18, weight: .heavy))
                    Text(project.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Ouvrir la fiche du projet")
                Spacer(minLength: 0)
                Button {
                    openWindow(value: store.newSession(in: project.path))
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Theme.raised, in: .circle)
                }
                .buttonStyle(.plain)
                .help("Nouvelle session dans \(project.name)")
            }
            .padding(.bottom, 4)

            section("T'attend", color: style.color, sessions: waiting)
            section("Travaille", color: style.color, sessions: working)
            section("Fait sa sieste", color: Theme.secondaryText, sessions: visibleSleeping)

            if sleeping.count > Self.collapsedSleepingCount {
                Button(showsAllSleeping ? "Replier" : "+ \(sleeping.count - Self.collapsedSleepingCount) autres qui dorment") {
                    withAnimation(.snappy) {
                        showsAllSleeping.toggle()
                    }
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(Theme.secondaryText)
                .padding(.leading, 4)
            }
        }
        .frame(width: 280, alignment: .leading)
    }

    private func sessions(in state: SessionState) -> [SessionSummary] {
        project.sessions.filter { store.state(of: $0) == state }
    }

    @ViewBuilder
    private func section(_ title: String, color: Color, sessions: [SessionSummary]) -> some View {
        if !sessions.isEmpty {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
                .padding(.top, 4)
            ForEach(sessions) { session in
                SessionCard(session: session)
            }
        }
    }
}

private struct SessionCard: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: SessionSummary

    @State private var isHovered = false

    var body: some View {
        let state = store.state(of: session)
        let style = ProjectStyle(projectName: session.projectName)

        Button {
            openWindow(value: session.id)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                CompanionView(state: state, color: style.color, size: 44)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 5) {
                    Text(session.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(subtitle(for: state))
                        .font(.caption)
                        .foregroundStyle(state == .sleeping ? Theme.secondaryText : style.color.mix(with: .white, by: 0.45))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            if let mockup = pinnedMockup {
                MockupThumbnail(file: mockup)
            }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background(for: state, color: style.color), in: .rect(cornerRadius: 18, style: .continuous))
            .overlay {
                if state == .waiting {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(style.color, lineWidth: 2)
                }
            }
            .contentShape(.rect(cornerRadius: 18))
            .offset(y: isHovered ? -2 : 0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.snappy(duration: 0.18)) {
                isHovered = hovering
            }
        }
        .accessibilityLabel("\(session.title), \(subtitle(for: state))")
    }

    /// The mockup the user put on the canvas from the session's preview, if it still exists.
    private var pinnedMockup: SessionFile? {
        guard store.showPinnedPreviews, let path = store.pinnedPreview(for: session.id) else {
            return nil
        }
        let url = URL(fileURLWithPath: path)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            return nil
        }
        return SessionFile(path: path, lastTouched: date, versions: [FileVersion(number: 1, url: url, date: date, isCurrent: true)])
    }

    private func background(for state: SessionState, color: Color) -> Color {
        switch state {
        case .waiting: color.mix(with: Theme.card, by: 0.82)
        case .working: color.mix(with: Theme.card, by: 0.9)
        case .sleeping: Theme.card
        }
    }

    private func subtitle(for state: SessionState) -> String {
        let when = session.lastActivity.formatted(.relative(presentation: .named).locale(Locale(identifier: "fr_FR")))
        switch state {
        case .waiting:
            return session.lastAssistantText ?? "T'attend · \(when)"
        case .working:
            if let tool = session.lastTool {
                return [tool.name, tool.detail].compactMap { $0 }.joined(separator: " · ")
            }
            return "Travaille…"
        case .sleeping:
            return "Terminée · \(when)"
        }
    }
}

private struct MockupThumbnail: View {
    let file: SessionFile
    private static let width: CGFloat = 252
    private static let height: CGFloat = 158

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let version = file.versions.last {
                PreviewContent(file: file, version: version, zoom: Self.width / 1280)
                    .frame(width: Self.width, height: Self.height)
                    .background(file.kind == .web ? Color.white : Theme.raised)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                    .allowsHitTesting(false)
            }
            Label(file.name, systemImage: "pin.fill")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
    }
}

/// The project page sliding over the canvas, linked to the project's icon on the left.
private struct ProjectSheetOverlay: View {
    let repositoryPath: String
    let initialTab: ProjectSheetTab
    let onClose: () -> Void

    @State private var isShown = false

    var body: some View {
        let name = URL(fileURLWithPath: repositoryPath).lastPathComponent
        let style = ProjectStyle(projectName: name)

        ZStack(alignment: .topLeading) {
            Theme.canvas.opacity(isShown ? 0.94 : 0)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 10) {
                    ProjectTile(name: name, size: 96)
                        .shadow(color: style.color.opacity(0.5), radius: 18)
                    Text(name)
                        .font(Theme.rounded(17, weight: .heavy))
                }
                .frame(width: 170)
                .padding(.top, 40)
                .onTapGesture(perform: onClose)

                Path { path in
                    path.move(to: CGPoint(x: 0, y: 88))
                    path.addLine(to: CGPoint(x: 70, y: 88))
                }
                .stroke(style.color, style: StrokeStyle(lineWidth: 2.5, dash: [6, 6]))
                .frame(width: 70, height: 100)

                ProjectSheet(repositoryPath: repositoryPath, initialTab: initialTab, onClose: onClose)
                    .offset(x: isShown ? 0 : 60)
                    .opacity(isShown ? 1 : 0)
            }
            .padding(.leading, 24)
            .padding([.top, .trailing, .bottom], 28)
        }
        .onAppear {
            withAnimation(.spring(duration: 0.35, bounce: 0.12)) {
                isShown = true
            }
        }
    }
}
