import SwiftUI

/// An SF Symbol, or one of the two outlines SF Symbols lacks, drawn with the same weight.
struct Icon: View {
    /// A sticky note, its corner folded; the system's « note » is a pad seen from the front.
    nonisolated static let note = "kobo.note"
    /// The local AI: a four-pointed star in outline; the system's « sparkle » is filled.
    nonisolated static let spark = "kobo.spark"

    let name: String
    var size: CGFloat = 15

    init(_ name: String, size: CGFloat = 15) {
        self.name = name
        self.size = size
    }

    var body: some View {
        switch name {
        case Self.note: outline(NoteShape(), side: 0.92)
        case Self.spark: outline(SparkShape(), side: 1.06)
        default: Image(systemName: name).font(.system(size: size))
        }
    }

    private func outline(_ shape: some Shape, side: CGFloat) -> some View {
        shape
            .stroke(style: StrokeStyle(lineWidth: size * 0.093, lineCap: .round, lineJoin: .round))
            .frame(width: size * side, height: size * side)
            .accessibilityHidden(true)
    }
}

private struct NoteShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.width * 0.16
        let fold = rect.width * 0.38
        let crease = CGPoint(x: rect.maxX - fold, y: rect.maxY - fold)
        var path = Path()
        path.move(to: CGPoint(x: crease.x, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: radius)
        path.addLine(to: CGPoint(x: rect.maxX, y: crease.y))
        path.closeSubpath()
        path.addLine(to: CGPoint(x: crease.x, y: crease.y + radius * 0.6))
        path.addArc(tangent1End: crease, tangent2End: CGPoint(x: rect.maxX, y: crease.y), radius: radius * 0.6)
        path.addLine(to: CGPoint(x: rect.maxX, y: crease.y))
        return path
    }
}

private struct SparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // Each point is joined to the next by a curve that leaves along the first arm and arrives along the second.
        let along = rect.width / 2 * 0.41
        let aside = rect.width / 2 * 0.106
        let points = [
            CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
            CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY),
        ]
        func control(from point: CGPoint, towards next: CGPoint) -> CGPoint {
            let arm = CGPoint(x: (point.x - center.x) / (rect.width / 2), y: (point.y - center.y) / (rect.height / 2))
            let side = CGPoint(x: (next.x - center.x) / (rect.width / 2), y: (next.y - center.y) / (rect.height / 2))
            return CGPoint(x: center.x + arm.x * along + side.x * aside, y: center.y + arm.y * along + side.y * aside)
        }
        var path = Path()
        path.move(to: points[0])
        for index in points.indices {
            let point = points[index]
            let next = points[(index + 1) % points.count]
            path.addCurve(to: next, control1: control(from: point, towards: next), control2: control(from: next, towards: point))
        }
        path.closeSubpath()
        return path
    }
}
