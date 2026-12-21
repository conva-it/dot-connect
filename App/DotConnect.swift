import SwiftUI

private struct DotMenu: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var remote: RemoteCenter
    @EnvironmentObject private var wa: WhatsAppController
    @Environment(\.openWindow) private var openWindow
    let delegate: DotDelegate

    private var connection: String {
        switch remote.state {
        case "ready": return remote.paired ? "Connected" : "Ready to pair"
        case "starting": return "Connecting"
        case "offline", "failed": return "Offline"
        default: return remote.saved ? "Paused" : "Set up"
        }
    }

    var body: some View {
        Text("ChatGPT · \(connection)")
        Text("WhatsApp · \(wa.status)")
        Text("Connected mailboxes · \(remote.mailRules.count)")
        Divider()
        Button("Open Dot Connect", systemImage: "macwindow") { show() }
        Button("Email accounts", systemImage: Page.accounts.icon) { show(.accounts) }
        Button("WhatsApp", systemImage: Page.whatsapp.icon) { show(.whatsapp) }
        Button("ChatGPT", systemImage: Page.setup.icon) { show(.setup) }
        Divider()
        Button("Add account…", systemImage: "plus") {
            if show(.accounts) { model.add() }
        }.disabled(!model.loaded || model.busy || model.edit != nil)
        Button("Settings…", systemImage: Page.settings.icon) { show(.settings) }.keyboardShortcut(",")
        Divider()
        Button("Quit Dot Connect") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    @discardableResult
    private func show(_ page: Page? = nil) -> Bool {
        let canNavigate = delegate.present(openWindow) && model.edit == nil && model.alert == nil
        if canNavigate, let page { model.page = page }
        return canNavigate
    }
}

@MainActor
final class DotDelegate: NSObject, NSApplicationDelegate {
    private weak var home: NSWindow?
    private var pendingHide: Task<Void, Never>?
    private var menuVisible = true
    private var terminating = false
    var shutdown: (() -> Void)?

    func attach(_ window: NSWindow) {
        guard home !== window else { return }
        if let home { NotificationCenter.default.removeObserver(self, name: nil, object: home) }
        home = window
        // Track the dashboard, not transient menus, tooltips or a sheet's own key window.
        for event in [
            NSWindow.didBecomeMainNotification, NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
        ] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowChanged),
                name: event, object: window)
        }
        reconcile()
    }

    func setMenuVisible(_ visible: Bool) {
        menuVisible = visible
        reconcile()
    }

    func applicationDidBecomeActive(_ notification: Notification) { reconcile() }
    func applicationDidResignActive(_ notification: Notification) { reconcile() }
    func applicationDidHide(_ notification: Notification) { reconcile() }
    func applicationDidUnhide(_ notification: Notification) { reconcile() }

    @objc private func windowChanged(_ notification: Notification) {
        // On willClose the window can still report itself visible.
        DispatchQueue.main.async { [weak self] in self?.reconcile() }
    }

    private var wantsDock: Bool {
        // Always leave a way back if the menu item was removed in Preferences or by dragging.
        guard menuVisible else { return true }
        guard NSApp.isActive, !NSApp.isHidden else { return false }
        if NSApp.modalWindow != nil { return true }
        guard let home else { return false }
        return home.isVisible && !home.isMiniaturized
    }

    private func reconcile() {
        pendingHide?.cancel()
        guard !terminating else { return }
        if wantsDock {
            setPolicy(.regular)
        } else if NSApp.activationPolicy() == .regular {
            // Coalesce transient focus changes, e.g. while opening a menu or panel.
            pendingHide = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, !self.terminating, !self.wantsDock else { return }
                self.setPolicy(.accessory)
            }
        }
    }

    private func setPolicy(_ policy: NSApplication.ActivationPolicy) {
        guard NSApp.activationPolicy() != policy else { return }
        // Becoming an accessory can otherwise order the window out when switching apps.
        let protected = policy == .accessory ? NSApp.windows.filter { $0.canHide && $0.isVisible } : []
        for window in protected { window.canHide = false }
        defer { for window in protected { window.canHide = true } }
        NSApp.setActivationPolicy(policy)
    }

    /// Only explicit user actions may activate or bring the window forward.
    @discardableResult
    func present(_ openWindow: OpenWindowAction? = nil) -> Bool {
        pendingHide?.cancel()
        setPolicy(.regular)
        if NSApp.isHidden { NSApp.unhide(nil) }
        if let modal = NSApp.modalWindow {
            modal.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return false
        }
        if let home, home.isMiniaturized || home.isVisible {
            if home.isMiniaturized { home.deminiaturize(nil) }
            home.makeKeyAndOrderFront(nil)
            home.attachedSheet?.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: "home")
        }
        NSApp.activate()
        return home?.attachedSheet == nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if sender.isHidden { sender.unhide(nil) }
        guard home?.isVisible == true || home?.isMiniaturized == true || sender.modalWindow != nil else {
            // Let SwiftUI create the singleton window again after a close.
            pendingHide?.cancel()
            setPolicy(.regular)
            return true
        }
        present()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminating = true
        pendingHide?.cancel()
        shutdown?()
        shutdown = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldSaveApplicationState(_ app: NSApplication) -> Bool { false }
    func applicationShouldRestoreApplicationState(_ app: NSApplication) -> Bool { false }
}

