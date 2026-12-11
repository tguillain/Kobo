import AppKit
import SwiftUI

/// An idea as a sticky note on the canvas: written in place, dragged onto a project, then launched as a session.
struct IdeaNote: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let idea: Idea
    /// The flat note of the tidied canvas: just the words.
    var isCompact = false

    @State private var draft = ""
    @State private var folderName = ""
    @State private var isCreatingFolder = false
    @State private var folderError: String?
    @State private var showsPreparation = false
    @FocusState private var isFocused: Bool

    private static let paper = Color(hex: 0xF7E27A)
    private static let loosePaper = Color(hex: 0xEDE4C8)
    private static let ink = Color(hex: 0x2B2405)

    /// A sticky note with its bottom-right corner curling a little.
    private static let shape = UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6, bottomTrailingRadius: 20, topTrailingRadius: 6, style: .continuous)

    private static let flatShape = UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6, bottomTrailingRadius: 16, topTrailingRadius: 6, style: .continuous)

    private var isEditing: Bool {
        store.ideas.editingID == idea.id
    }

    private var projectName: String? {
        idea.projectPath.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !isCompact || isEditing {
                Text("IDÉE · \((projectName ?? "en vrac").uppercased())")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Self.ink)
            }

            if isEditing {
                TextField("Une idée…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.rounded(16))
                    .foregroundStyle(Self.ink)
                    .lineLimit(1...6)
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onExitCommand(perform: commit)
                Text("↩ pour valider · glisse-moi vers un projet")
                    .font(.caption)
                    .foregroundStyle(Self.ink.opacity(0.6))
            } else {
                Text(idea.text)
                    .font(Theme.rounded(isCompact ? 14 : 16))
                    .lineSpacing(2)
                    .foregroundStyle(Self.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2, perform: edit)
                if !isCompact {
                    actions
                }
            }
        }
        .padding(isCompact ? 12 : 16)
        .frame(width: 250, alignment: .leading)
        .background(idea.projectPath == nil ? Self.loosePaper : Self.paper, in: isCompact ? Self.flatShape : Self.shape)
        .rotationEffect(.degrees(isCompact ? 0 : -2))
        .shadow(color: .black.opacity(isCompact ? 0 : 0.35), radius: 12, y: 10)
        .draggable(idea.id.uuidString) {
            Text(idea.text)
                .font(Theme.rounded(15))
                .foregroundStyle(Self.ink)
                .padding(12)
                .frame(width: 240, alignment: .leading)
                .background(Self.paper, in: .rect(cornerRadius: 8))
        }
        .contextMenu {
            Button("Modifier", action: edit)
            Menu("Ranger dans") {
                ForEach(store.projects) { project in
                    Button(project.name) {
                        store.ideas.move(idea.id, to: project.path)
                    }
                    .disabled(project.path == idea.projectPath)
                }
                Divider()
                Button("En vrac") {
                    store.ideas.move(idea.id, to: nil)
                }
                .disabled(idea.projectPath == nil)
            }
            Divider()
            Button("Supprimer l'idée", role: .destructive) {
                store.ideas.remove(idea.id)
            }
        }
        .onAppear {
            draft = idea.text
            folderName = idea.suggestedFolderName
            if isEditing {
                isFocused = true
            }
        }
        .onChange(of: isEditing) {
            if isEditing {
                draft = idea.text
                isFocused = true
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if idea.projectPath != nil {
            HStack {
                Button {
                    if store.ai.isReady {
                        showsPreparation = true
                    } else {
                        launch()
                    }
                } label: {
                    Text("Lancer une session →")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Self.ink, in: .capsule)
                        .foregroundStyle(Self.paper)
                }
                .buttonStyle(.plain)
                .help(store.ai.isReady
                      ? "L'IA locale prépare la consigne, puis tu lances la session"
                      : "Ouvre une session dans le projet avec cette idée comme première demande")
                .popover(isPresented: $showsPreparation, arrowEdge: .trailing) {
                    IdeaPreparationView(idea: idea) {
                        showsPreparation = false
                        launch()
                    } onLater: {
                        showsPreparation = false
                    }
                }
                Spacer()
                if idea.preparation != nil {
                    Image(systemName: "sparkle")
                        .font(.caption)
                        .foregroundStyle(Self.ink.opacity(0.6))
                        .help("La consigne pour Claude est prête")
                }
            }
        } else if isCreatingFolder {
            VStack(alignment: .leading, spacing: 6) {
                Text("Cette idée n'a pas de projet. On crée le dossier ?")
                    .font(.caption)
                    .foregroundStyle(Self.ink.opacity(0.75))
                HStack(spacing: 6) {
                    Text("~/Projects/")
                        .font(.caption.monospaced())
                        .foregroundStyle(Self.ink.opacity(0.6))
                    TextField("Nom", text: $folderName)
                        .textFieldStyle(.plain)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(Self.ink)
                        .onSubmit(createFolder)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Self.ink.opacity(0.08), in: .rect(cornerRadius: 6))
                if let folderError {
                    Text(folderError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                HStack {
                    Button("Annuler") {
                        isCreatingFolder = false
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Self.ink.opacity(0.7))
                    Spacer()
                    Button(action: createFolder) {
                        Text("Créer le dossier")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Self.ink, in: .capsule)
                            .foregroundStyle(Self.loosePaper)
                    }
                    .buttonStyle(.plain)
                    .disabled(folderName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        } else {
            HStack {
                Text("Sans projet")
                    .font(.caption)
                    .foregroundStyle(Self.ink.opacity(0.6))
                Spacer()
                Button("Créer un projet…") {
                    folderName = idea.suggestedFolderName
                    isCreatingFolder = true
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Self.ink)
            }
        }
    }

    /// Starts the session from the idea as it is stored now, so a request just written by the AI is the one sent.
    private func launch() {
        let current = store.ideas.ideas.first { $0.id == idea.id } ?? idea
        if let id = store.launch(current) {
            openWindow.session(id)
        } else if let path = current.projectPath, store.latestRun(in: path)?.request == (current.preparation?.prompt ?? current.text) {
            openWindow(value: WorkflowReference(repositoryPath: path))
        }
    }

    private func edit() {
        store.ideas.editingID = idea.id
    }

    private func commit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        store.ideas.update(idea.id) { $0.text = text }
        store.ideas.finishEditing(idea.id)
    }

    /// Creates ~/Projects/<name> as a Git repository and puts the idea in it.
    private func createFolder() {
        let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/") else {
            folderError = "Choisis un nom sans « / »."
            return
        }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Projects").appending(path: name)
        guard !FileManager.default.fileExists(atPath: folder.path) else {
            folderError = "~/Projects/\(name) existe déjà."
            return
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            folderError = "Impossible de créer le dossier : \(error.localizedDescription)"
            return
        }
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "--quiet"]
        git.currentDirectoryURL = folder
        try? git.run()
        folderError = nil
        isCreatingFolder = false
        store.ideas.move(idea.id, to: folder.path)
    }
}

