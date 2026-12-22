import SwiftUI

struct Editor: View {
    @EnvironmentObject var model: Center
    @Environment(\.dismiss) var dismiss
    let original: MailAccount?
    @State private var draft: MailAccount
    @State private var password = ""
    @State private var outgoing = ""
    @State private var errorText = ""
    @State private var replace = false
    @State private var customSMTP = false

    init(request: EditRequest) {
        original = request.original
        var item = request.original ?? MailAccount()
        if request.original == nil { request.provider.configure(&item) }
        _draft = State(initialValue: item)
    }
    var needsPassword: Bool {
        guard let original else { return true }
        return replace || draft.normalized().requiresNewCredentials(comparedTo: original)
    }
    private enum Field { case name, email, incoming, imapLogin, password, outgoing, smtpLogin, smtpPassword }
    @FocusState private var focus: Field?

    private var hasSMTP: Bool {
        draft.allowSend || (original != nil && !draft.smtpHost.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Tile(symbol: draft.kind.symbol, color: draft.kind == .google ? .red : Paint.blue, size: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(original == nil ? "Add account" : "Edit account")
                        .font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text(
                        original == nil
                            ? "Save on this Mac, then choose whether to share with ChatGPT."
                            : "After changing this account, reconnect it to ChatGPT."
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            Form {
                identity
                incoming
                outgoingSettings
                credentials
            }
            .formStyle(.grouped).autocorrectionDisabled().disabled(model.busy)
            .onChange(of: draft.allowSend) { _, value in
                if value && draft.kind == .icloud && !draft.login.isEmpty && !draft.login.contains("@")
                    && draft.smtpLogin.isEmpty && !draft.iCloudAlias
                {
                    draft.smtpLogin = draft.email
                }
                if !hasSMTP {
                    outgoing = ""
                    customSMTP = false
                }
            }
            .onChange(of: replace) { _, value in
                if !value { clearPasswords() }
            }
            .onChange(of: customSMTP) { _, value in
                if !value { outgoing = "" }
            }
            Divider()
            footer
        }
        .background(Paint.canvas)
        .frame(width: 554, height: min(660, (NSScreen.main?.visibleFrame.height ?? 800) - 96))
        .interactiveDismissDisabled(model.busy)
        .onAppear { focus = .name }
        .onDisappear { clearPasswords() }
    }

    private var identity: some View {
        Section {
            Picker(
                "Provider",
                selection: Binding(
                    get: { draft.kind },
                    set: { kind in
                        guard kind != draft.kind else { return }
                        kind.configure(&draft)
                        clearPasswords()
                        errorText = ""
                    })
            ) {
                ForEach([Provider.icloud, .google, .custom]) { kind in
                    Text(kind == .custom ? "Other IMAP" : kind.title).tag(kind)
                }
            }.pickerStyle(.segmented)
            TextField("Account name", text: $draft.name, prompt: Text("Work")).focused($focus, equals: .name)
            TextField(draft.kind == .icloud ? "Sender address" : "Email address", text: $draft.email, prompt: Text(verbatim: "name@example.com"))
                .focused($focus, equals: .email)
        }
    }

    private var incoming: some View {
        Section {
            if draft.kind == .custom {
                TextField("IMAP server", text: $draft.imapHost, prompt: Text("imap.example.com"))
                    .focused($focus, equals: .incoming)
            } else {
                LabeledContent("IMAP server", value: draft.imapHost)
            }
            TextField("IMAP username", text: $draft.login, prompt: Text(draft.kind == .icloud ? "Primary iCloud address" : "Same as email address"))
                .focused($focus, equals: .imapLogin)
        } header: {
            Text("Incoming mail · TLS 993")
        } footer: {
            if draft.kind == .icloud {
                Text("Custom domain? Enter your custom address as the sender and your primary iCloud Mail address as the IMAP username. All aliases share the same inbox. Use an Apple app-specific password.")
            } else if draft.kind == .google {
                Text("Use an app password. Accounts that require OAuth aren’t supported.")
            } else {
                Text("Use your provider’s public server name. All connections use TLS.")
            }
        }
    }

    private var outgoingSettings: some View {
        Section {
            Toggle("Set up SMTP sending", isOn: $draft.allowSend).toggleStyle(.switch).controlSize(.small)
            if draft.allowSend {
                if draft.kind == .custom {
                    TextField("SMTP server", text: $draft.smtpHost, prompt: Text("smtp.example.com"))
                        .focused($focus, equals: .outgoing)
                    Picker("Port", selection: $draft.smtpPort) {
                        Text("465 · TLS").tag(465)
                        Text("587 · STARTTLS").tag(587)
                    }
                } else {
                    LabeledContent("SMTP server", value: "\(draft.smtpHost) · \(draft.smtpPort)")
                }
                TextField("SMTP username", text: $draft.smtpLogin, prompt: Text("Same as IMAP username"))
                    .focused($focus, equals: .smtpLogin)
            }
        } header: {
            Text("Outgoing mail")
        } footer: {
            if !draft.allowSend {
                Text("You can set up sending later. Your provider may still allow the password to send mail.")
            } else if draft.iCloudAlias {
                Text("Use your full primary iCloud Mail address for SMTP. Leave this blank if IMAP already uses that address.")
            } else if needsPassword && !customSMTP {
                Text(
                    "Dot Connect will use the IMAP password for outgoing mail unless you supply a separate one."
                )
            } else {
                Text("You’ll still need to enable sending separately in Mail permissions for ChatGPT.")
            }
        }
    }

    private var credentials: some View {
        Section {
            if let original, !draft.normalized().requiresNewCredentials(comparedTo: original) {
                Toggle("Replace credentials", isOn: $replace)
            }
            if needsPassword {
                DotSecretField("IMAP password", text: $password, prompt: Text("App password"))
                    .focused($focus, equals: .password)
                if hasSMTP {
                    Toggle("Use a different SMTP password", isOn: $customSMTP)
                    if customSMTP {
                        DotSecretField("SMTP password", text: $outgoing).focused($focus, equals: .smtpPassword)
                    }
                }
            }
            if draft.kind == .icloud {
                Link(
                    "Manage Apple app-specific passwords",
                    destination: URL(string: "https://account.apple.com/")!)
            } else if draft.kind == .google {
                Link(
                    "Google app password help",
                    destination: URL(string: "https://support.google.com/accounts/answer/185833?hl=en")!)
            }
        } header: {
            Text("Mac Keychain")
        } footer: {
            if original != nil && needsPassword {
                Text(
                    "If you change the account identity or server, reenter the credentials to confirm the new destination."
                )
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !errorText.isEmpty {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Label("Save to Keychain without signing in.", systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if model.busy { ProgressView().controlSize(.small).accessibilityLabel("Saving") }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save account", action: submit)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.disabled(model.busy).padding(.horizontal, 20).padding(.vertical, 16)
    }

    private func clearPasswords() {
        password = ""
        outgoing = ""
        customSMTP = false
    }

    func submit() {
        var cleaned = draft.normalized()
        if !cleaned.allowSend && cleaned.kind == .custom && original?.smtpHost.isEmpty != false {
            cleaned.smtpHost = ""
            cleaned.smtpLogin = ""
        }
        if cleaned.needsCloudLogin {
            focus = .imapLogin
            errorText = "Enter your primary iCloud Mail address as the IMAP username. Keep your custom address in Sender address."
            return
        }
        if cleaned.needsCloudSMTP || (cleaned.allowSend && cleaned.kind == .icloud && !cleaned.smtpUser.contains("@")) {
            focus = .smtpLogin
            errorText = "Use your full iCloud address as the SMTP username."
            return
        }
        do {
            try cleaned.validate()
            if needsPassword && customSMTP && !cleaned.smtpHost.isEmpty && outgoing.isEmpty {
                focus = .smtpPassword
                errorText = "Enter your separate SMTP password."
                return
            }
            let secrets =
                needsPassword
                ? MailSecrets(
                    password: password, smtpPassword: customSMTP && !cleaned.smtpHost.isEmpty ? outgoing : "")
                : nil
            try secrets?.validate(for: cleaned)
            errorText = ""
            Task {
                if let issue = await model.save(cleaned, secrets) {
                    errorText = issue
                } else {
                    dismiss()
                    model.openAccount(cleaned)
                }
            }
        } catch {
            errorText = model.message(error)
            switch error as? AccountStoreError {
            case .invalidAccount: focus = .name
            case .invalidIdentity, .duplicate: focus = .email
            case .invalidPassword: focus = .password
            case .invalidServer where cleaned.kind == .custom:
                focus = cleaned.imapHost.isEmpty || !cleaned.allowSend ? .incoming : .outgoing
            default: break
            }
        }
    }
}
