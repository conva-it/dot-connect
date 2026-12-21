import ServiceManagement
import SwiftUI

struct Dashboard: View {
    @EnvironmentObject var model: Center
    @EnvironmentObject var remote: RemoteCenter
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    private var sidebarLabel: Color { scheme == .dark ? .white : Color(white: 0.11) }
    private var sidebarIcon: Color { scheme == .dark ? Color(white: 0.80) : Color(white: 0.32) }
    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 9) {
                    Mark(size: 35)
                    Text("Dot Connect").font(.system(size: 16, weight: .semibold)).tracking(-0.45)
                        .foregroundStyle(sidebarLabel)
                }.padding(.horizontal, 16).padding(.top, 13).padding(.bottom, 19)
                List {
                    entry(.overview)
                    entry(.setup)
                    Section {
                        entry(.accounts)
                        entry(.whatsapp)
                    } header: {
                        Text("Sources").foregroundStyle(sidebarIcon)
                    }
                    Section {
                        entry(.access)
                        entry(.connector)
                        entry(.credentials)
                        entry(.events)
                    } header: {
                        Text("System").foregroundStyle(sidebarIcon)
                    }
                }.listStyle(.sidebar).environment(\.defaultMinListRowHeight, 34)
                entry(.settings).padding(.horizontal, 12).padding(.bottom, 16)
            }.navigationSplitViewColumnWidth(min: 198, ideal: 215, max: 260)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Text(model.page.rawValue).font(.system(size: 26, weight: .semibold)).tracking(-0.85)
                        Spacer()
                        if model.page == .accounts || model.page == .overview { AddButton() }
                    }.padding(.bottom, 3)
                    if !model.loaded {
                        HStack {
                            InlineRow(
                                icon: "exclamationmark.triangle", color: .orange, title: "Storage unavailable",
                                subtitle: "Check permissions for the local data folder.")
                            Button("Try again") { model.reload() }
                        }
                    }
                    switch model.page {
                    case .overview: Overview()
                    case .accounts: Accounts()
                    case .whatsapp: WhatsAppPage()
                    case .connector: ConnectorPage()
                    case .credentials: CredentialsPage()
                    case .setup: SetupPage()
                    case .access: Access()
                    case .events: Events()
                    case .settings: Preferences()
                    }
                }.frame(maxWidth: 780, alignment: .leading).padding(.horizontal, 36)
                    .padding(.top, 22).padding(.bottom, 34).frame(maxWidth: .infinity)
            }.background(Paint.canvas).navigationTitle("").id(model.page)
        }.navigationSplitViewStyle(.balanced)
            .frame(minWidth: 890, minHeight: 605)
            .sheet(item: $model.edit) { req in Editor(request: req).environmentObject(model) }
            .alert(
                "Dot Connect",
                isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })
            ) {
                Button("OK") { model.alert = nil }
            } message: {
                Text(model.alert ?? "")
            }
            .onChange(of: phase) { _, value in
                if value == .active && !model.busy && model.edit == nil && model.loaded {
                    model.starting = SMAppService.mainApp.status
                }
            }
    }

    private func entry(_ page: Page) -> some View {
        let current = model.page == page
        return Button {
            model.page = page
        } label: {
            HStack(spacing: 9) {
                Image(systemName: page.icon).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(current ? Paint.brand : sidebarIcon).frame(width: 20)
                Text(page.rawValue).font(.system(size: 13, weight: current ? .medium : .regular))
                    .foregroundStyle(sidebarLabel)
                Spacer(minLength: 0)
            }.padding(.horizontal, 10).frame(height: 34)
                .background(sidebarLabel.opacity(current ? 0.085 : 0), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).listRowInsets(.init(top: 0, leading: 1, bottom: 0, trailing: 1))
            .accessibilityAddTraits(current ? .isSelected : [])
    }
}

