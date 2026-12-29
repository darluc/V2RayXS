import AppKit
import Foundation

@main
final class V2RayXSApp: NSObject, NSApplicationDelegate {
    private var store: GatewayStore?
    private var menuBarController: MenuBarController?
    private var mainWindowController: MainWindowController?
    private var sigtermSource: DispatchSourceSignal?
    private var sigintSource: DispatchSourceSignal?

    static func main() {
        let app = NSApplication.shared
        let delegate = V2RayXSApp()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ProcessInfo.processInfo.disableAutomaticTermination("V2RayXS runs as a menu bar gateway.")
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        let runner = XrayCoreRunner.shared()
        if !ProcessInfo.processInfo.arguments.contains("--skip-helper-check") {
            if !runner.ensureHelperInstalledInteractive(false) {
                NSApp.terminate(nil)
                return
            }
        }

        let store = GatewayStore()
        self.store = store
        store.applyAppearance()

        let mainWC = MainWindowController(store: store)
        self.mainWindowController = mainWC

        self.menuBarController = MenuBarController(
            store: store,
            onOpenMainWindow: { [weak mainWC] section in
                mainWC?.show(section: section)
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )

        setupSignalHandlers()
        store.start()

        if ProcessInfo.processInfo.arguments.contains("--open-window") {
            mainWC.show(section: .gateway)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = store else {
            return .terminateNow
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let deadline = DispatchWorkItem {
                NSLog("V2RayXS termination cleanup timed out, forcing exit.")
                _exit(0)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 3.0, execute: deadline)

            DispatchQueue.main.sync {
                store.terminateCleanup()
            }
            deadline.cancel()

            DispatchQueue.main.async {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    private func setupSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.store?.terminateCleanup()
                NSApp.terminate(nil)
            }
        }
        term.resume()
        self.sigtermSource = term

        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intr.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.store?.terminateCleanup()
                NSApp.terminate(nil)
            }
        }
        intr.resume()
        self.sigintSource = intr
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About V2RayXS", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit V2RayXS", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (required for Cmd+C/V/X/A/Z in LSUIElement SwiftUI text inputs)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
