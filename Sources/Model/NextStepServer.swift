import Foundation

/// A tiny MCP server, run by Claude Code inside Kōbō's own binary, offering one tool:
/// `propose_next_step`, the box shown at the end of a turn. Kōbō reads the box from the session file,
/// so the tool only has to exist and say it was shown.
enum NextStepServer {
    static let argument = "--kobo-next-step-server"
    static let toolName = "propose_next_step"
    static let fullToolName = "mcp__kobo__propose_next_step"

    /// Workflow tools: Claude's verdict on a check (allowed without asking), and the validation the user gives,
    /// left out of the allowed tools so it comes as a permission request, in the session window and in Island.
    static let checkToolName = "report_check"
    static let fullCheckToolName = "mcp__kobo__report_check"
    static let validationToolName = "request_validation"
    static let fullValidationToolName = "mcp__kobo__request_validation"

    /// The `--mcp-config` value pointing Claude Code at this binary.
    static var mcpConfig: String {
        let config: [String: Any] = [
            "mcpServers": [
                "kobo": ["type": "stdio", "command": Bundle.main.executablePath ?? CommandLine.arguments[0], "args": [argument]],
            ],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: config)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Added to the system prompt of every session Kōbō runs, so Claude knows when to use the tool.
    static let instructions = """
        Tu tournes dans Kōbō, une app Mac qui montre la conversation à l'utilisateur. Il suit ton travail par une boîte « prochaine étape » \
        en bas de la fenêtre. À la fin de chaque tour où tu as modifié des fichiers, lancé des commandes ou fini un travail en plusieurs étapes, \
        appelle l'outil \(fullToolName) juste avant ton message final, une seule fois par tour. Ne l'appelle pas pour une simple réponse ou une conversation. \
        recap : deux ou trois phrases courtes, à l'utilisateur, sur ce qui est maintenant vrai et ce qui reste non fait ou non vérifié. \
        question : seulement si une décision ou une action revient à l'utilisateur, la décision seule en une phrase de moins de 100 caractères ; \
        ne la repose pas dans ton message final. choices : une ou deux réponses de un à trois mots que l'utilisateur pourrait te renvoyer telles quelles, \
        ta recommandation en premier ; vide s'il n'y a pas de question. Écris dans la langue de l'utilisateur.
        """

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = message["id"] else {
                continue
            }
            let method = message["method"] as? String ?? ""
            let params = message["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                reply(id, result: [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": "kobo", "version": "1.0"],
                ])
            case "tools/list":
                reply(id, result: ["tools": [tool, checkTool, validationTool, GPTDesigner.tool]])
            case "tools/call":
                if params["name"] as? String == GPTDesigner.toolName {
                    let outcome = GPTDesigner.run(params["arguments"] as? [String: Any] ?? [:])
                    reply(id, result: ["content": [["type": "text", "text": outcome.text]], "isError": outcome.isError])
                    continue
                }
                let text: String
                switch params["name"] as? String {
                case toolName: text = "La boîte est affichée à l'utilisateur dans Kōbō."
                case checkToolName: text = "Verdict transmis à Kōbō."
                case validationToolName: text = "L'utilisateur a validé."
                default:
                    fail(id, code: -32602, message: "Outil inconnu")
                    continue
                }
                reply(id, result: ["content": [["type": "text", "text": text]]])
            case "ping":
                reply(id, result: [String: Any]())
            default:
                fail(id, code: -32601, message: "Méthode inconnue : \(method)")
            }
        }
    }

    private static var tool: [String: Any] { [
        "name": toolName,
        "description": "Affiche à l'utilisateur, en bas de la fenêtre Kōbō, ce qui est maintenant vrai et la décision qui lui revient, avec des réponses en un clic.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "recap": ["type": "string", "description": "Deux ou trois phrases : ce qui est maintenant vrai, ce qui n'est pas fait ou pas vérifié."],
                "question": ["type": "string", "description": "La seule décision qui revient à l'utilisateur, en moins de 100 caractères. À omettre s'il n'y en a pas."],
                "choices": [
                    "type": "array",
                    "items": ["type": "string"],
                    "maxItems": 2,
                    "description": "Une ou deux réponses de un à trois mots que l'utilisateur peut renvoyer telles quelles, la recommandée en premier.",
                ],
            ],
            "required": ["recap"],
        ],
    ] }

    private static var checkTool: [String: Any] { [
        "name": checkToolName,
        "description": "Donne à Kōbō le verdict d'une étape de contrôle d'un workflow : réussie ou non, avec un résumé.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "passed": ["type": "boolean", "description": "true si le contrôle est réussi."],
                "summary": ["type": "string", "description": "Une ou deux phrases : ce qui a été vérifié et, en cas d'échec, ce qui ne va pas."],
            ],
            "required": ["passed", "summary"],
        ],
    ] }

    private static var validationTool: [String: Any] { [
        "name": validationToolName,
        "description": "Demande à l'utilisateur de valider une étape d'un workflow Kōbō. Il répond depuis Kōbō ou Island ; un refus arrête le workflow.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "summary": ["type": "string", "description": "Ce que l'utilisateur valide, en quelques phrases."],
            ],
            "required": ["summary"],
        ],
    ] }

    private static func reply(_ id: Any, result: [String: Any]) {
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func fail(_ id: Any, code: Int, message: String) {
        write(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private static func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            return
        }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}
