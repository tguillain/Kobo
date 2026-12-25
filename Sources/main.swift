import Foundation

// Started by Claude Code as Kōbō's MCP server, the app answers on stdin/stdout instead of opening windows.
if CommandLine.arguments.contains(NextStepServer.argument) {
    NextStepServer.run()
} else {
    #if KOBO_DEMO
    DemoStage.prepare()
    #endif
    KoboApp.main()
}