struct Overview: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var wa: WhatsAppController
    @EnvironmentObject private var remote: RemoteCenter
    @EnvironmentObject private var health: GatewayHealth
    private var live: Bool { remote.state == "ready" && remote.paired }
    private var summary: String {
        if live { return "One chat paired through a private tunnel" }
        if remote.state == "starting" { return "Opening the private tunnel…" }
        if remote.state == "ready" { return "Pair a ChatGPT conversation" }
        return remote.saved ? "Check your ChatGPT connection" : "Set up a private connection"
    }
    private var state: String {
        if live { return "Online" }
        if remote.state == "starting" { return "Starting" }
        if remote.state == "ready" { return "Pair" }
        return remote.saved ? "Offline" : "Set up"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button {
                model.page = .setup
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "sparkles").font(.system(size: 23, weight: .medium))
                        .frame(width: 48, height: 48).foregroundStyle(.white)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.31, green: 0.33, blue: 0.49),
                                    Color(red: 0.1, green: 0.11, blue: 0.19),
                                ], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 15))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("ChatGPT").font(.system(size: 19, weight: .semibold)).tracking(-0.4)
                        Text(summary).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Badge(text: state, color: live ? Paint.active : Paint.brand)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }.padding(.horizontal, 21).frame(minHeight: 104)
                    .background(Paint.panel)
                    .overlay(alignment: .trailing) {
                        Orbits().frame(width: 280, height: 104).padding(.trailing, 48).allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Paint.edge, lineWidth: 0.7))
                    .contentShape(Rectangle())
            }.buttonStyle(RowHighlight())
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "Sources")
                Panel {
                    ServiceLine(
                        icon: "bubble.left.and.bubble.right.fill", color: Paint.active, title: "WhatsApp",
                        note: wa.linked
                            ? (live && remote.whatsAppAllowed
                                ? (remote.writes && wa.writer.enabled ? "Send with confirmation" : "Read only")
                                : "On this Mac") : "Scan a QR code to link your phone",
                        state: wa.status, active: wa.online, action: { model.page = .whatsapp })
                    ForEach(model.accounts) { item in
                        Divider().padding(.leading, 72)
                        mail(item.name, item.id, item.kind.symbol, item.enabled, item.kind.title)
                    }
                    if model.accounts.isEmpty {
                        Divider().padding(.leading, 72)
                        ServiceLine(
                            icon: "envelope.fill", color: Paint.blue, title: "Email",
                            note: "iCloud Mail, Gmail and other IMAP accounts", state: "Add",
                            action: { model.page = .accounts })
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "System")
                Panel {
                    ServiceLine(
                        icon: "point.3.connected.trianglepath.dotted", color: Paint.brand, title: "MCP server",
                        note: health.report.map { "Local diagnostics · \($0.tools.count) tools checked" }
                            ?? "Local connector diagnostics",
                        state: health.status, active: health.report != nil && !health.checking,
                        action: { model.page = .connector })
                }
            }
        }
    }
    private func mail(_ label: String, _ id: UUID, _ symbol: String, _ enabled: Bool, _ provider: String)
        -> some View
    {
        let rule = remote.mailRules[id.uuidString]
        let active = live && enabled && rule != nil
        let status = active ? "Connected" : !enabled ? "Paused" : !live ? "Local" : "Connect"
        return ServiceLine(
            icon: symbol, color: provider == Provider.google.title ? .red : Paint.blue, title: label,
            note: active
                ? (rule?.send == true ? "\(provider) · Send with confirmation" : "\(provider) · Read only")
                : provider,
            state: status, active: active,
            action: {
                model.selection = id
                model.page = .accounts
            })
    }
}

private struct Orbits: View {
    var body: some View {
        Canvas { context, size in
            for i in 0..<13 {
                let x = CGFloat(i) * 9
                var path = Path()
                path.move(to: .init(x: x - 24, y: size.height + 6))
                path.addCurve(
                    to: .init(x: x + 130, y: -8), control1: .init(x: x + 80, y: 78 - x / 2),
                    control2: .init(x: x + 28, y: 36 + x / 2))
                context.stroke(path, with: .color(.indigo.opacity(0.12)), lineWidth: 0.8)
            }
        }.mask(
            LinearGradient(colors: [.clear, .white, .clear, .clear], startPoint: .leading, endPoint: .trailing)
        ).accessibilityHidden(true)
    }
}

private struct ServiceLine: View {
    let icon: String
    let color: Color
    let title: String
    let note: String
    let state: String
    var active = false
    var action: (() -> Void)?
    @State private var over = false
    var body: some View {
        if let action {
            Button(action: action) {
                content.background(
                    Color.primary.opacity(over ? 0.032 : 0), in: RoundedRectangle(cornerRadius: 13))
            }.buttonStyle(RowHighlight()).onHover { over = $0 }
        } else {
            content
        }
    }
    private var content: some View {
        HStack(spacing: 15) {
            Tile(symbol: icon, color: color, size: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(note).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 7) {
                if active { Circle().fill(Paint.dot).frame(width: 7, height: 7) }
                Text(state).font(.system(size: 12.5)).foregroundStyle(active ? Paint.active : Color.secondary)
            }
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary).opacity(action == nil ? 0 : 1)
        }.padding(.horizontal, 19).frame(minHeight: 70).contentShape(Rectangle())
    }
}
private struct RowHighlight: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(
            Color.primary.opacity(configuration.isPressed ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct EmptyAccounts: View {
    @EnvironmentObject var model: Center
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Choose a mail provider")
            Panel {
                ForEach([Provider.icloud, .google, .custom]) { provider in
                    if provider != .icloud { Divider().padding(.leading, 72) }
                    ServiceLine(
                        icon: provider.symbol, color: provider == .icloud ? Paint.blue : Paint.brand,
                        title: provider == .custom ? "Other IMAP account" : provider.title,
                        note: provider == .custom
                            ? "Enter your provider’s server details" : "Server settings included", state: "",
                        action: { model.add(provider) })
                }
            }.disabled(!model.loaded || model.busy)
        }
    }
}
