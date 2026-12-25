import Foundation
import Observation

/// The colours a project can wear. They are the only colours of the interface, with the yellow of the notes:
/// a colour always means a project or its companions.
enum ProjectColor: String, CaseIterable, Identifiable {
    // In the order of Kōbō's first palette, hue for hue, so a project keeps the colour it was known by.
    case violet
    case teal
    case orange
    case ochre
    case blue
    case pink
    case green

    var id: String { rawValue }

    var hex: UInt32 {
        switch self {
        case .violet: 0x6563F0
        case .teal: 0x0F9478
        case .orange: 0xE55F3A
        case .ochre: 0xC07A00
        case .blue: 0x2E86F0
        case .pink: 0xE0517E
        case .green: 0x4E9A2E
        }
    }

    var title: String {
        switch self {
        case .violet: "Violet"
        case .teal: "Turquoise"
        case .orange: "Orange"
        case .ochre: "Ocre"
        case .blue: "Bleu"
        case .pink: "Rose"
        case .green: "Vert"
        }
    }

    /// The colour a project gets from its name, always the same.
    static func automatic(for projectName: String) -> ProjectColor {
        allCases[Int(StableHash.of(projectName) % UInt32(allCases.count))]
    }
}

/// The white drawing on a project's tile, one of the SF Symbols below.
struct ProjectGlyph: Identifiable, Hashable {
    let symbol: String
    /// What the drawing shows, for VoiceOver and the tooltip of the picker.
    let title: String

    var id: String { symbol }

    /// The glyph a project gets from its name, always the same. Only add to the end of `all`:
    /// moving an entry would change the glyph of projects that never chose theirs.
    static func automatic(for projectName: String) -> ProjectGlyph {
        // Salted, so two projects that share a colour don't share a glyph as well.
        all[Int(StableHash.of("glyph." + projectName) % UInt32(automaticCount))]
    }

    static func named(_ symbol: String) -> ProjectGlyph? {
        all.first { $0.symbol == symbol }
    }

    /// How many glyphs the automatic choice draws from: the list as it was when it was first shipped.
    private static let automaticCount = 42

    static let all: [ProjectGlyph] = [
        ProjectGlyph(symbol: "mountain.2", title: "Montagnes"),
        ProjectGlyph(symbol: "stopwatch", title: "Chronomètre"),
        ProjectGlyph(symbol: "photo", title: "Photo"),
        ProjectGlyph(symbol: "square.and.arrow.down", title: "Téléchargement"),
        ProjectGlyph(symbol: "waveform", title: "Son"),
        ProjectGlyph(symbol: "key", title: "Clé"),
        ProjectGlyph(symbol: "leaf", title: "Feuille"),
        ProjectGlyph(symbol: "map", title: "Carte"),
        ProjectGlyph(symbol: "book", title: "Livre"),
        ProjectGlyph(symbol: "terminal", title: "Terminal"),
        ProjectGlyph(symbol: "globe", title: "Globe"),
        ProjectGlyph(symbol: "gamecontroller", title: "Manette"),
        ProjectGlyph(symbol: "music.note", title: "Musique"),
        ProjectGlyph(symbol: "film", title: "Film"),
        ProjectGlyph(symbol: "tv", title: "Écran"),
        ProjectGlyph(symbol: "camera", title: "Appareil photo"),
        ProjectGlyph(symbol: "paintbrush", title: "Pinceau"),
        ProjectGlyph(symbol: "hammer", title: "Marteau"),
        ProjectGlyph(symbol: "cart", title: "Panier"),
        ProjectGlyph(symbol: "creditcard", title: "Carte bancaire"),
        ProjectGlyph(symbol: "chart.bar", title: "Graphique"),
        ProjectGlyph(symbol: "calendar", title: "Calendrier"),
        ProjectGlyph(symbol: "envelope", title: "Enveloppe"),
        ProjectGlyph(symbol: "bubble.left", title: "Bulle"),
        ProjectGlyph(symbol: "bell", title: "Cloche"),
        ProjectGlyph(symbol: "cloud", title: "Nuage"),
        ProjectGlyph(symbol: "server.rack", title: "Serveur"),
        ProjectGlyph(symbol: "cpu", title: "Puce"),
        ProjectGlyph(symbol: "lock", title: "Cadenas"),
        ProjectGlyph(symbol: "house", title: "Maison"),
        ProjectGlyph(symbol: "car", title: "Voiture"),
        ProjectGlyph(symbol: "airplane", title: "Avion"),
        ProjectGlyph(symbol: "sailboat", title: "Voilier"),
        ProjectGlyph(symbol: "heart", title: "Cœur"),
        ProjectGlyph(symbol: "star", title: "Étoile"),
        ProjectGlyph(symbol: "flame", title: "Flamme"),
        ProjectGlyph(symbol: "sun.max", title: "Soleil"),
        ProjectGlyph(symbol: "moon", title: "Lune"),
        ProjectGlyph(symbol: "pawprint", title: "Patte"),
        ProjectGlyph(symbol: "cup.and.saucer", title: "Tasse"),
        ProjectGlyph(symbol: "shippingbox", title: "Colis"),
        ProjectGlyph(symbol: "puzzlepiece", title: "Puzzle"),
    ]
}

/// What the user chose for a project's tile; what is nil follows the project's name.
struct ProjectLook: Codable, Hashable {
    var color: String?
    var glyph: String?

    var isAutomatic: Bool {
        color == nil && glyph == nil
    }
}

/// A hash that gives the same number at every launch, unlike Swift's own.
enum StableHash {
    static func of(_ text: String) -> UInt32 {
        text.unicodeScalars.reduce(5381) { ($0 &* 33) &+ $1.value }
    }
}

/// How each project looks on its tile, kept in the app's support folder with the ideas.
@Observable
@MainActor
final class ProjectLooks {
    private(set) var looks: [String: ProjectLook] = [:]

    @ObservationIgnored private let fileURL = KoboPaths.appSupport.appending(path: "project-looks.json")

    init() {
        if let data = try? Data(contentsOf: fileURL) {
            looks = (try? JSONDecoder().decode([String: ProjectLook].self, from: data)) ?? [:]
        }
    }

    func color(of path: String) -> ProjectColor {
        looks[path]?.color.flatMap(ProjectColor.init(rawValue:)) ?? .automatic(for: Self.name(of: path))
    }

    func glyph(of path: String) -> ProjectGlyph {
        looks[path]?.glyph.flatMap(ProjectGlyph.named) ?? .automatic(for: Self.name(of: path))
    }

    func hasChosen(_ path: String) -> Bool {
        looks[path] != nil
    }

    func setColor(_ color: ProjectColor, of path: String) {
        change(path) { $0.color = color.rawValue }
    }

    func setGlyph(_ glyph: ProjectGlyph, of path: String) {
        change(path) { $0.glyph = glyph.symbol }
    }

    /// Back to the look the project's name gives.
    func reset(_ path: String) {
        change(path) { $0 = ProjectLook() }
    }

    private func change(_ path: String, _ change: (inout ProjectLook) -> Void) {
        var look = looks[path] ?? ProjectLook()
        change(&look)
        looks[path] = look.isAutomatic ? nil : look
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(looks) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private static func name(of path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}
