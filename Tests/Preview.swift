import AppKit
import SwiftUI

@main @MainActor struct Preview {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let logo = NSImage(
            contentsOf: root.appendingPathComponent("assets/DotConnect.iconset/icon_128x128.png"))
        if let logo { app.applicationIconImage = logo }
        let wa = WhatsAppController()
        let remote = RemoteCenter()
        let health = GatewayHealth()
        health.preview()
        let center = Center()
        center.loaded = true
        wa.preview()
        center.accounts = [
            MailAccount(
                name: "Personal", provider: "icloud", email: "personal@example.com",
                imapHost: "imap.mail.me.com", smtpHost: "smtp.mail.me.com", smtpPort: 587),
            MailAccount(
                name: "Studio", provider: "google", email: "studio@example.com",
                imapHost: "imap.gmail.com", smtpHost: "smtp.gmail.com", allowSend: true),
        ]
        for item in center.accounts {
            center.reports[item.id] = CheckResult(
                ok: true, code: "ok", folders: 7, imap: true, smtp: item.allowSend)
        }
        func capture<V: View>(_ view: V, _ prefix: String, _ size: CGSize, _ dark: Bool = false) throws {
            let frame = CGRect(origin: .zero, size: size)
            let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(
                rootView: view.environmentObject(center).environmentObject(wa).environmentObject(health)
                    .environmentObject(remote).environment(\.colorScheme, dark ? .dark : .light).frame(
                        width: size.width, height: size.height))
            host.frame = frame
            win.contentView = host
            win.setFrameOrigin(.init(x: -11000, y: -11000))
            win.orderBack(nil)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.23))
            host.layoutSubtreeIfNeeded()
            win.display()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError() }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: root.appendingPathComponent(prefix + ".png"))
            win.close()
        }
        let size = CGSize(width: 975, height: 684)
        center.page = .credentials
        try capture(Dashboard(), "Credentials", size)
        center.page = .overview
        remote.preview(center.accounts)
        try capture(Dashboard(), "Home", size)
        try capture(Dashboard(), "HomeDark", size, true)
        center.page = .whatsapp
        try capture(Dashboard(), "WhatsApp", size)
        center.page = .setup
        try capture(Dashboard(), "Setup", size)
        center.page = .connector
        try capture(Dashboard(), "Connector", size)
        try capture(
            Editor(request: EditRequest(provider: .icloud)), "Editor",
            CGSize(width: 554, height: min(660, (NSScreen.main?.visibleFrame.height ?? 800) - 96)))
        center.openAccount(center.accounts[0])
        try capture(Dashboard(), "Accounts", size, true)
        center.page = .access
        try capture(Dashboard(), "Access", size)
        center.page = .settings
        try capture(Dashboard(), "Preferences", size)
    }
}
