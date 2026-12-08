import AppKit
import SwiftUI
import WebKit

@Observable
@MainActor
final class SessionOutputsModel {
    private(set) var outputs = SessionOutputs()
    private(set) var isLoaded = false

    @ObservationIgnored private let reader: SessionFilesReader
    private static let refreshInterval: Duration = .seconds(1.5)

    init(session: SessionSummary) {
        reader = SessionFilesReader(sessionFile: session.fileURL, sessionID: session.id)
    }

    func follow(onChange: @MainActor (SessionOutputs, SessionOutputs) -> Void) async {
        while !Task.isCancelled {
            if let updated = await reader.update() {
                let previous = outputs
                outputs = updated
                if isLoaded {
                    onChange(previous, updated)
                }
            }
            isLoaded = true
            try? await Task.sleep(for: Self.refreshInterval)
        }
    }
}

enum PreviewTab: Hashable {
    case board
    case preview
    case files
    case artifacts
}

struct PreviewPanel: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary
    let outputs: SessionOutputs
    let accent: Color
    @Binding var tab: PreviewTab
    @Binding var selectedPath: String?
    @Binding var selectedVersion: Int?

    private var selectedFile: SessionFile? {
        outputs.files.first { $0.path == selectedPath } ?? outputs.visualFiles.first ?? outputs.files.first
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Contenu", selection: $tab) {
                if !outputs.visualFiles.isEmpty {
                    Text("Tableau").tag(PreviewTab.board)
                }
                Text("Aperçu").tag(PreviewTab.preview)
                Text("Fichiers · \(outputs.files.count)").tag(PreviewTab.files)
                if !outputs.artifacts.isEmpty {
                    Text("Artefacts · \(outputs.artifacts.count)").tag(PreviewTab.artifacts)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            switch tab {
            case .board:
                BoardView(session: session, outputs: outputs, accent: accent) { file in
                    selectedPath = file.path
                    selectedVersion = nil
                    tab = .preview
                }
            case .preview:
                if let file = selectedFile {
                    FilePreview(session: session, file: file, accent: accent, selectedVersion: $selectedVersion)
                } else {
                    ContentUnavailableView("Rien à montrer pour l'instant", systemImage: "eye", description: Text("Les fichiers que Claude écrit s'afficheront ici."))
                }
            case .files:
                fileList
            case .artifacts:
                artifactList
            }
        }
        .background(Color(hex: 0x161618))
    }

    private var fileList: some View {
        List(outputs.files) { file in
            Button {
                selectedPath = file.path
                selectedVersion = nil
                tab = .preview
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol(for: file))
                        .frame(width: 18)
                        .foregroundStyle(Theme.secondaryText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.name)
                            .fontWeight(.medium)
                        Text(file.displayPath(relativeTo: session.projectPath))
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text(file.exists ? (file.versions.count > 1 ? "\(file.versions.count) versions" : "") : file.versions.isEmpty ? "supprimé" : "copie gardée")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.vertical, 3)
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if outputs.files.isEmpty {
                ContentUnavailableView("Aucun fichier modifié", systemImage: "doc")
            }
        }
    }

    private var artifactList: some View {
        List(outputs.artifacts) { artifact in
            Link(destination: artifact.url) {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .frame(width: 18)
                        .foregroundStyle(Theme.secondaryText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artifact.title)
                            .fontWeight(.medium)
                        Text("claude.ai · s'ouvre dans le navigateur")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.forward")
                        .foregroundStyle(Theme.secondaryText)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.vertical, 3)
        }
        .scrollContentBackground(.hidden)
    }

    private func symbol(for file: SessionFile) -> String {
        switch file.kind {
        case .web: "safari"
        case .image: "photo"
        case .markdown: "doc.richtext"
        case .text: "doc.text"
        }
    }
}

