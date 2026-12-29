import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController {
    private let store: GatewayStore
    private let sectionBox: NavSelectionBox

    init(store: GatewayStore) {
        self.store = store
        self.sectionBox = NavSelectionBox()

        let rootView = MainWindowHostView(store: store, sectionBox: sectionBox)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "V2RayXS"
        window.setContentSize(NSSize(width: 980, height: 660))
        window.minSize = NSSize(width: 840, height: 540)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(section: MainNavSection? = nil) {
        if let section = section {
            sectionBox.selection = section
        }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
private final class NavSelectionBox: ObservableObject {
    @Published var selection: MainNavSection = .gateway
}

private struct MainWindowHostView: View {
    @ObservedObject var store: GatewayStore
    @ObservedObject var sectionBox: NavSelectionBox

    var body: some View {
        MainWorkspaceView(store: store, selection: $sectionBox.selection)
    }
}
