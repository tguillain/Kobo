import SwiftUI

/// An idea as a sticky note on the canvas: written in place, dragged onto a project, then launched as a session.
struct IdeaNote: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let idea: Idea

    @State private var draft = ""
    @State private var folderName = ""
    @State private var isCreatingFolder = false
    @State private var folderError: String?
    @State private var showsPreparation = false
    @FocusState private var isFocused: Bool

    static let width: CGFloat = 192

    private var isEditing: Bool {
        store.ideas.editingID == idea.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isEditing {
                TextField("Une idée", text: $draft, prompt: Text("Une idée…").foregroundStyle(Theme.noteAction), axis: .vertical)
                    .textFieldStyle(.plain)
                    .typography(16, 21, .semibold, design: .rounded)
                    .lineLimit(1...6)
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onExitCommand(perform: commit)
            } else {
                Text(idea.text)
                    .typography(16, 21, .semibold, design: .rounded)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2, perform: edit)
                    .help("Double-clic : modifier")
            }
            Spacer(minLength: 12)
            if isEditing {
                Text("⏎ pour garder")
                    .typography(12, 16, .medium)
                    .foregroundStyle(Theme.noteAction)
            } else {
                action
            }
        }
        .foregroundStyle(Theme.noteInk)
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
        .frame(width: Self.width, alignment: .leading)
        .frame(minHeight: 120)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Theme.note)
                .shadow(color: .black.opacity(0.3), radius: 7, y: 6)
        }
        .keptInView(isEditing, in: store.layout)
        .draggable(idea.id.uuidString) {
            Text(idea.text)
                .typography(16, 21, .semibold, design: .rounded)
                .foregroundStyle(Theme.noteInk)
                .padding(16)
                .frame(width: Self.width, alignment: .leading)
                .background(Theme.note, in: .rect(cornerRadius: 4, style: .continuous))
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
    private var action: some View {
        if idea.projectPath != nil {
            HStack(spacing: 6) {
                NoteButton("Lancer une session") {
                    if store.ai.isReady {
                        showsPreparation = true
                    } else {
                        launch()
                    }
                }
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
                Spacer(minLength: 0)
                if idea.preparation != nil {
                    Icon(Icon.spark, size: 12)
                        .foregroundStyle(Theme.noteAction)
                        .help("La consigne pour Claude est prête")
                        .accessibilityLabel("Consigne prête")
                }
            }
        } else if isCreatingFolder {
            folderForm
        } else {
            NoteButton("Créer un projet…") {
                folderName = idea.suggestedFolderName
                isCreatingFolder = true
            }
            .help("Crée le dossier du projet et y range l'idée")
        }
    }

    private var folderForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Nouveau dossier dans ~/Projects")
                    .typography(11, 14)
                    .foregroundStyle(Theme.noteAction)
                TextField("Nom du dossier", text: $folderName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(Theme.noteInk.opacity(0.08), in: .rect(cornerRadius: 6, style: .continuous))
                    .onSubmit(createFolder)
            }
            if let folderError {
                Text(folderError)
                    .typography(12, 16, .medium)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                NoteButton("Annuler", showsChevron: false) {
                    isCreatingFolder = false
                    folderError = nil
                }
                Spacer(minLength: 0)
                NoteButton("Créer", action: createFolder)
                    .disabled(folderName.trimmingCharacters(in: .whitespaces).isEmpty)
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

/// The line at the bottom of a note that does something with it.
private struct NoteButton: View {
    let title: String
    var showsChevron = true
    let action: () -> Void

    init(_ title: String, showsChevron: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.showsChevron = showsChevron
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .typography(12, 16, .semibold)
            .foregroundStyle(Theme.noteAction)
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -4)
    }
}

/// The ideas that belong to no project yet, a group of the canvas like a project.
struct LooseIdeasColumn: View {
    @Environment(SessionStore.self) private var store
    @State private var isTargeted = false

    var body: some View {
        let ideas = store.ideas.pending(in: nil)

        VStack(alignment: .leading, spacing: 12) {
            Text("En vrac")
                .typography(15, 20, .bold, design: .rounded)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .modifier(GroupMover(key: ToileLayout.looseIdeasKey))
                .help("Glisser pour déplacer")
            if ideas.count >= LooseIdeaGroups.minimumIdeas || store.ai.ideaGroups != nil {
                LooseIdeaGroups(ideas: ideas)
            }
            if let groups = store.ai.ideaGroups {
                let grouped = Set(groups.flatMap(\.ideaIDs))
                ForEach(ideas.filter { !grouped.contains($0.id) }) { IdeaNote(idea: $0) }
                ForEach(groups, id: \.self) { group in
                    let members = group.ideaIDs.compactMap { id in ideas.first { $0.id == id } }
                    if !members.isEmpty {
                        Text(group.title)
                            .typography(12, 16, .semibold)
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.top, 6)
                        ForEach(members) { IdeaNote(idea: $0) }
                    }
                }
            } else {
                ForEach(ideas) { IdeaNote(idea: $0) }
            }
        }
        .frame(width: IdeaNote.width, alignment: .leading)
        .padding(ToileLayout.groupMargin)
        .background(isTargeted ? Color.white.opacity(0.05) : .clear, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Icon(Icon.spark, size: 13)
                Text(isThinking ? "L'IA locale prépare ton idée…" : "L'IA locale a préparé ton idée")
                    .typography(13, 18, .semibold)
                Spacer()
                if isThinking {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 28, height: 28)
                } else {
                    IconButton(title: "Refaire la consigne", symbol: "arrow.clockwise", size: 28, iconSize: 13) {
                        Task { await prepare() }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                caption("Consigne pour Claude")
                TextEditor(text: $prompt)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
                    .frame(height: 118)
                    .background(Theme.control, in: .rect(cornerRadius: 12, style: .continuous))
                    .opacity(isThinking ? 0.5 : 1)
                    .disabled(isThinking)
            }

            if !files.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    caption("Fichiers probables")
                    Text(files.joined(separator: ", "))
                        .typography(13, 18)
                        .textSelection(.enabled)
                }
            }

            if !size.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    caption("Taille estimée")
                    Text(size)
                        .typography(13, 18)
                }
            }

            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .typography(12, 16)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Garder pour plus tard") {
                    save()
                    onLater()
                }
                .buttonStyle(.kobo(.secondary))
                Button("Lancer la session") {
                    save()
                    onLaunch()
                }
                .buttonStyle(.kobo(.primary))
                .disabled(isThinking || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .foregroundStyle(Theme.text)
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
            .typography(12, 16)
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
        HStack(spacing: 12) {
            if isWorking {
                ProgressView()
                    .controlSize(.small)
                Text("Je range tes idées…")
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
            } else if ai.ideaGroups != nil {
                Button("Regrouper autrement") { run(fresh: true) }
                    .disabled(ai.status != .ready || ideas.count < Self.minimumIdeas)
                Button("Défaire") {
                    withAnimation(.snappy) { ai.ungroupLooseIdeas() }
                }
            } else if ai.status == .ready {
                Button("Regrouper par thème") { run(fresh: false) }
            }
        }
        .buttonStyle(SubtitleButtonStyle())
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
