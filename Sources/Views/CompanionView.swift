import SwiftUI

/// The little creature that stands for a session. Its posture tells the session's state: up and looking when it waits
/// for the user, eyes narrowed when it works, lying down when it sleeps. `CompanionOnEdge` puts it on a card.
struct CompanionView: View {
    let state: SessionState
    let color: Color
    /// Its width; it is 0.86 as tall when up, 0.56 when lying down.
    var size: CGFloat = 56

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.companionsStandStill) private var standStill

    static func height(_ size: CGFloat, _ state: SessionState) -> CGFloat {
        size * (state == .sleeping ? 0.56 : 0.86)
    }

    /// How much of it shows above the edge it is on: all but its soles when it stands, half when it hides.
    static func visibleHeight(_ size: CGFloat, _ state: SessionState) -> CGFloat {
        switch state {
        case .waiting: (height(size, state) - 2).rounded()
        case .working: size / 2
        case .sleeping: 0
        }
    }

    var body: some View {
        if reduceMotion || standStill {
            creature
        } else {
            creature
                .phaseAnimator([false, true]) { view, isMoved in
                    view
                        .scaleEffect(y: isMoved && state == .sleeping ? 0.94 : 1, anchor: .bottom)
                        .offset(y: isMoved ? lift : 0)
                } animation: { _ in
                    .easeInOut(duration: breath)
                }
        }
    }

    /// How far it moves as it breathes: up on its toes when it waits, down over its work when it works.
    private var lift: CGFloat {
        switch state {
        case .waiting: -size * 3 / 56
        case .working: size * 2 / 56
        case .sleeping: 0
        }
    }

    private var breath: Double {
        switch state {
        case .waiting: 0.8
        case .working: 0.45
        case .sleeping: 1.8
        }
    }

    private var creature: some View {
        CompanionBody(lying: state == .sleeping ? 1 : 0)
            .fill(state == .sleeping ? color.mix(with: .black, by: 0.35, in: .device) : color)
            .overlay {
                ZStack {
                    eyes(for: .waiting)
                    eyes(for: .working)
                    eyes(for: .sleeping)
                }
            }
            .frame(width: size, height: Self.height(size, state))
            .accessibilityHidden(true)
    }

    private func eyes(for eyes: SessionState) -> some View {
        CompanionEyes(state: eyes)
            .frame(width: size, height: Self.height(size, eyes))
            // The body shrinks from the top when it lies down: its eyes stay with its feet.
            .frame(height: Self.height(size, state), alignment: .bottom)
            .opacity(state == eyes ? 1 : 0)
    }
}

extension EnvironmentValues {
    /// Set to draw the companions without their breathing, as when macOS reduces motion.
    #if KOBO_DEMO
    @Entry var companionsStandStill = DemoStage.standsStill
    #else
    @Entry var companionsStandStill = false
    #endif
}

/// The companion's body, drawn in a square 100 wide. `lying` goes from 0, up, to 1, lying down.
struct CompanionBody: Shape {
    var lying: CGFloat

    var animatableData: CGFloat {
        get { lying }
        set { lying = newValue }
    }

    func path(in rect: CGRect) -> Path {
        func between(_ up: CGFloat, _ down: CGFloat) -> CGFloat {
            up + (down - up) * lying
        }
        let side = between(50, 38)
        let top = between(0, 2)
        let bottom = between(86, 56)
        let foot = between(32, 18)
        let sideHandle = between(22.4, 14)
        let topHandle = between(22.4, 22)

        var path = Path()
        path.move(to: CGPoint(x: 0, y: side))
        path.addCurve(to: CGPoint(x: 50, y: top), control1: CGPoint(x: 0, y: sideHandle), control2: CGPoint(x: topHandle, y: top))
        path.addCurve(to: CGPoint(x: 100, y: side), control1: CGPoint(x: 100 - topHandle, y: top), control2: CGPoint(x: 100, y: sideHandle))
        path.addLine(to: CGPoint(x: 100, y: bottom - foot))
        path.addArc(center: CGPoint(x: 100 - foot, y: bottom - foot), radius: foot, startAngle: .zero, endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: foot, y: bottom))
        path.addArc(center: CGPoint(x: foot, y: bottom - foot), radius: foot, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 100, y: rect.height / bottom))
    }
}

private struct CompanionEyes: View {
    let state: SessionState

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 100, y: size.width / 100)
            for eye in [0, state == .sleeping ? 34 : 38] as [CGFloat] {
                switch state {
                case .waiting:
                    context.fill(Path(roundedRect: CGRect(x: 22 + eye, y: 27, width: 18, height: 29), cornerRadius: 9), with: .color(.white))
                    context.fill(Path(roundedRect: CGRect(x: 26 + eye, y: 35, width: 10, height: 14), cornerRadius: 5), with: .color(Theme.canvas))
                case .working:
                    context.fill(Path(roundedRect: CGRect(x: 21 + eye, y: 33, width: 20, height: 7), cornerRadius: 3.5), with: .color(Theme.canvas.opacity(0.8)))
                case .sleeping:
                    var lid = Path()
                    lid.move(to: CGPoint(x: 24 + eye, y: 33))
                    lid.addQuadCurve(to: CGPoint(x: 42 + eye, y: 33), control: CGPoint(x: 33 + eye, y: 41))
                    context.stroke(lid, with: .color(Color(hex: 0x0C0C0E).opacity(0.85)), style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                }
            }
        }
    }
}

/// Puts a companion on the top edge of a card: standing on it when its session waits for the user, half hidden behind
/// it while the session works. It slides from one to the other when the state changes.
struct CompanionOnEdge<Card: View>: View {
    let state: SessionState
    let color: Color
    var size: CGFloat = 56
    var inset: CGFloat = 16
    /// Lets the companion go from its card to its row in the list of sleeping sessions, and back.
    var match: (id: String, namespace: Namespace.ID)? = nil
    @ViewBuilder let card: Card

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        card
            // Behind the card, so the edge hides it by itself while it slides down.
            .background(alignment: .topLeading) {
                companion
                    .offset(x: inset, y: -CompanionView.visibleHeight(size, state))
                    // Without motion, one posture fades into the other instead of sliding.
                    .id(reduceMotion ? state : nil)
                    .transition(.opacity)
            }
            .padding(.top, CompanionView.visibleHeight(size, state))
    }

    @ViewBuilder
    private var companion: some View {
        let view = CompanionView(state: state, color: color, size: size)
        if let match {
            view.matchedGeometryEffect(id: match.id, in: match.namespace, properties: .position)
        } else {
            view
        }
    }
}
