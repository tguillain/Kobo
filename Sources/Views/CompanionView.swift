import SwiftUI

/// The little creature that stands for a session; its face tells the session's state.
struct CompanionView: View {
    let state: SessionState
    let color: Color
    var size: CGFloat = 44

    @State private var isAnimating = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            UnevenRoundedRectangle(
                topLeadingRadius: size / 2,
                bottomLeadingRadius: size * 0.32,
                bottomTrailingRadius: size * 0.32,
                topTrailingRadius: size / 2,
                style: .continuous
            )
            .fill(state == .sleeping ? color.mix(with: .black, by: 0.35) : color)
            .frame(width: size, height: size * 0.86)
            .overlay { eyes }
            .scaleEffect(
                x: isAnimating && state != .sleeping ? 1.04 : 1,
                y: isAnimating && state != .sleeping ? 0.96 : 1,
                anchor: .bottom
            )
            .offset(y: state == .waiting && isAnimating ? -size * 0.08 : 0)

            if state == .sleeping {
                Text("z")
                    .font(Theme.rounded(size * 0.26, weight: .heavy))
                    .foregroundStyle(Theme.secondaryText)
                    .offset(x: size * 0.18 + (isAnimating ? 3 : 0), y: -size * 0.2 - (isAnimating ? 5 : 0))
                    .opacity(isAnimating ? 0.2 : 1)
            }
        }
        .frame(width: size, height: size * 0.86)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(.easeInOut(duration: animationDuration).repeatForever(autoreverses: true)) {
                isAnimating = true
            }
        }
    }

    private var animationDuration: Double {
        switch state {
        case .waiting: 0.7
        case .working: 1.3
        case .sleeping: 1.6
        }
    }

    @ViewBuilder
    private var eyes: some View {
        HStack(spacing: size * 0.2) {
            eye
            eye
        }
    }

    @ViewBuilder
    private var eye: some View {
        switch state {
        case .waiting:
            Capsule()
                .fill(.white)
                .frame(width: size * 0.17, height: size * 0.27)
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(.black)
                        .frame(width: size * 0.09, height: size * 0.11)
                        .padding(.top, size * 0.03)
                }
        case .working:
            Capsule()
                .fill(.black.opacity(0.75))
                .frame(width: size * 0.2, height: size * 0.06)
        case .sleeping:
            SleepyEye()
                .stroke(.black.opacity(0.8), style: StrokeStyle(lineWidth: size * 0.05, lineCap: .round))
                .frame(width: size * 0.18, height: size * 0.08)
        }
    }
}

private struct SleepyEye: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.maxY * 1.6))
        return path
    }
}
