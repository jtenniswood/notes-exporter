import AppKit
import SwiftUI

@main
@MainActor
final class NotesExporterApp: NSObject, NSApplicationDelegate {
    private let model = ExportModel()
    private var window: NSWindow?

    static func main() {
        let app = NSApplication.shared
        let delegate = NotesExporterApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Notes Exporter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApplication.shared.mainMenu = menu

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Notes Exporter"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        let content = NSHostingView(rootView: ExportView(model: model))
        // Let AppKit own the resizable window dimensions. SwiftUI's grouped form
        // can otherwise impose its ideal scroll height on the window.
        content.sizingOptions = []
        window.contentView = content
        window.contentMinSize = NSSize(width: 500, height: 370)
        self.window = window
        window.center()
        window.setFrameAutosaveName("Notes Exporter Main Window")
        if let screen = window.screen ?? NSScreen.main {
            var frame = window.frame
            let visible = screen.visibleFrame
            frame.size.width = min(frame.width, visible.width)
            frame.size.height = min(frame.height, visible.height)
            window.setFrame(window.constrainFrameRect(frame, to: screen), display: false)
        }
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        return true
    }
}
