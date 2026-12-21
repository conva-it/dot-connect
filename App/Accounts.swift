import ServiceManagement
import SwiftUI

struct AccountLine: View {
    @EnvironmentObject var model: Center
    @AppStorage("maskAddresses") var mask = true
    var item: MailAccount
    var disclosure = false
    var open = false
    var body: some View {
        HStack(spacing: 12) {
            InlineRow(
                icon: item.kind.symbol, color: item.kind == .google ? .red : Paint.brand,
                title: item.name, subtitle: mask ? item.kind.title : item.email)
            if model.checking == item.id {
                ProgressView().controlSize(.small)
            } else if !item.enabled {
                Badge(text: "Paused")
            } else if let result = model.reports[item.id] {
                Badge(
                    text: result.ok ? "Verified" : "Check settings", color: result.ok ? Paint.active : .orange)
            } else {
                Badge(text: "Unchecked", color: Paint.brand)
            }
            if disclosure {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
        }.padding(16).contentShape(Rectangle())
    }
}
struct Accounts: View {
    @EnvironmentObject var model: Center
    @State private var removing: MailAccount?
    @State private var query = ""
    var matches: [MailAccount] {
        model.accounts.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.email.localizedCaseInsensitiveContains(query)
        }
    }
    var body: some View {
        MailNotice()
        if model.accounts.isEmpty {
            EmptyAccounts()
        } else {
            HStack {
                SectionTitle(title: "On this Mac · \(model.accounts.count)")
                Spacer()
                TextField("Find an account", text: $query).textFieldStyle(.roundedBorder).frame(width: 210)
            }
            if matches.isEmpty { Text("No matching accounts.").foregroundStyle(.secondary) }
            VStack(spacing: 10) {
                ForEach(matches) { account in
                    let expanded = model.selection == account.id
                    Panel {
                        Button {
                            model.selection = expanded ? nil : account.id
                        } label: {
                            AccountLine(item: account, disclosure: true, open: expanded)
                        }.buttonStyle(.plain)
                        if expanded {
                            Divider()
                            VStack(alignment: .leading, spacing: 14) {
                                LabeledContent("Incoming mail", value: "\(account.imapHost) · TLS 993")
                                if account.allowSend {
                                    LabeledContent(
                                        "Outgoing mail",
                                        value:
                                            "\(account.smtpHost) · \(account.smtpPort==587 ? "STARTTLS 587" : "TLS 465")"
                                    )
                                }
                                if let report = model.reports[account.id] {
                                    Label(
                                        report.summary,
                                        systemImage: report.ok
                                            ? "checkmark.circle.fill" : "exclamationmark.triangle"
                                    )
                                    .foregroundStyle(report.ok ? Paint.active : .primary).fixedSize(
                                        horizontal: false, vertical: true)
                                }
                                HStack {
                                    Button("Verify access") { model.verify(account) }
                                        .buttonStyle(.borderedProminent).disabled(
                                            model.checking != nil || !account.enabled)
                                    Button("Edit") { model.edit = EditRequest(original: account) }
                                    Spacer()
                                    Button(account.enabled ? "Pause" : "Resume") {
                                        var change = account
                                        change.enabled.toggle()
                                        model.change(change)
                                    }
                                    Button(role: .destructive) {
                                        removing = account
                                    } label: {
                                        Image(systemName: "trash")
                                    }.help("Remove account from this Mac")
                                }
                                if account.enabled {
                                    Text(
                                        "This checks your sign-in and counts folders without reading or sending mail."
                                    )
                                    .font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(17).disabled(model.busy || model.checking == account.id)
                            Divider()
                            MailAccess(item: account)
                        }
                    }
                }
            }.alert(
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
}

struct Access: View {
    @EnvironmentObject var model: Center
    var body: some View {
        MailNotice()
        if model.accounts.isEmpty {
            Button("Add a mailbox") { model.page = .accounts }
        } else {
            ForEach(model.accounts) { item in
                Panel {
                    AccountLine(item: item)
                    Divider()
                    VStack(alignment: .leading, spacing: 15) {
                        accessToggle(item, "Enable local checks and searches", \MailAccount.enabled)
                        if item.smtpHost.isEmpty {
                            Button("Set up outgoing mail…") { model.edit = EditRequest(original: item) }
                        } else {
                            accessToggle(item, "Enable SMTP for confirmed sends", \MailAccount.allowSend)
                                .disabled(!item.enabled)
                        }
                        accessToggle(item, "Allow attachments on request", \MailAccount.allowAttachments)
                            .disabled(!item.enabled)
                        Text("After changing these settings, reconnect the mailbox to ChatGPT.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(
                                horizontal: false, vertical: true)
                    }.padding(17).disabled(model.checking == item.id || model.busy)
                    Divider()
                    MailAccess(item: item)
                }
            }
        }
    }
    func accessToggle(_ item: MailAccount, _ title: String, _ key: WritableKeyPath<MailAccount, Bool>)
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
        ) { Text(title).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(
            .small)
    }
}

struct Events: View {
    @EnvironmentObject var model: Center
    var body: some View {
        HStack {
            SectionTitle(title: "This session")
            Spacer()
            Button("Clear history") { model.history = [] }.disabled(model.history.isEmpty)
        }
        Panel {
            if model.history.isEmpty { Text("No activity yet.").foregroundStyle(.secondary).padding(20) }
            ForEach(model.history) { event in
                if event.id != model.history.first?.id { Divider().padding(.leading, 50) }
                HStack(spacing: 12) {
                    Image(systemName: event.icon).foregroundStyle(Paint.brand).frame(width: 20)
                    Text(event.title)
                    Spacer()
                    Text(event.time, style: .time).monospacedDigit().foregroundStyle(.secondary)
                }.padding(16)
            }
        }
        Text("Dot Connect keeps up to 60 local account and search events in memory until you quit.").font(
            .callout
        ).foregroundStyle(.secondary)
    }
}

struct Preferences: View {
    @EnvironmentObject var model: Center
    @AppStorage("maskAddresses") var mask = true
    @AppStorage("showMenuIcon") var menu = true
    var body: some View {
        Panel {
            HStack(spacing: 13) {
                Mark(size: 62)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Dot Connect").font(.title2.bold())
                    Text(
                        "Version \(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.6.0") · Made by Convallaria"
                    ).foregroundStyle(.secondary)
                }
                Spacer()
                Badge(text: "Open source", color: Paint.brand)
            }.padding(14)
        }
        Panel {
            VStack(alignment: .leading, spacing: 15) {
                Toggle(isOn: $menu) { Text("Show in menu bar").frame(maxWidth: .infinity, alignment: .leading) }
                Text(
                    "When the menu bar icon is visible, Dot Connect hides its Dock icon while you use other apps."
                ).font(.callout).foregroundStyle(.secondary)
                Divider()
                Toggle(
                    isOn: Binding(
                        get: { model.starting == .enabled || model.starting == .requiresApproval },
                        set: model.login)
                ) { Text("Open Dot Connect at login").frame(maxWidth: .infinity, alignment: .leading) }
                if model.starting == .requiresApproval {
                    Button("Approve in System Settings") { SMAppService.openSystemSettingsLoginItems() }
                }
                Divider()
                Toggle(isOn: $mask) {
                    Text("Hide email addresses in lists").frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(19).toggleStyle(.switch).controlSize(.small)
        }
        Panel {
            InlineRow(
                icon: "externaldrive.fill", title: "Local storage",
                subtitle: "Account settings are in your Library. Passwords are in Keychain."
            ).padding(16)
            Button("Show in Finder") {
                NSWorkspace.shared.open(
                    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                        "Library/Application Support/DotConnectOSS", isDirectory: true))
            }.padding([.horizontal, .bottom], 16)
        }
    }
}
