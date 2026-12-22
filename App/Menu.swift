import DotUI
import SwiftUI

struct DotMenu: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var remote: RemoteCenter
    @EnvironmentObject private var wa: WhatsAppController
    @Environment(\.openWindow) private var openWindow
    @State private var anchor = MenuAnchor()
    let delegate: DotDelegate

    private var mailSummary: String {
        if model.accounts.isEmpty { return "Add account" }
        guard remote.live else { return "Local only" }
        let count = model.accounts.filter { $0.enabled && remote.mailRules[$0.id.uuidString] != nil }.count
        return "\(count) of \(model.accounts.count) shared"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Mark(size: 32)
                Text("Dot Connect").font(.system(size: 14, weight: .semibold)).tracking(-0.25)
                Spacer()
                Button {
                    show(.accounts, adding: true)
                } label: {
                    Image(systemName: "plus").frame(width: 26, height: 26)
                }.buttonStyle(DotRowStyle()).accessibilityLabel("Add email account").help("Add email account")
                    .disabled(!model.loaded || model.busy || model.edit != nil)
                Button {
                    show(.settings)
                } label: {
                    Image(systemName: "gearshape").frame(width: 26, height: 26)
                }.buttonStyle(DotRowStyle()).accessibilityLabel("Settings").help("Settings")
            }.padding(.horizontal, 6).padding(.bottom, 10)
            Divider()
            VStack(spacing: 2) {
                item(.setup, remote.connectionLabel, remote.live ? Paint.active : Paint.muted)
                item(.accounts, mailSummary)
                MenuChatRow(writer: wa.writer) { access in item(.whatsapp, access) }
                item(.access, "")
                item(.connector, "")
            }.padding(.vertical, 7)
            Divider()
            HStack {
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain)
                    .foregroundStyle(Paint.muted).keyboardShortcut("q")
                Spacer()
                Button("Open Dot Connect") { show(.overview) }.buttonStyle(Primary())
            }.padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 3)
        }.padding(10).frame(width: 304)
            .background(MenuReader(anchor: anchor))
    }

    private func item(_ page: Page, _ detail: String, _ color: Color = Paint.muted) -> some View {
        Button {
            show(page)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: page.icon).foregroundStyle(Paint.brand).frame(width: 18)
                Text(page.rawValue)
                Spacer(minLength: 2)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 11.5, weight: .medium)).foregroundStyle(color)
                }
            }.padding(.horizontal, 9).frame(minHeight: 34)
        }.buttonStyle(DotRowStyle())
    }

    private func show(_ page: Page, adding: Bool = false) {
        anchor.window?.orderOut(nil)
        guard delegate.present(openWindow), model.edit == nil, model.alert == nil else { return }
        model.page = page
        if adding { model.add() }
    }

    private struct MenuChatRow<Content: View>: View {
        @EnvironmentObject var wa: WhatsAppController
        @EnvironmentObject var remote: RemoteCenter
        @ObservedObject var writer: WAWriter
        let content: (String) -> Content
        var body: some View {
            let shared = remote.live && remote.whatsAppAllowed && wa.online
            let detail =
                shared
                ? (remote.writes && writer.enabled ? (remote.whatsappDirect ? "Direct sending" : "Send with approval") : "Read only")
                : (wa.online ? "Local only" : wa.status)
            content(detail)
        }
    }
}

// Dismiss this menu's own panel. The key window may belong to a sheet.
private final class MenuAnchor {
    weak var window: NSWindow?
}

private struct MenuReader: NSViewRepresentable {
    let anchor: MenuAnchor
    final class Marker: NSView {
        weak var anchor: MenuAnchor?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            anchor?.window = window
        }
    }
    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.anchor = anchor
        return marker
    }
    func updateNSView(_ view: Marker, context: Context) {}
}
