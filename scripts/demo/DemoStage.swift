import AppKit
import SwiftUI

/// Puts Kōbō in the state of one screen, on the projects made by scripts/readme-demo.py. Only compiled in the KoboDemo
/// target. Driven by the environment: KOBO_HOME (the demo home), KOBO_CLAUDE (the stand-in for claude),
/// KOBO_DEMO_SCREEN (see `Screen`), KOBO_DEMO_SIZE (1440x900) and KOBO_DEMO_STILL (companions that don't breathe).
enum DemoStage {
    enum Screen: String {
        case toile
        case fiche
        case ficheSessions = "fiche-sessions"
        case ficheRegles = "fiche-regles"
        case ficheWorkflow = "fiche-workflow"
        case session
        case tableau
        case workflow
        case workflowEditeur = "workflow-editeur"
        case workflowVide = "workflow-vide"
        case compagnon
    }

    struct Setup: Decodable {
        let positions: [String: [Double]]
        let atlas: String
        let harbor: String
        let empty: String
        let session: String
        let isAsking: Bool
    }

    static let environment = ProcessInfo.processInfo.environment
    static let screen = environment["KOBO_DEMO_SCREEN"].flatMap(Screen.init(rawValue:)) ?? .toile
    static let standsStill = environment["KOBO_DEMO_STILL"] == "1"

    static let setup: Setup = {
        guard let data = try? Data(contentsOf: KoboPaths.home.appending(path: "demo.json")),
              let setup = try? JSONDecoder().decode(Setup.self, from: data) else {
            fatalError("KOBO_HOME must point to a folder made by scripts/readme-demo.py")
        }
        return setup
    }()

    /// The messages that make the stand-in for claude ask for permissions, by their names in scripts/demo/claude: one for
    /// « Cartes hors ligne », and after a « / » one for the first sleeping session of the same project.
    static let requests = (environment["KOBO_DEMO_ASK"] ?? "tests").components(separatedBy: " / ").map { "demo:ask " + $0 }

    /// Never the real claude: without a stand-in, sending a message fails.
    static let claudeExecutable = URL(fileURLWithPath: environment["KOBO_CLAUDE"] ?? "/usr/bin/false")

    static var size: CGSize {
        let parts = (environment["KOBO_DEMO_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
        if parts.count == 2 {
            return CGSize(width: parts[0], height: parts[1])
        }
        return screen == .session && setup.isAsking ? CGSize(width: 1000, height: 780) : CGSize(width: 1440, height: 900)
    }

    /// Starts from the same settings every time: groups where the mockup has them, zoom at 100 %.
    static func prepare() {
        let defaults = UserDefaults.standard
        defaults.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
        defaults.set(setup.positions, forKey: "toilePositions")
        defaults.set([0.0, 0.0, 1.0], forKey: "toileViewport")
        defaults.set([setup.session: ["effort": "high"]], forKey: "sessionRunSettings")
        defaults.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        // The windows stay in the background, not to disturb: draw them as if they were in front, and let the clicks
        // of KOBO_DEMO_DO do more than bring the app forward.
        for name in ["isActive", "_hasActiveAppearance", "_hasKeyAppearance", "hasKeyAppearance", "_hasMainAppearance", "hasMainAppearance", "_hasActiveControls"] {
            if let method = class_getInstanceMethod(name == "isActive" ? NSApplication.self : NSWindow.self, NSSelectorFromString(name)) {
                method_setImplementation(method, imp_implementationWithBlock({ _ in true } as @convention(block) (AnyObject) -> Bool))
            }
        }
        // Web pages are not drawn in a window covered by others: say it never is.
        if let method = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.occlusionState)) {
            method_setImplementation(method, imp_implementationWithBlock({ _ in
                NSWindow.OcclusionState.visible.rawValue
            } as @convention(block) (AnyObject) -> UInt))
        }
        // AppKit shrinks windows to what the Dock leaves: the pictures need the asked size.
        if let shrinking = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:))),
           let keeping = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.demoKeepFrameRect(_:to:))) {
            method_exchangeImplementations(shrinking, keeping)
        }
    }
}

extension NSWindow {
    @objc fileprivate func demoKeepFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect {
        frame
    }
}