private struct FilePreview: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary
    let file: SessionFile
    let accent: Color
    @Binding var selectedVersion: Int?

    private var version: FileVersion? {
        file.versions.first { $0.number == selectedVersion } ?? file.versions.last
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.displayPath(relativeTo: session.projectPath))
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let date = version?.date {
                        Text(updatedLabel(date))
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                Spacer()
                if file.versions.count > 1 {
                    HStack(spacing: 4) {
                        ForEach(file.versions.reversed()) { item in
                            Button("v\(item.number)") {
                                selectedVersion = item.isCurrent ? nil : item.number
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(item.number == version?.number ? accent.opacity(0.85) : Theme.raised, in: .capsule)
                            .foregroundStyle(item.number == version?.number ? .white : Theme.secondaryText)
                            .help(item.isCurrent ? "Version actuelle" : "Version \(item.number)")
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            Group {
                if let version {
                    PreviewContent(file: file, version: version)
                } else {
                    ContentUnavailableView("Fichier supprimé", systemImage: "trash", description: Text("Claude Code n'en a pas gardé de copie."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(file.kind == .web ? 1 : 0))
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12)

            HStack(spacing: 8) {
                Button {
                    openLarge()
                } label: {
                    Label("Ouvrir en grand", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                } label: {
                    Label("Finder", systemImage: "folder")
                }
                .disabled(!file.exists)
                Spacer()
                if file.kind.isVisual {
                    let isPinned = store.pinnedPreview(for: session.id) == file.path
                    Button {
                        store.pinPreview(isPinned ? nil : file.path, for: session.id)
                    } label: {
                        Label(isPinned ? "Sur la toile" : "Poser sur la toile", systemImage: isPinned ? "pin.fill" : "pin")
                    }
                    .help(isPinned ? "Retirer la maquette de la carte sur la toile" : "Afficher cette maquette sur la carte de la session")
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private func updatedLabel(_ date: Date) -> String {
        let when = date.formatted(.relative(presentation: .named).locale(Locale(identifier: "fr_FR")))
        return version?.isCurrent == true ? "mis à jour \(when)" : "version \(version?.number ?? 0) · \(when)"
    }

    /// Opens the shown version in its default app; an older version is copied first so it keeps its file type.
    private func openLarge() {
        guard let version else {
            return
        }
        if version.isCurrent {
            NSWorkspace.shared.open(version.url)
            return
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Kobo/\(session.id)/v\(version.number)")
        let copy = folder.appending(path: file.name)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: copy)
        if (try? FileManager.default.copyItem(at: version.url, to: copy)) != nil {
            NSWorkspace.shared.open(copy)
        }
    }
}

struct PreviewContent: View {
    let file: SessionFile
    let version: FileVersion
    var zoom: CGFloat = 1

    var body: some View {
        switch file.kind {
        case .web:
            WebPreview(fileURL: file.url, version: version, zoom: zoom)
        case .image:
            if let image = NSImage(contentsOf: version.url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(zoom < 1 ? 0 : 12)
            } else {
                ContentUnavailableView("Image illisible", systemImage: "photo")
            }
        case .markdown, .text:
            ScrollView {
                Text(textContent)
                    .font(file.kind == .text ? .system(.callout, design: .monospaced) : .body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .background(Theme.card)
        }
    }

    private var textContent: AttributedString {
        let limit = 300_000
        guard let data = try? Data(contentsOf: version.url) else {
            return AttributedString("Fichier illisible.")
        }
        let text = String(decoding: data.prefix(limit), as: UTF8.self) + (data.count > limit ? "\n…" : "")
        if file.kind == .markdown {
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        }
        return AttributedString(text)
    }
}

/// Shows an HTML, SVG or PDF file. The current version loads from disk so its relative assets work;
/// an older version is a backup without extension, loaded as data next to the original.
struct WebPreview: NSViewRepresentable {
    let fileURL: URL
    let version: FileVersion
    var zoom: CGFloat = 1

    final class Coordinator {
        var loadedKey: String?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        view.pageZoom = zoom
        let key = "\(version.url.path)|\(version.date?.timeIntervalSince1970 ?? 0)"
        guard context.coordinator.loadedKey != key else {
            return
        }
        context.coordinator.loadedKey = key
        let folder = fileURL.deletingLastPathComponent()
        if version.isCurrent {
            view.loadFileURL(version.url, allowingReadAccessTo: folder)
        } else if let data = try? Data(contentsOf: version.url) {
            view.load(data, mimeType: mimeType, characterEncodingName: "utf-8", baseURL: folder)
        }
    }

    private var mimeType: String {
        switch fileURL.pathExtension.lowercased() {
        case "svg": "image/svg+xml"
        case "pdf": "application/pdf"
        default: "text/html"
        }
    }
}
