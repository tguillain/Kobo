import SwiftUI

/// The app's push buttons: a light one for the action to take, grey ones for the others.
struct KoboButtonStyle: ButtonStyle {
    enum Role {
        case primary
        case secondary
    }

    var role: Role
    var height: CGFloat = Theme.buttonHeight
    /// Takes the width it is given, for buttons that share a row.
    var fillsWidth = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isPaused) private var isPaused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: role == .primary ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(role == .primary ? Theme.canvas : Theme.text)
            .padding(.horizontal, height < Theme.buttonHeight ? 14 : 16)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: height)
            .background(role == .primary ? AnyShapeStyle(Theme.text) : AnyShapeStyle(Theme.control), in: .capsule)
            .overlay {
                if configuration.isPressed {
                    Capsule().fill(.black.opacity(role == .primary ? 0.15 : 0.2))
                }
            }
            .opacity(isEnabled ? 1 : isPaused ? 0.7 : 0.45)
            .contentShape(.capsule)
    }
}

extension ButtonStyle where Self == KoboButtonStyle {
    static func kobo(_ role: KoboButtonStyle.Role, height: CGFloat = Theme.buttonHeight, fillsWidth: Bool = false) -> KoboButtonStyle {
        KoboButtonStyle(role: role, height: height, fillsWidth: fillsWidth)
    }
}

/// A button drawn by its label alone, that only answers to the press: it stays as drawn when it is disabled.
struct DrawnButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A round button holding a single icon. Its name is said by VoiceOver and shown as a tooltip.
struct IconButton: View {
    enum Backdrop {
        /// On the canvas or over a page: Liquid Glass.
        case glass
        /// On a panel.
        case filled
        /// Inside a bar or a card.
        case bare
    }

    let title: String
    let symbol: String
    var size: CGFloat = Theme.buttonHeight
    var iconSize: CGFloat = 15
    var backdrop: Backdrop = .bare
    var isOn = false
    var color: Color = Theme.text
    var help: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            IconLabel(symbol: symbol, size: size, iconSize: iconSize, backdrop: backdrop, isOn: isOn, color: color)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(help ?? title)
    }
}

/// The look of an `IconButton`, also used as the label of a menu.
struct IconLabel: View {
    let symbol: String
    var size: CGFloat = Theme.buttonHeight
    var iconSize: CGFloat = 15
    var backdrop: IconButton.Backdrop = .bare
    var isOn = false
    var color: Color = Theme.text

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Icon(symbol, size: iconSize)
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(isOn ? Theme.selected : isHovered && isEnabled ? Theme.separator : .clear, in: .circle)
            .modifier(BackdropModifier(backdrop: backdrop))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(.circle)
            .onHover { isHovered = $0 }
    }

    private struct BackdropModifier: ViewModifier {
        let backdrop: IconButton.Backdrop

        func body(content: Content) -> some View {
            switch backdrop {
            case .glass: content.glassBar(in: .circle, isInteractive: true)
            case .filled: content.background(Theme.control, in: .circle)
            case .bare: content
            }
        }
    }
}

/// A row of tabs or choices where one is picked, as the segmented controls of Liquid Glass bars.
struct SegmentedTabs<Value: Hashable>: View {
    let values: [Value]
    let title: (Value) -> String
    @Binding var selection: Value
    var height: CGFloat = Theme.buttonHeight
    var isGlass = true

    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let row = HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                let isSelected = value == selection
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        selection = value
                    }
                } label: {
                    Text(title(value))
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Theme.selected)
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .frame(height: height)

        if isGlass {
            row.glassBar(in: .capsule)
        } else {
            row.background(Theme.separator, in: .capsule)
        }
    }
}

extension View {
    /// The bars and round buttons that float over the canvas or a page: Liquid Glass, dense enough to be read over anything.
    func glassBar(in shape: some Shape, isInteractive: Bool = false) -> some View {
        background(Theme.bar, in: shape)
            .glassEffect(.regular.interactive(isInteractive), in: shape)
    }
}

/// A line between two parts of a panel or two rows of a list.
struct Hairline: View {
    var body: some View {
        Theme.separator
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// Three dots hopping one after the other while an answer is being written.
struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<3) { index in
                    let phase = (time / 1.2 - Double(index) * 0.125).truncatingRemainder(dividingBy: 1)
                    let lift = !reduceMotion && phase < 0.3 ? sin(phase / 0.3 * .pi) : 0
                    Circle()
                        .frame(width: 4, height: 4)
                        .offset(y: -3 * lift)
                        .opacity(0.5 + 0.5 * lift)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
