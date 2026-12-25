import SwiftUI

/// A project's workflow editor: the blocks to add on the left, the graph in the middle, and on the right the block
/// being looked at, where the user validates what a run asks and tells the local AI what to change.
struct WorkflowWindow: View {
    @Environment(SessionStore.self) private var store
    @State private var document: WorkflowDocument
    @State private var selection: UUID?
    @State private var proposal: WorkflowProposal?
    @State private var pendingTemplate: WorkflowTemplate?

    private static let margin: CGFloat = 8
    private static let paletteWidth: CGFloat = 216
    private static let inspectorWidth: CGFloat = 344
    private static let panelRadius: CGFloat = 18

    init(reference: WorkflowReference) {
        _document = State(initialValue: WorkflowDocument(repositoryPath: reference.repositoryPath))
    }

    private var projectName: String {
        URL(fileURLWithPath: document.repositoryPath).lastPathComponent
    }

    private var run: WorkflowRun? {
        store.latestRun(in: document.repositoryPath)
    }

    private var color: Color {
        store.looks.color(of: document.repositoryPath).color
    }

    var body: some View {
        let insets = EdgeInsets(
            top: 56, leading: Self.margin + Self.paletteWidth + Self.margin,
            bottom: 40, trailing: document.workflow == nil ? Self.margin : Self.margin + Self.inspectorWidth
        )

        ZStack {
            if let workflow = proposal?.result ?? document.workflow {
                WorkflowCanvas(
                    document: document,
                    workflow: workflow,
                    added: proposal?.added ?? [],
                    changed: proposal?.changed ?? [],
                    isPreview: proposal != nil,
                    run: run,
                    color: color,
                    insets: insets,
                    selection: $selection
                )
            } else {
                DotGrid()
                WorkflowEmptyState(onPick: start)
                    .padding(insets)
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 12) {
                header
                if let error = document.loadError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .typography(13, 18)
                        .padding(12)
                        .background(Theme.raised, in: .rect(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
        }
        .overlay(alignment: .leading) {
            palette
                .padding([.leading, .vertical], Self.margin)
        }
        .overlay(alignment: .trailing) {
            if document.workflow != nil {
                WorkflowInspector(document: document, run: run, color: color, selection: $selection, proposal: $proposal)
                    .frame(width: Self.inspectorWidth)
                    .frame(maxHeight: .infinity)
                    .background(Theme.sheet, in: .rect(cornerRadius: Self.panelRadius, style: .continuous))
                    .clipShape(.rect(cornerRadius: Self.panelRadius, style: .continuous))
                    .panelRing(Self.panelRadius)
                    .padding([.trailing, .vertical], Self.margin)
            }
        }
        .foregroundStyle(Theme.text)
        .background(Theme.canvas)
        .background(WindowChrome())
        .ignoresSafeArea()
        .navigationTitle("Workflow, \(projectName)")
        .confirmationDialog(
            "Remplacer le workflow par « \(pendingTemplate?.title ?? "") » ?",
            isPresented: Binding(get: { pendingTemplate != nil }, set: { if !$0 { pendingTemplate = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remplacer") {
                if let pendingTemplate {
                    start(pendingTemplate)
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Tu pourras revenir en arrière avec ⌘Z.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                if let workflow = document.workflow {
                    TextField("Nom du workflow", text: Binding(
                        get: { workflow.name },
                        set: { name in document.update(undoable: false) { $0.name = name } }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .bold))
                    .frame(height: 20)
                    .background(NoInitialFocus())
                    .help("Renommer le workflow")
                } else {
                    Text("Workflow")
                        .typography(15, 20, .bold)
                }
                Text("\(projectName), workflow.json")
                    .typography(12, 14)
                    .foregroundStyle(Theme.secondaryText)
            }
            .lineLimit(1)
            .frame(width: 160, alignment: .leading)
            Spacer(minLength: 12)
            if let workflow = document.workflow {
                WorkflowRunPill(document: document, workflow: workflow, run: run) {
                    selection = nil
                }
                .disabled(proposal != nil)
                .layoutPriority(1)
                Spacer(minLength: 12)
                HStack(spacing: 4) {
                    IconButton(title: "Ranger les blocs", symbol: "square.grid.2x2", size: 40, help: "Remettre les blocs en rangées, dans l'ordre où ils s'enchaînent") {
                        withAnimation(.snappy) { document.update { $0.arrange() } }
                    }
                    .disabled(proposal != nil)
                    IconButton(title: "Annuler", symbol: "arrow.uturn.backward", size: 40, help: "Annuler (⌘Z)", action: undo)
                        .keyboardShortcut("z", modifiers: .command)
                        .disabled(!document.canUndo || proposal != nil)
                }
                .padding(.horizontal, 4)
                .frame(height: Theme.buttonHeight)
                .glassBar(in: .capsule)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 20)
        .frame(height: 56)
        .background(WindowDragArea())
    }

    // MARK: Palette

    private var palette: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heading("Blocs")
                ForEach(WorkflowBlockKind.allCases) { kind in
                    Button {
                        add(kind)
                    } label: {
                        Label { Text(kind.title) } icon: { WorkflowKindIcon(kind: kind) }
                    }
                    .draggable(kind.rawValue)
                    .help("Glisse sur le graphe, ou clique pour l'ajouter à la fin")
                }
                heading("Modèles")
                    .padding(.top, 20)
                ForEach(WorkflowTemplate.allCases) { template in
                    Button {
                        if document.workflow?.blocks.isEmpty == false {
                            pendingTemplate = template
                        } else {
                            start(template)
                        }
                    } label: {
                        Label { Text(template.title) } icon: { Image(systemName: "square.stack").font(.system(size: 15)) }
                    }
                    .help("Partir de ce modèle")
                }
            }
            .buttonStyle(PaletteRowStyle())
            .disabled(proposal != nil)
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .padding(.top, 56)
        .frame(width: Self.paletteWidth)
        .frame(maxHeight: .infinity)
        .background(WindowDragArea())
        .clipShape(.rect(cornerRadius: Self.panelRadius, style: .continuous))
        .glassBar(in: .rect(cornerRadius: Self.panelRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Blocs et modèles")
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .typography(11, 14, .semibold)
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private struct PaletteRowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Row(configuration: configuration)
        }

        private struct Row: View {
            let configuration: ButtonStyleConfiguration
            @State private var isHovered = false
            @Environment(\.isEnabled) private var isEnabled

            var body: some View {
                configuration.label
                    .labelStyle(RowLabelStyle())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .frame(height: 32)
                    .background(isEnabled && isHovered ? Theme.separator : .clear, in: .rect(cornerRadius: 8, style: .continuous))
                    .opacity(isEnabled ? 1 : 0.45)
                    .contentShape(.rect)
                    .onHover { isHovered = $0 }
            }
        }

        private struct RowLabelStyle: LabelStyle {
            func makeBody(configuration: Configuration) -> some View {
                HStack(spacing: 10) {
                    configuration.icon
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 20, height: 20)
                    configuration.title
                        .font(.system(size: 13))
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: Actions

    private func start(_ template: WorkflowTemplate?) {
        let workflow = template?.make() ?? {
            var empty = Workflow(name: "Mon workflow")
            empty.blocks = [WorkflowBlock(kind: .trigger, title: "Quand…", detail: "Ce qui lance le workflow")]
            return empty
        }()
        selection = nil
        document.replace(with: workflow)
    }

    private func add(_ kind: WorkflowBlockKind) {
        guard document.workflow != nil else {
            start(nil)
            return
        }
        let block = WorkflowBlock(kind: kind, title: kind.defaultTitle, detail: "")
        document.update { workflow in
            if let last = workflow.orderedBlocks.last {
                workflow.insert(block, after: last.id)
            } else {
                workflow.blocks.append(block)
            }
        }
        selection = block.id
    }

    private func undo() {
        selection = nil
        document.undo()
    }
}

// MARK: Empty state

private struct WorkflowEmptyState: View {
    let onPick: (WorkflowTemplate?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Pas encore de workflow")
                .typography(17, 22, .bold)
            Text("Un workflow décrit comment une idée devient du code livré : les étapes de Claude, ce que vérifie Kōbō, et quand il attend ton feu vert. Pars d'un modèle, tu l'ajusteras ensuite.")
                .typography(13, 19)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
                .padding(.bottom, 12)
            ForEach(WorkflowTemplate.allCases) { template in
                Button {
                    onPick(template)
                } label: {
                    HStack(spacing: 8) {
                        Text(template.title)
                            .typography(13, 18, .semibold)
                        Spacer()
                        Text("\(template.make().blocks.count) blocs")
                            .typography(12, 16)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .frame(height: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Hairline()
            }
            Button("Partir de zéro") {
                onPick(nil)
            }
            .buttonStyle(.kobo(.secondary))
            .padding(.top, 16)
        }
        .padding(24)
        .frame(maxWidth: 440)
        .background(Theme.sheet, in: .rect(cornerRadius: Theme.panelRadius, style: .continuous))
        .panelRing(Theme.panelRadius)
    }
}

/// The window would otherwise open with the workflow's name selected, ready to be typed over.
private struct NoInitialFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Task { @MainActor in
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(100))
                if let window = view.window, window.firstResponder is NSTextView {
                    window.makeFirstResponder(nil)
                    return
                }
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