#if !SCREENSHOTS
    @main struct DotConnect: App {
        @NSApplicationDelegateAdaptor(DotDelegate.self) var delegate
        @Environment(\.openWindow) private var openWindow
        @StateObject private var wa = WhatsAppController()
        @StateObject private var remote = RemoteCenter()
        @StateObject private var health = GatewayHealth()
        @State private var started = false
        @StateObject private var model = Center()
        @AppStorage("showMenuIcon") private var showMenu = true
        init() {
            // Offline release check. Exits before creating windows or opening the user's vault.
            if Array(CommandLine.arguments.dropFirst()) == ["--check-local-mcp"] {
                guard let report = LocalCheck.run(.init(mode: "check")), report.sources == 3,
                    report.tools.count == 11
                else { exit(1) }
                print("MCP OK · 11 tools, 3 synthetic sources")
                exit(0)
            }
        }
        var body: some Scene {
            Window("Dot Connect", id: "home") {
                Dashboard().environmentObject(model).environmentObject(wa).environmentObject(health)
                    .environmentObject(remote)
                    .task {
                        model.start()
                        if !started {
                            started = true
                            // A closed window no longer receives SwiftUI's termination notifications.
                            delegate.shutdown = { [remote, wa] in
                                remote.shutdown()
                                wa.stop()
                            }
                            model.invalidateMail = { [remote] id in try await remote.unlinkMail(id) }
                            wa.start()
                            health.check()
                            remote.boot(wa)
                        }
                    }
                    .onChange(of: wa.profileID) { _, _ in remote.deviceChanged() }
                    .background(WindowConfig(delegate: delegate))
            }
            .defaultSize(width: 975, height: 684).windowToolbarStyle(.unified).windowResizability(
                .contentMinSize
            )
            .onChange(of: showMenu, initial: true) { _, visible in delegate.setMenuVisible(visible) }
            .commands {
                CommandGroup(replacing: .newItem) {
                    Button("Add account…") {
                        if delegate.present(openWindow) { model.add() }
                    }.keyboardShortcut("n").disabled(model.busy || model.edit != nil || !model.loaded)
                }
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") {
                        if delegate.present(openWindow) { model.page = .settings }
                    }.keyboardShortcut(",")
                }
            }
            MenuBarExtra(isInserted: $showMenu) {
                DotMenu(delegate: delegate).environmentObject(model).environmentObject(wa).environmentObject(
                    remote)
            } label: {
                if let icon = NSImage(named: "Menu") {
                    Image(nsImage: template(icon)).accessibilityLabel("Dot Connect")
                } else {
                    Image(systemName: "point.3.connected.trianglepath.dotted").accessibilityLabel("Dot Connect")
                }
            }
        }
        func template(_ icon: NSImage) -> NSImage {
            icon.isTemplate = true
            icon.size = NSSize(width: 18, height: 18)
            return icon
        }
    }
#endif

private struct WindowConfig: NSViewRepresentable {
    let delegate: DotDelegate
    final class Anchor: NSView {
        weak var owner: DotDelegate?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isRestorable = false
            window.isMovableByWindowBackground = true
            window.identifier = NSUserInterfaceItemIdentifier("dot-home")
            owner?.attach(window)
        }
    }
    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.owner = delegate
        return view
    }
    func updateNSView(_ view: Anchor, context: Context) {}
}
