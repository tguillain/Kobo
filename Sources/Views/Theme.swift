import SwiftUI

/// Graphite greys for the interface. Colour is left to the projects and their companions (`ProjectColor`),
/// and to the yellow of the notes.
enum Theme {
    static let canvas = Color(hex: 0x141416)
    static let dot = Color(hex: 0x303035)
    /// The background of a session's window.
    static let window = Color(hex: 0x1A1A1C)
    /// Panels laid over the canvas, lists and inspectors.
    static let sheet = Color(hex: 0x1C1C1E)
    /// A card that needs nothing: a session at work.
    static let quietCard = Color(hex: 0x212124)
    /// A block of a workflow.
    static let block = Color(hex: 0x1F1F22)
    /// What waits for the user, and what the user says.
    static let raised = Color(hex: 0x2C2C30)
    static let code = Color(hex: 0x161618)

    static let text = Color(hex: 0xF2F2F4)
    static let bodyText = Color(hex: 0xD6D6DB)
    static let secondaryText = Color(hex: 0xA6A6AC)
    static let faintLine = Color(hex: 0x707077)
    /// The key that does the same as a button, beside its name: on a grey button, on the light one.
    static let keyOnDark = Color(hex: 0xBEBEC4)
    static let keyOnLight = Color(hex: 0x56565C)
    /// Grey words on a lighter ground than the cards: what a field asks for, a note in a popover.
    static let prompt = Color(hex: 0xB4B4BA)

    /// Fills of the controls drawn on a panel, from the quietest to the most present.
    static let control = Color.white.opacity(0.10)
    static let selected = Color.white.opacity(0.18)
    static let separator = Color.white.opacity(0.08)
    static let ring = Color.white.opacity(0.06)
    /// Laid over the glass of the bars: dense enough for their grey words above a yellow note, and as light as the
    /// mockup's bars above the canvas.
    static let bar = Color(hex: 0x2A2A2E).opacity(0.92)

    /// The sticky notes, the only objects of the canvas with a colour of their own.
    static let note = Color(hex: 0xF7E27A)
    static let noteInk = Color(hex: 0x2B2405)
    static let noteAction = Color(hex: 0x5C4E12)

    static let cardRadius: CGFloat = 20
    static let listRadius: CGFloat = 16
    static let panelRadius: CGFloat = 26
    /// Height of the buttons in toolbars and panels, and of the smaller ones inside cards.
    static let buttonHeight: CGFloat = 36
    static let smallButtonHeight: CGFloat = 30

    /// Things that open, close or change posture.
    static let motion = Animation.spring(duration: 0.4, bounce: 0.18)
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

extension ProjectColor {
    var color: Color { Color(hex: hex) }
}

extension View {
    /// A text size with its line height, the words in the middle of the line.
    func typography(_ size: CGFloat, _ lineHeight: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        // An exact line height leaves all the extra room under the words: bring half of it above them.
        let ascent = (size * 0.967).rounded()
        let descent = (size * 0.211).rounded()
        let shift = ((lineHeight - ascent - descent) / 2).rounded(.down) + ascent - size
        return font(.system(size: size, weight: weight, design: design))
            .lineHeight(.exact(points: lineHeight))
            .padding(.top, shift)
            .padding(.bottom, -shift)
    }

    /// The hairline around a panel laid over the canvas.
    func panelRing(_ radius: CGFloat) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.ring, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

struct DotGrid: View {
    var body: some View {
        SurfaceDots(offset: .zero, scale: 1)
    }
}

/// A project's icon: a white drawing on the project's colour, the same everywhere the project appears.
struct ProjectTile: View {
    @Environment(SessionStore.self) private var store
    let path: String
    var size: CGFloat = 44

    var body: some View {
        GlyphTile(glyph: store.looks.glyph(of: path), color: store.looks.color(of: path), size: size)
            .accessibilityHidden(true)
    }
}

struct GlyphTile: View {
    let glyph: ProjectGlyph
    let color: ProjectColor
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * Self.radiusRatio(for: size), style: .continuous)
            .fill(color.color)
            .frame(width: size, height: size)
            .overlay {
                // Drawn into a common square: SF Symbols of one point size are not all as large.
                Image(systemName: glyph.symbol)
                    .resizable()
                    .fontWeight(size > 60 ? .medium : .semibold)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.52, height: size * 0.46)
                    .foregroundStyle(.white)
            }
    }

    /// 12 at 44 points, 40 at 168: larger tiles are a little less round.
    private static func radiusRatio(for size: CGFloat) -> CGFloat {
        size > 100 ? 0.238 : 0.273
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
