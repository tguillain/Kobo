import SwiftUI

enum Theme {
    static let canvas = Color(hex: 0x121214)
    static let dot = Color(hex: 0x2A2A2E)
    static let card = Color(hex: 0x1C1C1F)
    static let raised = Color(hex: 0x232326)
    /// Bars and controls floating over the canvas.
    static let floating = Color(hex: 0x1D1D20)
    static let secondaryText = Color(hex: 0x9A9A9E)

    static func rounded(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

/// Each project gets a stable colour from its name, used by its icon, its companions and its accents.
struct ProjectStyle {
    let color: Color
    let glyphColor: Color

    private static let palette: [(color: UInt32, glyph: UInt32)] = [
        (0x6E6CF6, 0xFFFFFF),
        (0x3CC8A0, 0x0E2A22),
        (0xFF7A59, 0x2E130B),
        (0xF5B83D, 0x2E2208),
        (0x4DA3FF, 0x07203A),
        (0xFF8FB1, 0x3A0F1D),
        (0x9BD35A, 0x1C2C08),
    ]

    init(projectName: String) {
        var hash: UInt32 = 5381
        for scalar in projectName.unicodeScalars {
            hash = (hash &* 33) &+ scalar.value
        }
        let entry = Self.palette[Int(hash % UInt32(Self.palette.count))]
        color = Color(hex: entry.color)
        glyphColor = Color(hex: entry.glyph)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

struct DotGrid: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 22
            var path = Path()
            var y: CGFloat = spacing / 2
            while y < size.height {
                var x: CGFloat = spacing / 2
                while x < size.width {
                    path.addEllipse(in: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4))
                    x += spacing
                }
                y += spacing
            }
            context.fill(path, with: .color(Theme.dot))
        }
        .background(Theme.canvas)
    }
}

struct ProjectTile: View {
    let name: String
    var size: CGFloat = 36

    var body: some View {
        let style = ProjectStyle(projectName: name)
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(style.color)
            .frame(width: size, height: size)
            .overlay {
                Text(name.prefix(1).uppercased())
                    .font(Theme.rounded(size * 0.5, weight: .heavy))
                    .foregroundStyle(style.glyphColor)
            }
            .accessibilityHidden(true)
    }
}

/// Lays children out in rows, wrapping when the width runs out.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
