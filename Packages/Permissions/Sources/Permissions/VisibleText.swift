/// Text that cannot show something else than it holds. Control, bidirectional, zero-width and
/// other unprinted characters are written as ⟨U+XXXX⟩, which also lays ANSI sequences bare.
enum VisibleText {
    /// Flags of England, Scotland and Wales: the only tag sequences with a picture of their own.
    private static let flagTags: Set<String> = ["gbeng", "gbsct", "gbwls"]

    enum Context {
        /// A command, a path or any argument: whatever is not a plain space is shown, joiners of
        /// a word included, since the word looks the same without them.
        case command
        /// What goes into a file, where non-breaking and ideographic spaces are ordinary text.
        case fileContent
        /// A tool, argument or project name, drawn as part of the interface: it stays on one line.
        case name
    }

    /// Blanks that French and East Asian text is written with.
    private static let textSpaces: Set<UInt32> = [0x00A0, 0x202F, 0x3000]
    /// A Braille pattern with no dot: it draws nothing, yet is no separator to a shell.
    private static let emptyBraille: UInt32 = 0x2800

    static func escaping(_ text: String, as context: Context = .command) -> String {
        let all = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var start = 0
        for character in text {
            let scalars = Array(character.unicodeScalars)
            for (index, scalar) in scalars.enumerated() {
                if isUnprinted(scalar, in: context),
                   !belongsToEmoji(at: index, in: scalars),
                   context == .command || !belongsToWriting(at: start + index, in: all) {
                    result.append(contentsOf: "⟨U+\(code(scalar))⟩".unicodeScalars)
                } else {
                    result.append(scalar)
                }
            }
            start += scalars.count
        }
        return String(result)
    }

    private static func code(_ scalar: Unicode.Scalar) -> String {
        let digits = String(scalar.value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    private static func isUnprinted(_ scalar: Unicode.Scalar, in context: Context) -> Bool {
        if scalar == " " {
            return false
        }
        if scalar == "\n" || scalar == "\t" {
            return context == .name
        }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator:
            return true
        case .spaceSeparator:
            return context != .fileContent || !textSpaces.contains(scalar.value)
        default:
            return scalar.value == emptyBraille || scalar.properties.isDefaultIgnorableCodePoint
        }
    }

    /// Joiners between two letters of a script that is written with them, and the variant of an
    /// ideograph, are part of the word. Anywhere else they are hidden characters.
    private static func belongsToWriting(at index: Int, in scalars: [Unicode.Scalar]) -> Bool {
        guard index > 0 else {
            return false
        }
        switch scalars[index].value {
        case 0x200C, 0x200D:
            guard index + 1 < scalars.count, let script = joiningScript(scalars[index - 1]) else {
                return false
            }
            return joiningScript(scalars[index + 1]) == script
        case 0xFE00...0xFE0F, 0xE0100...0xE01EF:
            return scalars[index - 1].properties.isIdeographic
        default:
            return false
        }
    }

    /// The script of a letter or vowel sign, for those that use joiners: Arabic (Persian, Urdu)
    /// and each of the Indic blocks, Sinhala included.
    private static func joiningScript(_ scalar: Unicode.Scalar) -> UInt32? {
        switch scalar.properties.generalCategory {
        case .otherLetter, .modifierLetter, .nonspacingMark, .spacingMark:
            break
        default:
            return nil
        }
        switch scalar.value {
        case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFC:
            return 0x0600
        case 0x0900...0x0DFF:
            return scalar.value & ~0x7F
        default:
            return nil
        }
    }

    /// Joiners, variation selectors and flag tags are part of an emoji only where they make one.
    private static func belongsToEmoji(at index: Int, in scalars: [Unicode.Scalar]) -> Bool {
        let scalar = scalars[index]
        switch scalar.value {
        case 0x200D:
            return index > 0 && index + 1 < scalars.count
                && scalars[..<index].contains(where: isPictograph) && isPictograph(scalars[index + 1])
        case 0xFE0E, 0xFE0F:
            guard index > 0 else {
                return false
            }
            let base = scalars[index - 1]
            let isKeycap = index + 1 < scalars.count && scalars[index + 1].value == 0x20E3
            return isKeycap || isPictograph(base) || base == "©" || base == "®"
        case 0xE0020...0xE007F:
            guard scalars.first?.value == 0x1F3F4, scalars.last?.value == 0xE007F else {
                return false
            }
            let tags = scalars.dropFirst().dropLast().compactMap { Unicode.Scalar($0.value &- 0xE0000) }
            return flagTags.contains(String(String.UnicodeScalarView(tags)))
        default:
            return false
        }
    }

    private static func isPictograph(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value > 0x2000 && scalar.properties.isEmoji
    }
}
