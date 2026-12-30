import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: ShelfController?

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--lens-claude-status" {
            ClaudeConnection().receive(FileHandle.standardInput.readDataToEndOfFile(),
                                       forward: CommandLine.arguments.contains("--forward"))
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = ShelfController()
        controller?.updateScreen()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        controller?.updateScreen()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller?.openShelf()
        return true
    }
}
