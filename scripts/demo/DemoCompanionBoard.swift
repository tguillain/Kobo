import SwiftUI

/// The companion's postures, sizes and colours side by side, drawn with the app's own views.
struct DemoCompanionBoard: View {
    private let blue = ProjectColor.blue.color

    var body: some View {
        ZStack(alignment: .topLeading) {
            Theme.canvas
            text("Le compagnon dit l'état", 34, 41, .bold).tracking(-0.68).offset(x: 72, y: 56)

            posture(.waiting, "T'attend", "Debout sur le bord, il te regarde.", Theme.raised).offset(x: 72, y: 300 - CompanionView.visibleHeight(160, .waiting))
            posture(.working, "Travaille", "Penché derrière le bord, il se concentre.", Theme.quietCard).offset(x: 524, y: 300 - CompanionView.visibleHeight(160, .working))
            HStack(spacing: 24) {
                CompanionView(state: .sleeping, color: blue, size: 160)
                words("Fait sa sieste", "Couché dans la carte.")
            }
            .padding(.leading, 32)
            .frame(width: 392, height: 152, alignment: .leading)
            .background(Theme.sheet, in: .rect(cornerRadius: 26, style: .continuous))
            .offset(x: 976, y: 300)

            heading("Tailles").offset(x: 72, y: 508)
            sizes(.waiting).offset(x: 72, y: 548)
            sizes(.working).offset(x: 208, y: 548)
            sizes(.sleeping).offset(x: 344, y: 548)

            heading("Hors champ").offset(x: 524, y: 508)
            HStack(spacing: 10) {
                Icon(Icon.spark, size: 14).frame(width: 18)
                Text("Un clic recentre la toile sur lui.").typography(13, 16)
            }
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 16)
            .frame(width: 392, height: 44, alignment: .leading)
            .glassBar(in: .capsule)
            .background(alignment: .topTrailing) {
                CompanionView(state: .waiting, color: ProjectColor.pink.color, size: 36).offset(x: -20, y: -30)
            }
            .offset(x: 524, y: 608)

            heading("Dans un workflow").offset(x: 976, y: 508)
            WorkflowBlockCard(block: WorkflowBlock(kind: .claude, title: "Planifier", detail: "Sans coder"), mark: nil, isSelected: false, runState: .done)
                .offset(x: 976, y: 608)
            arrow.offset(x: 1144, y: 636)
            CompanionOnEdge(state: .waiting, color: blue) {
                WorkflowBlockCard(block: WorkflowBlock(kind: .human, title: "Valider le plan", detail: ""), mark: nil, isSelected: false, runState: .needsYou)
            }
            .offset(x: 1200, y: 608 - CompanionView.visibleHeight(56, .waiting))

            heading("Une couleur par projet").offset(x: 72, y: 708)
            ForEach(Array(tiles.enumerated()), id: \.offset) { index, tile in
                HStack(alignment: .bottom, spacing: 16) {
                    GlyphTile(glyph: ProjectGlyph.named(tile.0)!, color: tile.1, size: 72)
                    CompanionView(state: .waiting, color: tile.1.color)
                }
                .offset(x: 72 + CGFloat(index) * 188, y: 752)
            }
        }
        .foregroundStyle(Theme.text)
        .frame(width: 1440, height: 900, alignment: .topLeading)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .environment(\.companionsStandStill, true)
    }

    private let tiles: [(String, ProjectColor)] = [
        ("mountain.2", .blue), ("stopwatch", .green), ("photo", .orange), ("square.and.arrow.down", .violet),
        ("waveform", .pink), ("key", .teal), ("leaf", .ochre),
    ]

    private func text(_ text: String, _ size: CGFloat, _ height: CGFloat, _ weight: Font.Weight) -> Text {
        Text(text).font(.system(size: size, weight: weight))
    }

    private func heading(_ title: String) -> some View {
        Text(title).typography(15, 20, .semibold)
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).typography(22, 28, .bold)
            Text(detail).typography(14, 20).foregroundStyle(Theme.secondaryText)
        }
    }

    private func posture(_ state: SessionState, _ title: String, _ detail: String, _ fill: Color) -> some View {
        CompanionOnEdge(state: state, color: blue, size: 160, inset: 32) {
            words(title, detail)
                .padding(.leading, 32)
                .padding(.top, 44)
                .frame(width: 392, height: 152, alignment: .topLeading)
                .background(fill, in: .rect(cornerRadius: 26, style: .continuous))
        }
    }

    private var arrow: some View {
        ZStack {
            Path { $0.addLines([CGPoint(x: 0, y: 4), CGPoint(x: 48, y: 4)]) }
                .stroke(Color(hex: 0x9A9AA0), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            Path { $0.addLines([CGPoint(x: 47, y: 0), CGPoint(x: 55, y: 4), CGPoint(x: 47, y: 8)]) }
                .fill(Color(hex: 0x9A9AA0))
        }
        .frame(width: 55, height: 8)
    }

    private func sizes(_ state: SessionState) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            ForEach([56, 28] as [CGFloat], id: \.self) { size in
                CompanionView(state: state, color: blue, size: size)
                    .frame(height: state == .working ? size / 2 : nil, alignment: .top)
                    .clipped()
            }
        }
        .frame(width: 100, height: 60, alignment: .bottomLeading)
        .overlay(alignment: .bottom) { Theme.raised.frame(height: 2).offset(y: 2) }
    }
}
