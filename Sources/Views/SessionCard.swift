import Permissions
import SwiftUI

/// The card of a session that is awake. Its companion stands on its edge when Claude waits for the user, whose answer
/// can be given right there, and hides behind it while Claude works.
struct SessionCard: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: SessionSummary
    let companions: Namespace.ID

    @State private var isHovered = false

    var body: some View {
        let state = store.state(of: session)

        CompanionOnEdge(state: state, color: store.looks.color(of: session.repositoryPath).color, match: (session.id, companions)) {
            VStack(alignment: .leading, spacing: 0) {
                if state == .waiting {
                    WaitingContent(session: session, onOpen: open)
                } else {
                    working
                }
                if let mockup = store.pinnedMockup(of: session) {
                    MockupThumbnail(file: mockup)
                        .padding(.top, state == .waiting ? 14 : 0)
                        .padding(.bottom, state == .waiting ? 0 : 16)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, state == .waiting ? 16 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(state == .waiting ? Theme.raised : Theme.quietCard, in: shape)
            .overlay {
                shape
                    .fill(.white.opacity(isHovered ? 0.03 : 0))
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onTapGesture(perform: open)
        }
        .sessionMenu(session)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state == .waiting ? "\(session.title), t'attend" : "\(session.title), travaille")
    }

    private let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)

    private var working: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(session.title)
                        .typography(13, 16, .semibold)
                        .lineLimit(1)
                    BornFromIdea(sessionID: session.id)
                }
                Text(session.focus)
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Ouvrir la session")
    }

    private func open() {
        openWindow.session(session.id)
    }
}

/// What Claude asks on the canvas and the ways to answer it: a permission, one of the replies it proposes, or a few words.
private struct WaitingContent: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary
    let onOpen: () -> Void

    @State private var draft = ""

    var body: some View {
        let live = store.live[session.id]
        let permission = live?.permissions.first

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(session.title, action: onOpen)
                    .buttonStyle(SubtitleButtonStyle())
                    .help("Ouvrir la session")
                BornFromIdea(sessionID: session.id)
                Spacer(minLength: 6)
                Text(session.lastActivity.shortFrench)
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            if let permission, let live {
                CardRequest(request: permission, live: live, onOpen: onOpen)
                    .id(permission.id)
            } else if let step = session.nextStep, let asked = step.question {
                question(asked)
                if step.choices.isEmpty {
                    replyField
                } else {
                    // The recommended reply, first in the list, is the light button at the end of the row.
                    CardAnswers(for: step) {
                        ForEach(Array(step.choices.enumerated().reversed()), id: \.offset) { index, choice in
                            CardAnswer(choice) { reply(choice) }
                                .buttonStyle(.kobo(index == 0 ? .primary : .secondary, height: Theme.smallButtonHeight, fillsWidth: true))
                                .help("Répondre « \(choice) » à Claude")
                        }
                    }
                    .id(step)
                    .padding(.top, 14)
                }
            } else {
                Text(inlineMarkdown(session.nextStep?.recap ?? session.lastAssistantText ?? "Claude a fini, à toi."))
                    .typography(13, 18)
                    .foregroundStyle(Theme.bodyText)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                replyField
            }
            if let error = live?.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .typography(12, 16)
                    .lineLimit(3)
                    .padding(.top, 10)
            }
        }
    }

    private func question(_ text: String) -> some View {
        Text(inlineMarkdown(text))
            .typography(15, 20, .semibold)
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }

    private var replyField: some View {
        TextField("Répondre à Claude", text: $draft, prompt: Text("Répondre…").foregroundStyle(Theme.prompt))
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 14)
            .frame(height: Theme.smallButtonHeight)
            .background(Theme.control, in: .capsule)
            .onSubmit { reply(draft) }
            .padding(.top, 14)
    }

    private func reply(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        store.reply(text, to: session)
        draft = ""
    }
}

/// What Claude asks to do, on the canvas. It can be accepted there only when the whole of it is there to read, tool
/// included; otherwise the session shows it.
private struct CardRequest: View {
    let request: PermissionRequest
    let live: LiveSession
    let onOpen: () -> Void

    /// Height of the whole text and place of its box on the canvas.
    @State private var height: CGFloat = 0
    @State private var frame: CGRect = .zero
    @State private var isReadable = false

    private static let maximumHeight: CGFloat = 8 * 16
    /// Far more than the box holds: past it, the text isn't even laid out.
    private static let longestText = 1000

