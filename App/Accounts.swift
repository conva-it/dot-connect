import DotUI
import ServiceManagement
import SwiftUI

private struct AccountLine: View {
    @EnvironmentObject private var model: Center
    @AppStorage("maskAddresses") private var mask = true
    let item: MailAccount
    var expanded: Bool? = nil

    var body: some View {
        HStack(spacing: 12) {
            InlineRow(
                icon: item.kind.symbol, color: item.kind == .google ? .red : Paint.blue,
                title: item.name, subtitle: mask ? item.kind.title : item.email)
            if model.checking == item.id {
                ProgressView().controlSize(.small).accessibilityLabel("Verifying access")
            } else if !item.enabled {
                Badge(text: "Paused")
            } else if let result = model.reports[item.id] {
                Badge(
                    text: result.ok ? "Verified" : "Check settings",
                    color: result.ok ? Paint.active : .orange)
            } else {
                Badge(text: "Unchecked")
            }
            if let expanded {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption.bold()).foregroundStyle(.secondary)
                    .frame(width: 14).accessibilityHidden(true)
            }
        }
        .padding(16).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct Accounts: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var remote: RemoteCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("maskAddresses") private var mask = true
    @State private var removing: MailAccount?
    @State private var query = ""
    @FocusState private var searching: Bool

    private var matches: [MailAccount] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.accounts.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term)
                || (!mask && $0.email.localizedCaseInsensitiveContains(term))
                || $0.kind.title.localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        MailNotice()
        if model.accounts.isEmpty {
            EmptyAccounts()
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionTitle(title: "On this Mac · \(model.accounts.count)")
                    Spacer()
                    search
                }
                Panel {
                    if matches.isEmpty {
                        ContentUnavailableView {
                            Label("No matching accounts", systemImage: "magnifyingglass")
                        } actions: {
                            Button("Clear search") { query = "" }
                        }.padding(.vertical, 16)
                    }
                    ForEach(matches) { account in
                        if account.id != matches.first?.id { Divider() }
                        row(account)
                    }
                }
            }
            .onChange(of: model.selection) { _, selected in
                if let selected, !matches.contains(where: { $0.id == selected }) { query = "" }
            }
            .onChange(of: model.edit?.id) { _, value in
                if value != nil { query = "" }
            }
            .alert(
                "Remove this account from your Mac?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                presenting: removing
            ) { account in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { model.delete(account) }
            } message: { account in
                Text(
                    "This deletes the local settings and credentials for “\(account.name)”. Mail stays on the server."
                )
            }
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Button {
                searching = true
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .keyboardShortcut("f").accessibilityLabel("Find an account")
            TextField("Find an account", text: $query)
                .textFieldStyle(.plain).focused($searching).autocorrectionDisabled()
                .foregroundStyle(.primary)
                .onExitCommand {
                    query = ""
                    searching = false
                }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .accessibilityLabel("Clear search")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 9).frame(width: 208, height: 30)
        .background(Paint.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(searching ? Color.accentColor : Paint.edge, lineWidth: searching ? 2 : 1)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func row(_ account: MailAccount) -> some View {
        let expanded = model.selection == account.id
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                model.selection = expanded ? nil : account.id
            }
        } label: {
            AccountLine(item: account, expanded: expanded)
        }
        .buttonStyle(DotRowStyle())
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .help(expanded ? "Hide details" : "Show servers and sharing")
        if expanded {
            Divider()
            details(account)
            Divider()
            MailAccess(item: account)
        }
    }

    private func details(_ account: MailAccount) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            server("Incoming mail", account.imapHost, "TLS 993")
            if account.allowSend {
                server(
                    "Outgoing mail", account.smtpHost,
                    account.smtpPort == 587 ? "STARTTLS 587" : "TLS 465")
            }
            if let report = model.reports[account.id] {
                Label(report.summary, systemImage: report.ok ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(report.ok ? Paint.active : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if account.enabled {
                Text("Verify your sign-in and count folders without reading or sending mail.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button("Verify access") { model.verify(account) }
                    .disabled(model.checking != nil || !account.enabled)
                    .help("Test sign-in without reading or sending mail")
                Button("Edit") { model.edit = EditRequest(original: account) }
                Button("Permissions") { model.page = .access }
                Spacer()
                Button(account.enabled ? "Pause" : "Resume") {
                    var change = account
                    change.enabled.toggle()
                    model.change(change)
                }.help(
                    account.enabled
                        ? "Pause access and disconnect this account from ChatGPT" : "Resume local access")
                Button(role: .destructive) {
                    removing = account
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Remove account from this Mac").help("Remove account from this Mac")
            }
        }
        .padding(16)
        .disabled(model.busy || model.checking == account.id || remote.mailBusy != nil)
    }

    private func server(_ label: String, _ host: String, _ transport: String) -> some View {
        HStack(spacing: 12) {
            Text(label)
            Spacer(minLength: 4)
            Text(host).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(host)
            Label(transport, systemImage: "lock.fill").font(.callout).foregroundStyle(.secondary)
                .fixedSize()
        }
    }
}

struct Access: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var remote: RemoteCenter
    @AppStorage("maskAddresses") private var mask = true

    private var selected: MailAccount? {
        model.accounts.first { $0.id == model.selection } ?? model.accounts.first
    }

    var body: some View {
        MailNotice()
        if let item = selected {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionTitle(title: "Mailbox")
                    Spacer()
                    if model.accounts.count > 1 {
                        Picker(
                            "Mailbox",
                            selection: Binding(
                                get: { item.id }, set: { model.selection = $0 }
                            )
                        ) {
                            ForEach(model.accounts) { box in
                                Text("\(box.name) · \(mask ? box.kind.title : box.email)").tag(box.id)
                            }
                        }
                        .labelsHidden().frame(maxWidth: 280).disabled(remote.mailBusy != nil || model.busy)
                    }
                }
                Panel {
                    Button {
                        model.openAccount(item)
                    } label: {
                        AccountLine(item: item)
                    }
                    .buttonStyle(DotRowStyle()).help("Show account details")
                    Divider()
                    permissions(item)
                }
                Text(
                    "Changing local permissions disconnects this mailbox from ChatGPT. Reconnect it to share the new permissions."
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "Paired conversation")
                Panel { MailAccess(item: item).id(item.id) }
            }
        } else {
            Panel {
                ContentUnavailableView {
                    Label("No email accounts", systemImage: "envelope")
                } description: {
                    Text("Add a mailbox to choose what ChatGPT can read and send.")
                } actions: {
                    Button("Add a mailbox") { model.page = .accounts }.buttonStyle(Primary())
                }.padding(.vertical, 24)
            }
        }
    }

    private func permissions(_ item: MailAccount) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            accessToggle(item, "Enable local checks and searches", \.enabled)
            Divider()
            if item.smtpHost.isEmpty {
                HStack {
                    Text("Outgoing mail")
                    Spacer()
                    Button("Set up outgoing mail…") { model.edit = EditRequest(original: item) }
                }
            } else {
                accessToggle(item, "Enable outgoing mail (SMTP)", \.allowSend)
                    .disabled(!item.enabled)
            }
            Divider()
            accessToggle(item, "Allow attachments on request", \.allowAttachments)
                .disabled(!item.enabled)
        }
        .padding(16)
        .disabled(model.checking == item.id || model.busy || remote.mailBusy != nil)
    }

    private func accessToggle(_ item: MailAccount, _ title: String, _ key: WritableKeyPath<MailAccount, Bool>)
        -> some View
    {
        Toggle(
            isOn: Binding(
                get: { item[keyPath: key] },
                set: { newValue in
                    var change = item
                    change[keyPath: key] = newValue
                    model.change(change)
                })
        ) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
        .toggleStyle(.switch).controlSize(.small)
    }
}