/// The ideas that belong to no project yet, in the last column of the canvas.
struct LooseIdeasColumn: View {
    @Environment(SessionStore.self) private var store
    let onMove: (CGSize, Bool) -> Void
    @State private var isTargeted = false

    private var ideas: [Idea] {
        store.ideas.pending(in: nil)
    }

    var body: some View {
        let isTidy = store.layout.arrangement != nil
        VStack(alignment: .leading, spacing: isTidy ? 12 : 14) {
            HStack(spacing: 10) {
                if isTidy {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(hex: 0x2C2C30))
                        .frame(width: 36, height: 36)
                        .overlay {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(hex: 0xC7C7CC))
                        }
                }
                Text("En vrac")
                    .font(Theme.rounded(isTidy ? 17 : 22, weight: .heavy))
            }
            .padding(.bottom, isTidy ? 0 : 4)
            .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .global)
                        .onChanged { onMove($0.translation, false) }
                        .onEnded { onMove($0.translation, true) }
                )
                .help("Glisser pour déplacer")
            if ideas.count >= LooseIdeaGroups.minimumIdeas || store.ai.ideaGroups != nil {
                LooseIdeaGroups(ideas: ideas)
            }
            if let groups = store.ai.ideaGroups {
                let grouped = Set(groups.flatMap(\.ideaIDs))
                ForEach(ideas.filter { !grouped.contains($0.id) }) { idea in
                    IdeaNote(idea: idea, isCompact: isTidy)
                }
                ForEach(groups, id: \.self) { group in
                    let members = group.ideaIDs.compactMap { id in ideas.first { $0.id == id } }
                    if !members.isEmpty {
                        Text(group.title)
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.6)
                            .textCase(.uppercase)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                        ForEach(members) { idea in
                            IdeaNote(idea: idea, isCompact: isTidy)
                        }
                    }
                }
            } else {
                ForEach(ideas) { idea in
                    IdeaNote(idea: idea, isCompact: isTidy)
                }
            }
        }
        .frame(width: isTidy ? 250 : 280, alignment: .leading)
        .padding(10)
        .background(isTargeted ? Color.white.opacity(0.05) : .clear, in: .rect(cornerRadius: 16))
        .dropDestination(for: String.self) { items, _ in
            for item in items {
                if let id = UUID(uuidString: item) {
                    store.ideas.move(id, to: nil)
                }
            }
            return true
        } isTargeted: { isTargeted = $0 }
    }
}

/// « L'IA locale a préparé ton idée »: the request for Claude, editable, with the files it will likely touch and its size.
struct IdeaPreparationView: View {
    @Environment(SessionStore.self) private var store
    let idea: Idea
    let onLaunch: () -> Void
    let onLater: () -> Void

