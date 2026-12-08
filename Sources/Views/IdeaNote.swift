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
                    if let id = store.launch(idea) {
                        openWindow(value: id)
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
                .help("Ouvre une session dans le projet avec cette idée comme première demande")
                Spacer()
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
            ForEach(store.ideas.pending(in: nil)) { idea in
                IdeaNote(idea: idea, isCompact: isTidy)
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