struct Events: View {
    @EnvironmentObject private var model: Center

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(title: "This session · \(model.history.count)")
                Spacer()
                Button("Clear history") { model.history = [] }.disabled(model.history.isEmpty)
            }
            Panel {
                if model.history.isEmpty {
                    DotEmptyState(
                        "No activity yet", icon: "clock.arrow.circlepath",
                        detail: "Account changes and local checks will appear here.")
                }
                ForEach(model.history) { event in
                    if event.id != model.history.first?.id { Divider().padding(.leading, 50) }
                    HStack(spacing: 12) {
                        Image(systemName: event.icon).foregroundStyle(Paint.brand)
                            .frame(width: 22).accessibilityHidden(true)
                        Text(event.title)
                        Spacer()
                        Text(event.time, style: .time).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).frame(minHeight: 46)
                    .accessibilityElement(children: .combine)
                }
            }
            Label("Up to 60 events stay in memory on this Mac until you quit.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).padding(.leading, 4)
        }
    }
}

struct Preferences: View {
    @EnvironmentObject private var model: Center
    @AppStorage("maskAddresses") private var mask = true
    @AppStorage("showMenuIcon") private var menu = true
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "General")
            Panel {
                HStack(spacing: 12) {
                    InlineRow(icon: "book", title: "Quick start", subtitle: "Set up email, WhatsApp or ChatGPT.")
                    Button("Open guide") { model.welcome = true }
                }.padding(16)
                Divider().padding(.leading, 64)
                setting(
                    $menu, "menubar.rectangle", "Show in menu bar",
                    "Hide the Dock icon while other apps are active.")
                Divider().padding(.leading, 64)
                setting(
                    Binding(
                        get: { model.starting == .enabled || model.starting == .requiresApproval },
                        set: model.login
                    ), "power", "Open Dot Connect at login", "Start after signing in to this Mac.")
                if model.starting == .requiresApproval {
                    Button("Approve in System Settings") { SMAppService.openSystemSettingsLoginItems() }
                        .padding(.leading, 64).padding(.bottom, 16)
                }
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Privacy")
            Panel {
                setting(
                    $mask, "eye.slash", "Hide email addresses in lists",
                    "Show account names and providers instead.")
                Divider().padding(.leading, 64)
                HStack(spacing: 12) {
                    InlineRow(
                        icon: "externaldrive", title: "Local storage",
                        subtitle: "Settings are in your Library. Passwords are in Keychain.")
                    Button("Show in Finder") {
                        NSWorkspace.shared.open(
                            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                                "Library/Application Support/DotConnectOSS", isDirectory: true))
                    }
                }.padding(16)
            }
        }
        #if PUBLIC_UPDATES
            UpdatePreferences()
        #endif
        HStack(spacing: 12) {
            Mark(size: 48).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Dot Connect \(version)").font(.headline)
                MakerCredit()
            }
            Spacer()
            Link(destination: URL(string: "https://github.com/conva-it/dot-connect")!) {
                Label("Open source", systemImage: "arrow.up.right")
            }.help("View the source on GitHub")
        }.padding(.horizontal, 8)
    }

    private func setting(_ value: Binding<Bool>, _ icon: String, _ title: String, _ description: String)
        -> some View
    {
        Toggle(isOn: value) {
            InlineRow(icon: icon, title: title, subtitle: description)
        }.toggleStyle(.switch).controlSize(.small).padding(16)
    }
}
