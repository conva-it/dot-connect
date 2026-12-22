import SwiftUI

struct MailAccess: View {
    @EnvironmentObject private var remote: RemoteCenter
    @EnvironmentObject private var model: Center
    let item: MailAccount
    @State private var enable = false
    private var id: UUID { item.id }
    private var title: String { item.name }
    private var rule: MailRule? { remote.mailRules[id.uuidString] }
    private var send: Bool { item.allowSend }
    private var files: Bool { item.allowAttachments }
    private var wait: Bool { remote.mailBusy == id }
    private var status: String {
        if wait { return "Updating access…" }
        if !item.enabled { return "Resume this account before connecting it." }
        if remote.state != "ready" { return "Start the tunnel to manage sharing." }
        if !remote.paired { return "Pair a chat to share this mailbox." }
        if rule == nil { return "Only available on this Mac." }
        return "The paired chat can search and read every folder."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                InlineRow(icon: "sparkles", color: Paint.brand, title: "ChatGPT", subtitle: status)
                if wait {
                    ProgressView().controlSize(.small).accessibilityLabel("Updating access")
                } else if rule != nil {
                    Button("Disconnect") { remote.mailConsent(id, .deny) }
                        .disabled(remote.mailBusy != nil)
                        .help("Revoke the paired conversation’s access to this mailbox")
                } else if !remote.paired {
                    Button("Set up") { model.page = .setup }
                } else {
                    Button("Connect to ChatGPT") { enable = true }.buttonStyle(Primary())
                        .disabled(!remote.mailReady || !item.enabled || model.busy || model.checking == id)
                }
            }
            if let rule {
                if files {
                    Divider()
                    Toggle(isOn: Binding(get: { rule.files }, set: { remote.mailConsent(id, .files($0)) })) {
                        Text("Attachments on request").frame(maxWidth: .infinity, alignment: .leading)
                    }.disabled(remote.mailBusy != nil)
                }
                if send {
                    Divider()
                    sending(rule)
                } else {
                    Divider()
                    Text("To send from ChatGPT, edit this account, turn on Set up SMTP sending and reconnect. Then run the confirmation test here.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.toggleStyle(.switch).controlSize(.small).padding(16)
            .alert("Share \(title) with ChatGPT?", isPresented: $enable) {
                Button("Cancel", role: .cancel) {}
                Button("Verify and connect") { remote.mailConsent(id, .allow("", files)) }
            } message: {
                Text(
                    "Dot Connect will verify access without sending mail. The paired chat can search and read every folder\(files ? " and retrieve attachments on request" : ""). Results go to ChatGPT. Sending stays off."
                )
            }
    }

    private func sending(_ rule: MailRule) -> some View {
        SendPermissions(
            channel: title, isMail: true, tested: rule.tested, enabled: rule.send,
            direct: rule.directAllowed, ready: remote.mailReady, busy: remote.mailBusy != nil,
            prompt: "Use only Dot Connect. Call list_accounts and select account ID \(id.uuidString). Use prepare_email for a simulation to test@example.invalid with the exact subject “Confirmation test” and body “Simulation only”. No signature or attachments. After my approval call send_email with the exact test payload. Do not send real mail. Show only the status.",
            change: { remote.mailConsent(id, .writes($0)) },
            changeDirect: { remote.mailConsent(id, .direct($0, revision: rule.revision)) }
        ).id(id)
    }
}

struct MailNotice: View {
    @EnvironmentObject var remote: RemoteCenter
    var body: some View {
        if let issue = remote.mailNotice {
            Label(issue, systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