    var body: some View {
        let text = text
        let isWhole = !request.isLarge && !text.isCut && height > 0 && height <= Self.maximumHeight
        let canAllow = isWhole && isReadable

        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: request.title)
                .typography(15, 20, .semibold)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                if !request.isValidation {
                    Text(verbatim: request.toolName)
                        .typography(12, 16)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Outil : \(request.toolName)")
                }
                if !text.value.characters.isEmpty {
                    Text(text.value)
                        .typography(12, 16, design: request.isValidation ? .default : .monospaced)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: min(height, Self.maximumHeight), alignment: .top)
                        .clipped()
                }
                if height > 0, !isWhole {
                    Text("La demande continue…")
                        .typography(12, 16)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.code, in: .rect(cornerRadius: 12, style: .continuous))
            .onCanvasFrame { frame = $0 }
            .background(ReadableProbe(frame: frame, isReadable: $isReadable))
            .padding(.top, 10)
            if let queue = PermissionRequest.queue(live.permissions.count - 1) {
                Text(queue.prefix(1).uppercased() + queue.dropFirst())
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.top, 8)
            }
            CardAnswers(for: canAllow) {
                CardAnswer("Refuser") { live.deny(request) }
                    .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight, fillsWidth: true))
                if canAllow {
                    CardAnswer(request.isValidation ? "Valider" : "Autoriser") { live.allow(request) }
                        .buttonStyle(.kobo(.primary, height: Theme.smallButtonHeight, fillsWidth: true))
                } else {
                    Button("Voir la demande", action: onOpen)
                        .buttonStyle(.kobo(.primary, height: Theme.smallButtonHeight, fillsWidth: true))
                        .help("Lire la demande en entier dans la session, puis y répondre")
                }
            }
            .padding(.top, 14)
        }
    }

    private var text: (value: AttributedString, isCut: Bool) {
        if request.isValidation {
            let summary = request.validationSummary
            return (inlineMarkdown(String(summary.prefix(Self.longestText))), summary.count > Self.longestText)
        }
        var value = AttributedString()
        var left = Self.longestText
        for (index, detail) in request.details.enumerated() {
            guard left > 0 else {
                return (value, true)
            }
            var label = AttributedString((index > 0 ? "\n" : "") + detail.prefix)
            label.font = .system(size: 12)
            label.foregroundColor = Theme.secondaryText
            value += label + AttributedString(detail.value.prefix(left))
            left -= detail.value.count
        }
        return (value, left < 0)
    }
}

/// Follows whether a part of the canvas can be read where it is. It is a view of its own so that the card isn't drawn
/// again at each step of a zoom.
private struct ReadableProbe: View {
    @Environment(SessionStore.self) private var store
    let frame: CGRect
    @Binding var isReadable: Bool

    var body: some View {
        Color.clear
            .onChange(of: store.layout.isReadable(frame), initial: true) { _, isNow in
                isReadable = isNow
            }
    }
}

private struct CardAnswer: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title) {
            if !PressedInputs.isClickingAgain {
                action()
            }
        }
    }
}

/// The answers of a card. They wait a moment each time `offer`, what can be answered, changes, and each time the card
/// moves: on the canvas, where answering one brings the next one up right under the pointer, or with the canvas, which
/// comes back to its place when a project's page is closed.
private struct CardAnswers<Offer: Hashable, Answers: View>: View {
    private struct Trigger: Hashable {
        let offer: Offer
        let place: [Int]
        let isCanvasMoving: Bool
    }

    let offer: Offer
    let answers: Answers
    @State private var place: [Int] = []
    @State private var isCanvasMoving = false

    init(for offer: Offer, @ViewBuilder answers: () -> Answers) {
        self.offer = offer
        self.answers = answers()
    }

    var body: some View {
        PausedAnswers(for: Trigger(offer: offer, place: place, isCanvasMoving: isCanvasMoving)) {
            ChoiceRow { answers }
        }
        .onCanvasFrame { place = [Int($0.minX.rounded()), Int($0.minY.rounded())] }
        .background(CanvasMoveProbe(isMoving: $isCanvasMoving))
    }
}

/// Follows whether the canvas is being moved or zoomed. A view of its own, like `ReadableProbe`: the answers are only
/// drawn again when a movement starts and when it ends.
private struct CanvasMoveProbe: View {
    @Environment(SessionStore.self) private var store
    @Binding var isMoving: Bool

    var body: some View {
        let position = [store.layout.offset.width, store.layout.offset.height, store.layout.scale]
        Color.clear
            .onChange(of: position) { isMoving = true }
            .task(id: position) {
                try? await Task.sleep(for: .milliseconds(100))
                if !Task.isCancelled {
                    isMoving = false
                }
            }
    }
}

/// Buttons sharing the width of a card: equal when their words allow it, larger for the longer ones otherwise,
/// and one under the other, the last on top, when they don't fit in a row.
private struct ChoiceRow: Layout {
    private static let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +)
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        guard widths(in: width, subviews) == nil else {
            return CGSize(width: width, height: height)
        }
        let count = CGFloat(subviews.count)
        return CGSize(width: width, height: height * count + Self.spacing * max(count - 1, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if let widths = widths(in: bounds.width, subviews) {
            var x = bounds.minX
            for (subview, width) in zip(subviews, widths) {
                subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
                x += width + Self.spacing
            }
        } else {
            var y = bounds.minY
            for subview in subviews.reversed() {
                let height = subview.sizeThatFits(.unspecified).height
                subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
                y += height + Self.spacing
            }
        }
    }

    /// The width of each button in one row, or nil when the row is too narrow.
    private func widths(in width: CGFloat, _ subviews: Subviews) -> [CGFloat]? {
        let count = CGFloat(subviews.count)
        guard count > 0 else {
            return []
        }
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        let available = width - Self.spacing * (count - 1)
        let equal = available / count
        if ideal.allSatisfy({ $0 <= equal }) {
            return ideal.map { _ in equal }
        }
        let left = available - ideal.reduce(0, +)
        return left >= 0 ? ideal.map { $0 + left / count } : nil
    }
}