/// Opens the asked screen once the demo sessions are read, sizes its window and prints its number for screencapture.
struct DemoDirector: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let store: SessionStore
    /// What to choose in the next menu a click opens.
    @State private var menuChoice: String?

    func body(content: Content) -> some View {
        content
            .task { await run() }
    }

    private func run() async {
        while !store.hasScanned {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let setup = DemoStage.setup
        guard let toile = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }) else {
            return
        }
        if DemoStage.screen == .toile || DemoStage.screen.rawValue.hasPrefix("fiche") {
            if let workflow = WorkflowDocument.read(in: setup.harbor) {
                store.startRun(of: workflow, request: "Fichiers en double", in: setup.harbor)
            }
            if DemoStage.environment["KOBO_DEMO_ASK"]?.isEmpty == false, let session = store.displayedSession(id: setup.session) {
                store.reply(DemoStage.requests[0], to: session)
                if DemoStage.requests.count > 1, let other = store.sessions(ofRepository: setup.atlas).first(where: { store.state(of: $0) == .sleeping }) {
                    store.reply(DemoStage.requests[1], to: other)
                }
            }
            await present(toile)
            store.requestedProjectTab = switch DemoStage.screen {
            case .ficheSessions: .sessions
            case .ficheRegles: .rules
            case .ficheWorkflow: .workflow
            default: .journal
            }
            if DemoStage.screen != .toile {
                store.requestedProject = setup.atlas
                try? await Task.sleep(for: .seconds(1))
            }
            await finish(toile)
            return
        }

        switch DemoStage.screen {
        case .session:
            if setup.isAsking, let session = store.displayedSession(id: setup.session) {
                store.reply(DemoStage.requests[0], to: session)
            }
            openWindow(value: setup.session)
        case .tableau:
            openWindow(value: BoardReference(sessionID: setup.session, folder: setup.atlas + "/.claude/worktrees/cartes-hors-ligne/maquettes"))
        case .workflow, .workflowEditeur:
            if DemoStage.screen == .workflow, let workflow = WorkflowDocument.read(in: setup.atlas) {
                store.startRun(of: workflow, request: "Partager une rando avec un lien", in: setup.atlas)
            }
            openWindow(value: WorkflowReference(repositoryPath: setup.atlas))
        case .workflowVide:
            openWindow(value: WorkflowReference(repositoryPath: setup.empty))
        case .compagnon:
            let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: DemoCompanionBoard().environment(store))
            window.makeKeyAndOrderFront(nil)
        default:
            return
        }
        var window: NSWindow?
        while window == nil {
            try? await Task.sleep(for: .milliseconds(50))
            window = NSApp.windows.first { $0 !== toile && $0.isVisible && $0.alphaValue > 0 }
        }
        toile.orderOut(nil)
        if let window {
            await present(window)
            await finish(window)
        }
    }

    private func present(_ window: NSWindow) async {
        let size = DemoStage.size
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        window.setFrame(CGRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height, width: size.width, height: size.height), display: true)
        window.makeKeyAndOrderFront(nil)
        // Long enough for the pictures of the screens and the springs to settle.
        try? await Task.sleep(for: .seconds(3))
    }

    /// Plays the asked steps, then tells which windows to photograph: the screen, and what the steps opened over it.
    private func finish(_ window: NSWindow) async {
        let before = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        // A menu waits for a choice: its titles are written down, then it is closed.
        let menus = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let opened = note.object as? NSMenu
            MainActor.assumeIsolated {
                guard let menu = opened else {
                    return
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    let titles = menu.items.map { item in
                        item.isSeparatorItem ? "-" : item.title + (item.state == .on ? " ✓" : "") + (item.isEnabled ? "" : " (inactif)")
                    }
                    menu.cancelTracking()
                    if let choice = menuChoice, let index = menu.items.firstIndex(where: { $0.title == choice }) {
                        // Once the menu is closed, as a real choice does.
                        try? await Task.sleep(for: .milliseconds(300))
                        menu.performActionForItem(at: index)
                    } else {
                        print("MENU", titles.joined(separator: " | "))
                    }
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(menus) }
        for step in (DemoStage.environment["KOBO_DEMO_DO"] ?? "").split(separator: ";") {
            let step = step.trimmingCharacters(in: .whitespaces)
            // « over … » plays the step in the sheet, the popover or the window opened by the ones before.
            if step.hasPrefix("over "), let over = NSApp.windows.last(where: { $0.isVisible && !before.contains($0.windowNumber) && $0.frame.width > 20 }) {
                await perform(String(step.dropFirst(5)), in: over)
            } else {
                await perform(step, in: window)
            }
        }
        for other in NSApp.windows where other.isVisible && !before.contains(other.windowNumber) && other.frame.width > 20 {
            print("OVER \(other.windowNumber) \(Int(other.frame.width))x\(Int(other.frame.height))")
        }
        print("WINDOW \(window.windowNumber) \(Int(window.frame.width))x\(Int(window.frame.height))")
        fflush(stdout)
    }

    /// One step of KOBO_DEMO_DO: « click x,y » or « doubleclick x,y 300 » (the second one 300 ms later), « click x,y Par état » to choose in the menu
    /// it opens, « menu x,y » for the titles of a context menu, « menu x,y Renommer… » to choose in it, « drag x,y x,y »,
    /// « key return », « hold return 2 » for two seconds, « bottom x,y » to scroll to the end, « type some words » or « wait 2 »; « over » before a step plays it in the last window opened.
    /// The events are put in the app's own queue: nothing goes through the system, the pointer doesn't move.
    private func perform(_ step: String, in window: NSWindow) async {
        let words = step.split(separator: " ", maxSplits: 1).map(String.init)
        guard let verb = words.first else {
            return
        }
        let detail = words.count > 1 ? words[1] : ""
        switch verb {
        case "wait":
            try? await Task.sleep(for: .seconds(Double(detail) ?? 1))
        case "click", "doubleclick":
            let parts = detail.split(separator: " ", maxSplits: 1)
            menuChoice = parts.count == 2 ? String(parts[1]) : nil
            let place = parts[0].split(separator: ",").compactMap { Double($0) }
            guard place.count == 2 else {
                return
            }
            let point = NSPoint(x: place[0], y: window.frame.height - place[1])
            for count in 1...(verb == "doubleclick" ? 2 : 1) {
                if count == 2, let pause = parts.last.flatMap({ Double($0) }) {
                    try? await Task.sleep(for: .milliseconds(pause))
                }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0
                    ) {
                        NSApp.postEvent(event, atStart: false)
                    }
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
        case "drag":
            let ends = detail.split(separator: " ").map { $0.split(separator: ",").compactMap { Double($0) } }
            guard ends.count == 2, ends.allSatisfy({ $0.count == 2 }) else {
                return
            }
            for step in 0...12 {
                let progress = min(Double(step) / 11, 1)
                let point = NSPoint(
                    x: ends[0][0] + (ends[1][0] - ends[0][0]) * progress,
                    y: window.frame.height - ends[0][1] - (ends[1][1] - ends[0][1]) * progress
                )
                if let event = NSEvent.mouseEvent(
                    with: step == 0 ? .leftMouseDown : step == 12 ? .leftMouseUp : .leftMouseDragged, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: step == 12 ? 0 : 1
                ) {
                    NSApp.postEvent(event, atStart: false)
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        case "type":
            for character in detail.map(String.init) {
                press(character, in: window)
                try? await Task.sleep(for: .milliseconds(20))
            }
        case "key":
            press(detail, in: window)
        case "hold":
            // As the keyboard does: a press, a moment, then repetitions until the key is released.
            let parts = detail.split(separator: " ").map(String.init)
            let seconds = parts.count == 2 ? Double(parts[1]) ?? 1 : 1
            press(parts[0], in: window, types: [.keyDown])
            try? await Task.sleep(for: .milliseconds(400))
            for _ in 0..<Int(max(seconds - 0.4, 0) / 0.08) {
                press(parts[0], in: window, types: [.keyDown], isRepeat: true)
                try? await Task.sleep(for: .milliseconds(80))
            }
            press(parts[0], in: window, types: [.keyUp])
        case "bottom":
            // The end of the text or list under a point.
            let place = detail.split(separator: ",").compactMap { Double($0) }
            let view = window.contentView?.superview?.hitTest(NSPoint(x: place[0], y: window.frame.height - place[1]))
            if let scroll = view as? NSScrollView ?? view?.enclosingScrollView, let content = scroll.documentView {
                content.scroll(NSPoint(x: 0, y: content.isFlipped ? content.frame.height : 0))
            }
        case "hit":
            // Which view a real click would reach: the title bar lies over the top of the content.
            let place = detail.split(separator: ",").compactMap { Double($0) }
            var view = window.contentView?.superview?.hitTest(NSPoint(x: place[0], y: window.frame.height - place[1]))
            var chain: [String] = []
            while let current = view {
                chain.append(String(describing: type(of: current)).prefix(60) + "\(current.frame.integral)")
                view = current.superview
            }
            print("HIT", detail, chain.prefix(4).joined(separator: " < "))
        case "menu":
            let parts = detail.split(separator: " ", maxSplits: 1)
            let place = parts[0].split(separator: ",").compactMap { Double($0) }
            let point = NSPoint(x: place[0], y: window.frame.height - place[1])
            guard let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ), let menu = window.contentView?.superview?.hitTest(point)?.menu(for: event) else {
                print("MENU aucun")
                return
            }
            if parts.count == 2, let index = menu.items.firstIndex(where: { $0.title == parts[1] }) {
                menu.performActionForItem(at: index)
            } else {
                print("MENU", menu.items.map { $0.isSeparatorItem ? "-" : $0.title }.joined(separator: " | "))
            }
        default:
            print("Étape inconnue :", step)
        }
        try? await Task.sleep(for: .seconds(Self.pace))
    }

    /// The time between two steps.
    private static let pace = DemoStage.environment["KOBO_DEMO_PACE"].flatMap(Double.init) ?? 0.7

    /// « return », « esc », « tab » or a character, through the app's queue like the clicks.
    private func press(_ name: String, in window: NSWindow, types: [NSEvent.EventType] = [.keyDown, .keyUp], isRepeat: Bool = false) {
        let keys: [String: (String, UInt16)] = ["return": ("\r", 36), "esc": ("\u{1B}", 53), "tab": ("\t", 48)]
        let (characters, code) = keys[name] ?? (name, 0)
        let window = window.attachedSheet ?? window
        for type in types {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code
            ) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }
}
