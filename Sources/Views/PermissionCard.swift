import Permissions
import SwiftUI

/// What Claude asks to do, above the message being written or in its place: a clear title, then the whole request.
struct PermissionCard: View {
    @Environment(SessionStore.self) private var store
    let request: PermissionRequest
    let live: LiveSession
    let repositoryPath: String
    /// Return and Escape answer: nothing was being written, or the user turned to the request.
    let isArmed: Bool
    let isDraftFocused: Bool
    let onTakeOver: () -> Void

    @State private var isOpen = false
    @State private var reading = RequestText.Reading()
    @State private var hasReachedEnd = false
    /// How many times the end of the request was asked for.
    @State private var endCalls = 0
    @State private var showsRules = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(caption)
                    .typography(13, 18)
                    .layoutPriority(1)
                if !isArmed {
                    Spacer(minLength: 0)
                    Text("Tab ou un clic ici pour répondre au clavier")
                        .typography(12, 18)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(Theme.secondaryText)
            Text(verbatim: request.title)
                .typography(17, 22, .semibold)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
                .accessibilityAddTraits(.isHeader)
            if !request.isValidation {
                RequestBox(request: request, reading: $reading, endCalls: endCalls)
                    .padding(.top, 14)
            } else if !request.validationSummary.isEmpty {
                validation
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    denyButton()
                    Spacer(minLength: 0)
                    alwaysButton()
                    allowButton()
                }
                VStack(spacing: 8) {
                    allowButton(fillsWidth: true)
                    alwaysButton(fillsWidth: true)
                    denyButton(fillsWidth: true)
                }
            }
            .paused(!isOpen)
            .padding(.top, 16)
        }
        .padding(20)
        .background(RequestKeys(
            isDraftFocused: isDraftFocused, isArmed: isArmed, isOpen: isOpen, refusesQuickApproval: request.refusesQuickApproval
        ) { outcome in
            switch outcome {
            case .allow: allow()
            case .deny: live.deny(request)
            case .takeOver: onTakeOver()
            case .ignore, .pass: break
            }
        })
        .answerPause(for: Trigger(requestID: request.id, canAllow: canAllow), isOver: $isOpen)
        .onChange(of: reading) {
            if reading.overflows, reading.isAtEnd {
                hasReachedEnd = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(caption)
    }

    private struct Trigger: Hashable {
        let requestID: PermissionRequest.ID
        let canAllow: Bool
    }

    /// Nothing is allowed while its end was never in view: a command can hide below many empty lines.
    private var canAllow: Bool {
        reading.isAtEnd || hasReachedEnd
    }

    private func allow() {
        if canAllow {
            live.allow(request)
        } else {
            endCalls += 1
        }
    }

    private var caption: String {
        let queue = PermissionRequest.queue(live.permissions.count - 1).map { " (\($0))" } ?? ""
        return (request.isValidation ? "Le workflow attend ta validation" : "Claude demande ton autorisation") + queue
    }

    private func denyButton(fillsWidth: Bool = false) -> some View {
        Button {
            live.deny(request)
        } label: {
            KeyedLabel(title: "Refuser", key: isArmed ? "esc" : nil, color: Theme.keyOnDark)
        }
        .buttonStyle(.kobo(.secondary, fillsWidth: fillsWidth))
    }

    @ViewBuilder
    private func alwaysButton(fillsWidth: Bool = false) -> some View {
        if !request.isValidation, !request.suggestions.isEmpty {
            Button("Toujours autoriser") { showsRules = true }
                .buttonStyle(.kobo(.secondary, fillsWidth: fillsWidth))
                .disabled(!canAllow)
                .help("Voir la règle qui serait enregistrée")
                .popover(isPresented: $showsRules, arrowEdge: .top) {
                    StandingRules(
                        rules: StandingRule.list(suggestions: request.suggestions, repositoryPath: repositoryPath, home: KoboPaths.home.path),
                        onCancel: { showsRules = false },
                        onConfirm: { live.allow(request, always: true) }
                    )
                }
        }
    }

    private func allowButton(fillsWidth: Bool = false) -> some View {
        Button(action: allow) {
            KeyedLabel(
                title: !canAllow ? "Lire la suite" : request.isValidation ? "Valider" : "Autoriser",
                key: isArmed && !request.refusesQuickApproval ? "⏎" : nil, color: Theme.keyOnLight
            )
        }
        .buttonStyle(.kobo(.primary, fillsWidth: fillsWidth))
    }

    private var validation: some View {
        ScrollView {
            ValidationText(text: request.validationSummary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: RequestBox.maximumHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.code, in: .rect(cornerRadius: 12, style: .continuous))
        .padding(.top, 14)
    }

    private struct KeyedLabel: View {
        let title: String
        let key: String?
        let color: Color

        var body: some View {
            HStack(spacing: 6) {
                Text(title)
                if let key {
                    Text(key)
                        .fontWeight(.regular)
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

/// The tool's real name and everything it is given, never shortened: past a few lines it scrolls, and says so until
/// the end was reached.
private struct RequestBox: View {
    static let maximumHeight: CGFloat = 220
    /// Longer names go on a line of their own.
    private static let longestSideName = 14

    let request: PermissionRequest
    @Binding var reading: RequestText.Reading
    let endCalls: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if request.toolName.count > Self.longestSideName || request.details.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        name
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14)
                            .padding(.top, 12)
                            .padding(.bottom, request.details.isEmpty ? 12 : -4)
                        if !request.details.isEmpty {
                            text
                        }
                    }
                } else {
                    HStack(alignment: .top, spacing: 2) {
                        text
                        name
                            .padding(.top, 12)
                            .padding(.trailing, 14)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.code, in: .rect(cornerRadius: 12, style: .continuous))
            if reading.overflows {
                Label(
                    reading.isAtEnd ? "Fin de la demande" : "La demande continue plus bas : fais-la défiler",
                    systemImage: reading.isAtEnd ? "checkmark" : "arrow.down"
                )
                .typography(12, 16)
                .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private var text: some View {
        RequestText(details: request.details, isLarge: request.isLarge, maximumHeight: Self.maximumHeight, endCalls: endCalls) { reading = $0 }
    }

    private var name: some View {
        Text(verbatim: request.toolName)
            .typography(13, 18)
            .foregroundStyle(Theme.secondaryText)
            .textSelection(.enabled)
            .accessibilityLabel("Outil : \(request.toolName)")
    }
}

/// What « Toujours autoriser » would keep, and where, before anything is written.
private struct StandingRules: View {
    let rules: [StandingRule]
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Toujours autoriser")
                .typography(15, 20, .semibold)
                .accessibilityAddTraits(.isHeader)
            ForEach(places, id: \.self) { place in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rules.filter { $0.place == place }, id: \.self) { rule in
                        Text("\(Text("\(rule.kind) ").font(.system(size: 13)).foregroundStyle(Theme.secondaryText))\(Text(verbatim: rule.text))")
                            .typography(13, 18, design: .monospaced)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Theme.code, in: .rect(cornerRadius: 12, style: .continuous))
                .padding(.top, 12)
                Text(verbatim: words(for: place))
                    .typography(12, 16)
                    .foregroundStyle(Theme.prompt)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            HStack(spacing: 8) {
                Button("Annuler", action: onCancel)
                    .buttonStyle(.kobo(.secondary))
                Spacer(minLength: 0)
                PausedAnswers(for: rules) {
                    Button(isSaved ? "Enregistrer et autoriser" : "Autoriser", action: onConfirm)
                        .buttonStyle(.kobo(.primary))
                }
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 420)
        .foregroundStyle(Theme.text)
    }

    private var places: [StandingRule.Place] {
        rules.map(\.place).reduce(into: []) { places, place in
            if !places.contains(place) {
                places.append(place)
            }
        }
    }

    private var isSaved: Bool {
        places.contains { $0 != .session }
    }

    private func words(for place: StandingRule.Place) -> String {
        switch place {
        case .file(let path):
            let home = KoboPaths.home.path
            return "Enregistré dans \(path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path). Claude ne demandera plus pour ce que couvre cette règle."
        case .session:
            return "Jusqu'à la fin de cette session : rien n'est enregistré."
        case .unknown(let name):
            return name.isEmpty ? "Claude Code ne dit pas où ce sera enregistré." : "Enregistré par Claude Code dans « \(name) »."
        }
    }
}
