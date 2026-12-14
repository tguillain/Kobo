import Foundation

/// Mockups drawn by OpenAI's GPT models through Codex, the command-line agent shipped with the ChatGPT app:
/// Claude writes the brief, GPT writes one self-contained HTML file, Claude takes it from there.
/// Codex runs on the user's ChatGPT sign-in: no API key.
enum GPTDesigner {
    static let toolName = "ask_gpt_mockup"
    static let fullToolName = "mcp__kobo__ask_gpt_mockup"
    static let displayName = "GPT · maquette"
    private static let enabledKey = "gptMockups"

    /// Whether sessions get the tool: on by default, as long as Codex is there.
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var isAvailable: Bool {
        isEnabled && codexExecutable != nil
    }

    static let codexExecutable: URL? = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "\(home)/.local/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.npm-global/bin/codex",
        ]
        if let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: path)
        }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "command -v codex"]
        let output = Pipe()
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        guard (try? shell.run()) != nil else {
            return nil
        }
        shell.waitUntilExit()
        let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }()

    /// Added to the system prompt when the tool is there.
    static let instructions = """
        Pour dessiner ou refaire l'interface d'un écran (maquette, UI, UX, mise en page, style visuel), ne la dessine pas toi-même : \
        confie-la à GPT avec l'outil \(fullToolName). Rédige un brief précis : à quoi sert l'écran, son vrai contenu, les états à montrer, \
        les contraintes et le style existant du projet. Donne un chemin absolu dans le dossier maquettes/ du projet, et passe en contexte \
        les fichiers utiles (code de l'écran actuel, feuille de style). Quand GPT a fini, dis à l'utilisateur ce que propose la maquette \
        (elle s'affiche dans son aperçu) et demande-lui s'il veut l'intégrer, avant de toucher au vrai code. Pour retoucher une maquette, \
        rappelle l'outil sur le même fichier avec les changements voulus.
        """

    static var tool: [String: Any] { [
        "name": toolName,
        "description": "Fait dessiner par GPT (OpenAI, via Codex) une maquette d'écran : un seul fichier HTML autonome, écrit au chemin donné. Prend une à quelques minutes.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "brief": ["type": "string", "description": "Ce que GPT doit dessiner : but de l'écran, contenu réel, états, contraintes, style à suivre, ou retouches d'une maquette existante."],
                "file_path": ["type": "string", "description": "Chemin absolu du fichier HTML à écrire, de préférence dans le dossier maquettes/ du projet."],
                "context_files": [
                    "type": "array",
                    "items": ["type": "string"],
                    "description": "Chemins absolus de fichiers que GPT doit lire avant de dessiner (écran actuel, styles, captures).",
                ],
            ],
            "required": ["brief", "file_path"],
        ],
    ] }

    /// Runs Codex on the brief and says what came of it, for Claude.
    static func run(_ arguments: [String: Any]) -> (text: String, isError: Bool) {
        guard let codex = codexExecutable else {
            return ("Codex est introuvable : installe l'app ChatGPT ou le CLI codex, puis réessaie. Dessine la maquette toi-même en attendant.", true)
        }
        guard let brief = arguments["brief"] as? String, !brief.isEmpty,
              let path = arguments["file_path"] as? String, path.hasPrefix("/") else {
            return ("Il faut un brief et un chemin absolu file_path.", true)
        }
        let folder = FileManager.default.currentDirectoryPath
        let context = (arguments["context_files"] as? [String] ?? []).filter { !$0.isEmpty }
        let before = modificationDate(path)

        var prompt = """
            Tu es designer UI/UX senior. Dessine une maquette d'écran dans un seul fichier HTML autonome, au chemin \(path) \
            (crée le dossier si besoin ; s'il existe déjà, retouche-le). HTML et CSS dans le fichier, JavaScript seulement pour \
            montrer une interaction ; aucune ressource externe à part des polices système. Ne modifie aucun autre fichier.
            Vise un résultat soigné et crédible : hiérarchie claire, espacements réguliers, vrais textes en français, états utiles.
            """
        if !context.isEmpty {
            prompt += "\nLis d'abord ces fichiers pour le contexte : " + context.joined(separator: ", ") + "."
        }
        prompt += "\n\nBrief :\n" + brief + "\n\nQuand le fichier est écrit, résume en deux ou trois phrases tes choix de design."

        let lastMessage = FileManager.default.temporaryDirectory.appending(path: "kobo-gpt-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: lastMessage) }
        let process = Process()
        process.executableURL = codex
        process.currentDirectoryURL = URL(fileURLWithPath: folder)
        process.arguments = [
            "exec", "--sandbox", "workspace-write", "--skip-git-repo-check", "--ephemeral",
            "-C", folder, "-o", lastMessage.path, "-",
        ]
        let input = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return ("Codex n'a pas pu démarrer : \(error.localizedDescription)", true)
        }
        input.fileHandleForWriting.write(Data(prompt.utf8))
        try? input.fileHandleForWriting.close()
        let errorText = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let reply = (try? String(contentsOf: lastMessage, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let after = modificationDate(path), after != before else {
            let detail = String(decoding: errorText, as: UTF8.self).split(separator: "\n").suffix(4).joined(separator: "\n")
            return ("GPT n'a pas écrit \(path) (code \(process.terminationStatus)). \(reply)\n\(detail)", true)
        }
        return ("GPT a écrit la maquette dans \(path). Ses choix : \(reply.isEmpty ? "(pas de résumé)" : reply)", false)
    }

    private static func modificationDate(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
