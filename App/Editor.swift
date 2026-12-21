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
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Tile(symbol: draft.kind.symbol)
                VStack(alignment: .leading, spacing: 4) {
                    Text(original == nil ? "Add account" : "Edit account").font(.title2.bold())
                    Text("Save locally, then choose whether to share this account with ChatGPT.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(.horizontal, 22).padding(.vertical, 17)
            Divider()
            Form {
                Section {
                    Picker(
                        "Provider",
                        selection: Binding(
                            get: { draft.kind },
                            set: { kind in
                                kind.configure(&draft)
                                password = ""
                                outgoing = ""
                                customSMTP = false
                                errorText = ""
                            })
                    ) {
                        ForEach([Provider.icloud, .google, .custom]) { kind in
                            Text(kind == .custom ? "Other IMAP" : kind.title).tag(kind)
                        }
                    }.pickerStyle(.segmented)
                    TextField("Account name", text: $draft.name, prompt: Text("Work"))
                    TextField("Email address", text: $draft.email, prompt: Text(verbatim: "name@example.com"))
                }
                Section {
                    if draft.kind == .custom {
                        TextField("IMAP server", text: $draft.imapHost, prompt: Text("imap.example.com"))
                    } else {
                        LabeledContent("IMAP server", value: draft.imapHost)
                    }
                    TextField("IMAP username", text: $draft.login, prompt: Text("Same as email address"))
                } header: {
                    Text("Incoming mail · TLS 993")
                } footer: {
                    if draft.kind == .icloud {
                        Text("For custom domains, use your primary iCloud Mail address as the username.")
                    } else if draft.kind == .google {
                        Text("Use an app password. Accounts that require OAuth aren’t supported.")
                    } else {
                        Text("Enter your provider’s public server name. All connections use TLS.")
                    }
                }
                Section {
                    Toggle("Set up SMTP sending", isOn: $draft.allowSend)
                    if draft.allowSend {
                        if draft.kind == .custom {
                            TextField("SMTP server", text: $draft.smtpHost, prompt: Text("smtp.example.com"))
                            Picker("Port", selection: $draft.smtpPort) {
                                Text("465 · TLS").tag(465)
                                Text("587 · STARTTLS").tag(587)
                            }
                        } else {
                            LabeledContent("SMTP server", value: "\(draft.smtpHost) · \(draft.smtpPort)")
                        }
                        TextField(
                            "SMTP username", text: $draft.smtpLogin, prompt: Text("Same as IMAP username"))
                    }
                } header: {
                    Text("Outgoing mail")
                } footer: {
                    Text(
                        draft.allowSend
                            ? "Unless you enter a separate password, Dot Connect uses the IMAP password for outgoing mail as well."
                            : "You can set up sending later. Your provider may still allow the password to send mail."
                    )
                }
                Section {
                    if let original, !draft.normalized().requiresNewCredentials(comparedTo: original) {
                        Toggle("Replace credentials", isOn: $replace)
                    }
                    if needsPassword {
                        SecureField("IMAP password", text: $password, prompt: Text("App password"))
                        if draft.allowSend || (original != nil && !draft.smtpHost.isEmpty) {
                            Toggle("Use a different SMTP password", isOn: $customSMTP)
                            if customSMTP { SecureField("SMTP password", text: $outgoing) }
                        }
                    }
                    if draft.kind == .icloud {
                        Link(
                            "Manage Apple app-specific passwords",
                            destination: URL(string: "https://account.apple.com/")!)
                    } else if draft.kind == .google {
                        Link(
                            "Google app password help",
                            destination: URL(string: "https://support.google.com/accounts/answer/185833?hl=en")!
                        )
                    }
                } header: {
                    Text("Mac Keychain")
                } footer: {
                    Text(
                        original != nil && needsPassword
                            ? "If you change the account identity or servers, reenter the credentials to confirm the new destination."
                            : "Keychain stores your passwords. Saving doesn’t contact the server.")
                }
            }.formStyle(.grouped).disabled(model.busy)
                .onChange(of: draft.allowSend) { _, value in
                    if value && draft.kind == .icloud && !draft.login.isEmpty && !draft.login.contains("@")
                        && draft.smtpLogin.isEmpty
                    {
                        draft.smtpLogin = draft.email
                    }
                }
            if !errorText.isEmpty {
                Label(errorText, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).padding(10)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Save account", action: submit).buttonStyle(.borderedProminent).keyboardShortcut(
                    .defaultAction)
            }.disabled(model.busy).padding(.horizontal, 22).padding(.vertical, 15)
        }.background(Paint.canvas).frame(
            width: 554, height: min(660, (NSScreen.main?.visibleFrame.height ?? 800) - 96)
        )
        .interactiveDismissDisabled(model.busy)
        .onDisappear {
            password = ""
            outgoing = ""
        }
    }
    func submit() {
        var cleaned = draft.normalized()
        if !cleaned.allowSend && cleaned.kind == .custom && original?.smtpHost.isEmpty != false {
            cleaned.smtpHost = ""
            cleaned.smtpLogin = ""
        }
        if cleaned.allowSend && cleaned.kind == .icloud && !cleaned.smtpUser.contains("@") {
            errorText = "Use your full iCloud address as the SMTP username."
            return
        }
        do {
            try cleaned.validate()
            if needsPassword && customSMTP && !cleaned.smtpHost.isEmpty && outgoing.isEmpty {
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
        } catch { errorText = model.message(error) }
    }
}