    @State private var prompt = ""
    @State private var files: [String] = []
    @State private var size = ""
    @State private var isThinking = false
    @State private var failure: String?

    private static let field = Color(hex: 0x252528)
    private static let lavender = Color(hex: 0xC9C8FF)

    var body: some View {
        let style = ProjectStyle(projectName: idea.projectPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "")

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "sparkle")
                    .foregroundStyle(Self.lavender)
                Text(isThinking ? "L'IA locale prépare ton idée…" : "L'IA locale a préparé ton idée")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if isThinking {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        Task { await prepare() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Refaire la consigne")
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                caption("CONSIGNE POUR CLAUDE")
                TextEditor(text: $prompt)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
                    .frame(height: 118)
                    .background(Self.field, in: .rect(cornerRadius: 12, style: .continuous))
                    .opacity(isThinking ? 0.5 : 1)
                    .disabled(isThinking)
            }

            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    caption("FICHIERS PROBABLES")
                    FlowLayout(spacing: 6) {
                        ForEach(files, id: \.self) { file in
                            Text(file)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Self.field, in: .capsule)
                                .help(file)
                        }
                    }
                }
            }

            if !size.isEmpty {
                HStack(spacing: 6) {
                    Text("Taille estimée :")
                        .foregroundStyle(Color(hex: 0xC7C7CC))
                    Text(size)
                        .fontWeight(.bold)
                        .foregroundStyle(Self.lavender)
                }
                .font(.system(size: 12))
            }

            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Garder pour plus tard") {
                    save()
                    onLater()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(hex: 0xC7C7CC))
                .padding(.horizontal, 6)
                Button {
                    save()
                    onLaunch()
                } label: {
                    Text("Lancer une session →")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(style.color, in: .capsule)
                }
                .buttonStyle(.plain)
                .disabled(isThinking || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
            .font(.system(size: 13))
        }
        .padding(18)
        .frame(width: 380)
        .task {
            if let preparation = idea.preparation {
                apply(preparation)
            } else {
                prompt = idea.text
                await prepare()
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.secondaryText)
    }

    private func apply(_ preparation: IdeaPreparation) {
        prompt = preparation.prompt
        files = preparation.files
        size = preparation.size
    }

    private func prepare() async {
        guard let repositoryPath = idea.projectPath else {
            return
        }
        isThinking = true
        failure = nil
        let projectName = URL(fileURLWithPath: repositoryPath).lastPathComponent
        let rules = ProjectRules(repositoryPath: repositoryPath).read()
        let journal = ProjectJournal(store: store, repositoryPath: repositoryPath).prompt ?? ""
        let tracked = await ProjectFiles.list(in: repositoryPath)
        do {
            let preparation = try await store.ai.prepare(idea: idea.text, projectName: projectName, rules: rules, journal: journal, files: tracked)
            apply(preparation)
            store.ideas.update(idea.id) { $0.preparation = preparation }
        } catch {
            failure = "\(error.localizedDescription) Tu peux écrire la consigne toi-même."
        }
        isThinking = false
    }

    private func save() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return
        }
        store.ideas.update(idea.id) { $0.preparation = IdeaPreparation(prompt: text, files: files, size: size) }
    }
}


/// The local AI's button to sort the loose ideas into themes, and to undo or redo it.
private struct LooseIdeaGroups: View {
    static let minimumIdeas = 4

    @Environment(SessionStore.self) private var store
    let ideas: [Idea]
    @State private var isWorking = false
    @State private var failure: String?

    var body: some View {
        let ai = store.ai
        HStack(spacing: 8) {
            if isWorking {
                ProgressView()
                    .controlSize(.small)
                Text("Je range tes idées…")
            } else if ai.ideaGroups != nil {
                Button("Regrouper autrement", systemImage: "arrow.triangle.2.circlepath") {
                    run(fresh: true)
                }
                .disabled(ai.status != .ready || ideas.count < Self.minimumIdeas)
                Button("Défaire", systemImage: "arrow.uturn.backward") {
                    withAnimation(.snappy) { ai.ungroupLooseIdeas() }
                }
            } else if ai.status == .ready {
                Button("Regrouper par thème", systemImage: "sparkles") {
                    run(fresh: false)
                }
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .help(failure ?? "Ton IA locale range les idées par thème, sans rien envoyer en ligne")
    }

    private func run(fresh: Bool) {
        let texts = ideas.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard texts.count >= Self.minimumIdeas else {
            return
        }
        isWorking = true
        failure = nil
        Task {
            do {
                let ai = store.ai
                try await ai.groupLooseIdeas(texts, fresh: fresh)
            } catch {
                failure = error.localizedDescription
            }
            withAnimation(.snappy) { isWorking = false }
        }
    }
}
