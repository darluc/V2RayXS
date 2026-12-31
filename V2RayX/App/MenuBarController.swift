import AppKit
import SwiftUI
import Combine

@MainActor
final class MenuBarController: NSObject {
    private let store: GatewayStore
    private let onOpenMainWindow: (MainNavSection?) -> Void
    private let onQuit: () -> Void

    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables: Set<AnyCancellable> = []

    init(store: GatewayStore, onOpenMainWindow: @escaping (MainNavSection?) -> Void, onQuit: @escaping () -> Void) {
        self.store = store
        self.onOpenMainWindow = onOpenMainWindow
        self.onQuit = onQuit

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        configurePopover()
        configureStatusButton()
        observeStore()
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 368, height: 510)
        popover.contentViewController = NSHostingController(
            rootView: QuickPanelView(
                store: store,
                runtime: store.runtime,
                activity: store.activity,
                onOpenMainWindow: { [weak self] section in
                    self?.popover.performClose(nil)
                    self?.onOpenMainWindow(section)
                },
                onQuit: { [weak self] in
                    self?.popover.performClose(nil)
                    self?.onQuit()
                }
            )
        )
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateIcon(running: store.runtime.isCoreRunning)
    }

    private func observeStore() {
        store.runtime.$isCoreRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] running in
                self?.updateIcon(running: running)
            }
            .store(in: &cancellables)
    }

    private func updateIcon(running: Bool) {
        guard let button = statusItem.button else { return }
        if running, let img = NSImage(named: "statusBarIcon") {
            img.isTemplate = true
            button.image = img
        } else if let img = NSImage(named: "statusBarIcon_disabled") {
            img.isTemplate = false
            button.image = img
        } else {
            button.image = NSImage(systemSymbolName: running ? "network" : "network.slash", accessibilityDescription: "V2RayXS")
        }
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp {
            popover.performClose(nil)
            showContextMenu(anchor: sender)
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showContextMenu(anchor: NSStatusBarButton) {
        let menu = NSMenu()
        let toggleTitle = store.state.settings.proxyEnabled ? "Disable Core" : "Enable Core"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleCoreAction), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let openItem = NSMenuItem(title: "Open Main Window", action: #selector(openMainAction), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit V2RayXS", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        anchor.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func toggleCoreAction() {
        store.toggleCoreEnabled()
    }

    @objc private func openMainAction() {
        onOpenMainWindow(nil)
    }

    @objc private func quitAction() {
        onQuit()
    }
}
