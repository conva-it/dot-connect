import DotUI
import ServiceManagement
import SwiftUI

struct Dashboard: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var remote: RemoteCenter
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searching = false
    @State private var toast: Entry?

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 206, ideal: 222, max: 260)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: Paint.sectionGap) {
                    HStack {
                        Text(model.page.rawValue).font(Paint.title).tracking(-0.75)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if model.page == .accounts || model.page == .overview { AddButton() }
                    }.frame(minHeight: 34)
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
                }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 34).padding(.top, 24).padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }.background(Paint.canvas).navigationTitle("").id(model.page)
                .overlay(alignment: .bottom) {
                    if let toast {
                        DotToast(toast.title, icon: toast.icon).padding(.bottom, 18)
                            .transition(.opacity).allowsHitTesting(false)
                    }
                }
        }
        .navigationSplitViewStyle(.balanced).frame(minWidth: 910, minHeight: 612)
        .sheet(item: $model.edit) { req in Editor(request: req).environmentObject(model) }
        .sheet(isPresented: $model.welcome, onDismiss: { model.closeWelcome(nil) }) {
            Welcome { model.closeWelcome($0) }
        }
        .sheet(isPresented: $searching) { QuickJump() }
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
        .onChange(of: model.history.first?.id) { _, _ in
            guard let item = model.history.first, item.icon != "power", phase == .active else { return }
            withAnimation(Paint.feedback(reduced: reduceMotion)) { toast = item }
        }
        .task(id: toast?.id) {
            guard toast != nil else { return }
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            withAnimation(Paint.feedback(reduced: reduceMotion)) { toast = nil }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Mark(size: 36)
                Text("Dot Connect").font(.system(size: 16, weight: .semibold)).tracking(-0.48).foregroundStyle(
                    Paint.ink)
            }.padding(.horizontal, 16).padding(.vertical, 18)
            Button {
                searching = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    Text("Quick find")
                    Spacer()
                    Text("⌘K").font(.system(size: 11, weight: .medium)).accessibilityHidden(true)
                }
                .font(.system(size: 12.5)).foregroundStyle(Paint.muted)
                .padding(.horizontal, 10).frame(height: 32)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Paint.edge, lineWidth: 0.6))
            }.buttonStyle(DotRowStyle()).keyboardShortcut("k").padding(.horizontal, 16)
                .disabled(model.busy || model.edit != nil || model.welcome)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    entry(.overview)
                    entry(.setup)
                    group("Sources")
                    entry(.accounts)
                    entry(.whatsapp)
                    group("Manage")
                    entry(.access)
                    entry(.credentials)
                    entry(.connector)
                    entry(.events)
                }.padding(.horizontal, 12).padding(.vertical, 16)
            }
            Rectangle().fill(Paint.edge).frame(height: 1).padding(.horizontal, 18)
            entry(.settings).padding(.horizontal, 12).padding(.vertical, 10)
        }
    }

    private func group(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Paint.muted)
            .padding(.leading, 11).padding(.top, 18).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
    }

    private func entry(_ page: Page) -> some View {
        let current = model.page == page
        return Button {
            model.page = page
        } label: {
            HStack(spacing: 10) {
                Image(systemName: page.icon).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(current ? Paint.brand : Paint.muted).frame(width: 19)
                    .accessibilityHidden(true)
                Text(page.rawValue).font(.system(size: 13, weight: current ? .semibold : .regular))
                Spacer(minLength: 0)
                if page == .setup && remote.live {
                    Circle().fill(Paint.dot).frame(width: 7, height: 7).accessibilityLabel("Connected")
                }
                if page == .accounts && !model.accounts.isEmpty {
                    Text("\(model.accounts.count)").font(.caption.monospacedDigit()).foregroundStyle(
                        Paint.muted)
                }
            }
            .padding(.horizontal, 11).frame(height: 35)
            .foregroundStyle(current ? Paint.brand : Paint.ink)
            .background(Paint.brand.opacity(current ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(DotRowStyle()).accessibilityAddTraits(current ? .isSelected : [])
    }
}

extension RemoteCenter {
    var live: Bool { state == "ready" && paired }
    var connectionLabel: String {
        switch state {
        case "ready": return paired ? "Connected" : "Ready to pair"
        case "starting": return "Checking tunnel"
        case "offline": return "Reconnecting"
        case "failed": return "Check connection"
        default: return saved ? "Stopped" : "Not configured"
        }
    }
}

struct Overview: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var wa: WhatsAppController
    @EnvironmentObject private var remote: RemoteCenter
    @EnvironmentObject private var health: GatewayHealth

    var body: some View {
        ConnectionBanner()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(title: "Sources")
                Spacer()
                Button {
                    model.page = .access
                } label: {
                    Text("Mail permissions").font(.system(size: 12, weight: .medium))
                }.buttonStyle(.plain).foregroundStyle(Paint.brand)
            }
            Panel {
                ForEach(model.accounts) { item in
                    mailbox(item)
                    Divider().padding(.leading, 64)
                }
                if model.accounts.isEmpty {
                    DotAccountRow(
                        icon: "envelope.fill", color: Paint.blue, title: "Email",
                        subtitle: "iCloud Mail, Gmail or another IMAP provider", status: "Set up"
                    ) {
                        model.page = .accounts
                    }
                    Divider().padding(.leading, 64)
                }
                ChatRow(writer: wa.writer)
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "On this Mac")
            Panel {
                DotAccountRow(
                    icon: "server.rack", color: Paint.brand, title: "MCP server",
                    subtitle: health.report.map { "Local check · \($0.tools.count) tools tested" }
                        ?? "Run diagnostics without accessing your accounts",
                    status: health.status, active: health.report != nil && !health.checking
                ) {
                    model.page = .connector
                }
            }
        }
    }

    private func mailbox(_ item: MailAccount) -> some View {
        let rule = remote.mailRules[item.id.uuidString]
        let shared = remote.live && item.enabled && rule != nil
        let status =
            !item.enabled
            ? "Paused"
            : !shared
                ? "On this Mac"
                : (rule?.send == true && item.allowSend ? (rule?.directAllowed == true ? "Direct sending" : "Send with approval") : "Read only")
        return DotAccountRow(
            icon: item.kind.symbol, color: item.kind == .google ? .red : Paint.blue,
            title: item.name, subtitle: item.kind.title, status: status, active: shared
        ) {
            model.openAccount(item)
        }
    }

    private struct ChatRow: View {
        @EnvironmentObject var model: Center
        @EnvironmentObject var wa: WhatsAppController
        @EnvironmentObject var remote: RemoteCenter
        @ObservedObject var writer: WAWriter
        var body: some View {
            let shared = remote.live && remote.whatsAppAllowed && wa.online
            let status =
                !shared
                ? (wa.online ? "On this Mac" : wa.status)
                : (remote.writes && writer.enabled && wa.online ? (remote.whatsappDirect ? "Direct sending" : "Send with approval") : "Read only")
            DotAccountRow(
                icon: "bubble.left.and.bubble.right.fill", color: Paint.active, title: "WhatsApp",
                subtitle: wa.linked ? "Linked device" : "Link your phone with a QR code",
                status: status, active: shared
            ) { model.page = .whatsapp }
        }
    }
}

struct EmptyAccounts: View {
    @EnvironmentObject private var model: Center
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Choose a mail provider")
            Panel {
                ForEach([Provider.icloud, .google, .custom]) { provider in
                    if provider != .icloud { Divider().padding(.leading, 64) }
                    DotAccountRow(
                        icon: provider.symbol, color: provider == .google ? .red : Paint.blue,
                        title: provider == .custom ? "Other IMAP account" : provider.title,
                        subtitle: provider == .custom
                            ? "Enter your provider’s server details" : "Server settings included",
                        status: ""
                    ) { model.add(provider) }
                }
            }.disabled(!model.loaded || model.busy)
        }
    }
}