/// The sleeping sessions of a project in one list, each companion lying in its row.
struct SleepingList: View {
    @Environment(SessionStore.self) private var store
    let sessions: [SessionSummary]
    let companions: Namespace.ID

    @State private var showsAll = false
    private static let collapsedCount = 3

    var body: some View {
        let shown = showsAll ? sessions : Array(sessions.prefix(Self.collapsedCount))
        let hidden = sessions.count - Self.collapsedCount

        VStack(spacing: 0) {
            ForEach(shown) { session in
                SleepingRow(session: session, companions: companions)
                    .overlay(alignment: .top) {
                        if session.id != shown.first?.id {
                            separator
                        }
                    }
            }
            if hidden > 0 {
                Button {
                    withAnimation(.snappy) {
                        showsAll.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showsAll ? "Replier" : hidden == 1 ? "1 autre en sieste" : "\(hidden) autres en sieste")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(showsAll ? 180 : 0))
                        Spacer(minLength: 0)
                    }
                    .typography(12, 16)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.leading, 60)
                    .frame(height: 40)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .top) { separator }
            }
        }
        .background(Theme.sheet, in: .rect(cornerRadius: Theme.listRadius, style: .continuous))
        .clipShape(.rect(cornerRadius: Theme.listRadius, style: .continuous))
    }

    private var separator: some View {
        Hairline()
            .padding(.leading, 60)
    }
}

private struct SleepingRow: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: SessionSummary
    let companions: Namespace.ID

    @State private var isHovered = false

    var body: some View {
        Button {
            openWindow.session(session.id)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    CompanionView(state: .sleeping, color: store.looks.color(of: session.repositoryPath).color, size: 32)
                        .matchedGeometryEffect(id: session.id, in: companions, properties: .position)
                    Text(session.title)
                        .typography(13, 16, .medium)
                        .lineLimit(1)
                    BornFromIdea(sessionID: session.id)
                    Spacer(minLength: 0)
                    Text(session.lastActivity.shortFrench)
                        .typography(12, 16)
                        .foregroundStyle(Theme.secondaryText)
                        .layoutPriority(1)
                }
                .frame(height: 48)
                if let mockup = store.pinnedMockup(of: session) {
                    MockupThumbnail(file: mockup)
                        .padding(.bottom, 16)
                }
            }
            .padding(.horizontal, 16)
            .background(.white.opacity(isHovered ? 0.04 : 0))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .sessionMenu(session)
        .accessibilityLabel("\(session.title), fait sa sieste, \(session.lastActivity.shortFrench)")
    }
}

/// Marks a session that started as an idea on the canvas.
private struct BornFromIdea: View {
    @Environment(SessionStore.self) private var store
    let sessionID: String

    var body: some View {
        if let idea = store.ideas.idea(forSession: sessionID) {
            Icon(Icon.note, size: 11)
                .foregroundStyle(Theme.secondaryText)
                .help("Née de l'idée « \(idea.text) »")
                .accessibilityLabel("Née d'une idée")
        }
    }
}

/// The mockup put on a card, drawn as a still picture: a live page would be laid out again at each step of a zoom.
private struct MockupThumbnail: View {
    let file: SessionFile
    private static let page = CGSize(width: 1280, height: 800)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.white.opacity(0.06)
                .aspectRatio(Self.page.width / Self.page.height, contentMode: .fit)
                .overlay {
                    if let version = file.versions.last, let image = ScreenSnapshots.shared.image(for: file, version: version, size: Self.page) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                }
                .clipShape(.rect(cornerRadius: 10, style: .continuous))
            Label(file.name, systemImage: "pin")
                .typography(12, 16)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Maquette posée, \(file.name)")
    }
}

extension SessionStore {
    /// The mockup the user put on the canvas from the session's preview, if it still exists.
    fileprivate func pinnedMockup(of session: SessionSummary) -> SessionFile? {
        guard showPinnedPreviews, let path = pinnedPreview(for: session.id) else {
            return nil
        }
        let url = URL(fileURLWithPath: path)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            return nil
        }
        return SessionFile(path: path, lastTouched: date, versions: [FileVersion(number: 1, url: url, date: date, isCurrent: true)])
    }
}

extension Date {
    /// "il y a 2 min", "hier", "lundi", "3 déc." — short, like a conversation.
    var shortFrench: String {
        let french = Locale(identifier: "fr_FR")
        let calendar = Calendar.current
        if calendar.isDateInToday(self) {
            return formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(french))
        }
        if calendar.isDateInYesterday(self) {
            return "hier"
        }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self), to: calendar.startOfDay(for: .now)).day, days < 7 {
            return formatted(.dateTime.weekday(.wide).locale(french))
        }
        return formatted(.dateTime.day().month(.abbreviated).locale(french))
    }
}
