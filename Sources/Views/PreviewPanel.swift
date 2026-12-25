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

    var title: String {
        switch self {
        case .board: "Tableau"
        case .preview: "Aperçu"
        case .files: "Fichiers"
        case .artifacts: "Artefacts"
        }
    }
}

/// Beside the conversation: the screens Claude made on a board, one of them with its versions, and every file it wrote.
struct PreviewPanel: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary
    let outputs: SessionOutputs
    @Binding var tab: PreviewTab
    @Binding var selectedPath: String?
    @Binding var selectedVersion: Int?

    private var selectedFile: SessionFile? {
        outputs.files.first { $0.path == selectedPath } ?? outputs.visualFiles.first ?? outputs.files.first
    }

    private var tabs: [PreviewTab] {
        [
            outputs.visualFiles.isEmpty ? nil : .board,
            .preview,
            .files,
            outputs.artifacts.isEmpty ? nil : .artifacts,
        ].compactMap { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            SegmentedTabs(values: tabs, title: \.title, selection: $tab, height: 32, isGlass: false)
                .frame(maxWidth: CGFloat(tabs.count) * 120)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .accessibilityLabel("Contenu de l'aperçu")

            switch tab {
            case .board:
                BoardView(session: session, outputs: outputs) { file in
                    show(file)
                }
                .padding(.top, 8)
            case .preview:
                if let file = selectedFile {
                    FilePreview(session: session, file: file, selectedVersion: $selectedVersion)
                } else {
                    ContentUnavailableView("Rien à montrer pour l'instant", systemImage: "eye", description: Text("Les fichiers que Claude écrit s'afficheront ici."))
                }
            case .files:
                fileList
            case .artifacts:
                artifactList
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.canvas)
    }

    private func show(_ file: SessionFile) {
        selectedPath = file.path
        selectedVersion = nil
        tab = .preview
    }

    @ViewBuilder
    private var fileList: some View {
        if outputs.files.isEmpty {
            ContentUnavailableView("Aucun fichier modifié", systemImage: "doc")
        } else {
            list(outputs.files) { file in
                Button {
                    show(file)
                } label: {
                    row(symbol: symbol(for: file), title: file.name, detail: file.displayPath(relativeTo: session.projectPath)) {
                        Text(file.exists ? (file.versions.count > 1 ? "\(file.versions.count) versions" : "") : file.versions.isEmpty ? "supprimé" : "copie gardée")
                            .typography(12, 16)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
    }

    private var artifactList: some View {
        list(outputs.artifacts) { artifact in
            Link(destination: artifact.url) {
                row(symbol: "sparkles.rectangle.stack", title: artifact.title, detail: "claude.ai, s'ouvre dans le navigateur") {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
        }
    }

    private func list<Item: Identifiable, Row: View>(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    row(item)
                        .buttonStyle(.plain)
                        .overlay(alignment: .top) {
                            if item.id != items.first?.id {
                                Hairline().padding(.leading, 36)
                            }
                        }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private func row(symbol: String, title: String, detail: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .frame(width: 20)
                .foregroundStyle(Theme.secondaryText)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .typography(13, 18, .semibold)
                Text(detail)
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 10)
        .contentShape(.rect)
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
    @Binding var selectedVersion: Int?

    private var version: FileVersion? {
        file.versions.first { $0.number == selectedVersion } ?? file.versions.last
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.displayPath(relativeTo: session.projectPath))
                        .typography(13, 18, .semibold)
                        .truncationMode(.middle)
                    if let date = version?.date {
                        Text(updatedLabel(date))
                            .typography(12, 16)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if file.versions.count > 1, let version {
                    versionMenu(version)
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 16)
            .frame(height: 36)
            .padding(.top, 18)

            Group {
                if let version {
                    PreviewContent(file: file, version: version)
                } else {
                    ContentUnavailableView("Fichier supprimé", systemImage: "trash", description: Text("Claude Code n'en a pas gardé de copie."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(file.kind == .web ? 1 : 0))
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 18)

            // Icons alone once the panel is too narrow for the words.
            ViewThatFits(in: .horizontal) {
                actions
                actions
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.kobo(.secondary))
            .padding(16)
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button(action: openLarge) {
                Label("Ouvrir en grand", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .disabled(version == nil)
            .help("Ouvrir en grand")
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([file.url])
            } label: {
                Label("Finder", systemImage: "folder")
            }
            .disabled(!file.exists)
            .help("Afficher dans le Finder")
            Spacer(minLength: 0)
            if file.kind.isVisual {
                let isPinned = store.pinnedPreview(for: session.id) == file.path
                Button {
                    store.pinPreview(isPinned ? nil : file.path, for: session.id)
                } label: {
                    Label(isPinned ? "Retirer de la toile" : "Poser sur la toile", systemImage: isPinned ? "pin.slash" : "pin")
                }
                .help(isPinned ? "Retirer la maquette de la carte sur la toile" : "Afficher cette maquette sur la carte de la session")
            }
        }
    }

    private func versionMenu(_ shown: FileVersion) -> some View {
        Menu {
            ForEach(file.versions.reversed()) { item in
                Toggle(isOn: Binding(
                    get: { item.number == shown.number },
                    set: { _ in selectedVersion = item.isCurrent ? nil : item.number }
                )) {
                    Text(item.isCurrent ? "Version \(item.number), actuelle" : "Version \(item.number)")
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text("Version \(shown.number)")
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Voir une autre version")
    }

    private func updatedLabel(_ date: Date) -> String {
        let when = date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(Locale(identifier: "fr_FR")))
        return version?.isCurrent == true ? "mis à jour \(when)" : "écrite \(when)"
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
            .background(Theme.code)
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
