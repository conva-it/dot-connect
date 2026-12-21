import SwiftUI

struct SetupPage: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var wa: WhatsAppController
    @EnvironmentObject private var remote: RemoteCenter
    @EnvironmentObject private var health: GatewayHealth
    @Environment(\.scenePhase) private var phase

    @State private var code = ""
    @State private var askRevoke = false
    @State private var showInstructions = true

    private let platform = URL(string: "https://platform.openai.com/settings/organization/tunnels")!
    private let plugins = URL(string: "https://chatgpt.com/plugins")!
    private var ready: Bool { remote.state == "ready" }
    private var running: Bool { ready || remote.state == "starting" || remote.state == "offline" }
    private var validCode: Bool { code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) } }
    private var channelStatus: String {
        switch remote.state {
        case "starting": return "Starting"
        case "ready": return "Online"
        case "offline": return "Offline"
        case "failed": return "Failed"
        default: return remote.saved ? "Stopped" : "Set up"
        }
    }

    private var mailboxDetail: String {
        switch remote.mailRules.count {
        case 0: return "Choose which mailboxes to share with this chat."
        case 1: return "One mailbox shared. Manage access per account."
        default: return "\(remote.mailRules.count) mailboxes shared. Manage access per account."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if health.failed {
                HStack {
                    Label("Local server check failed", systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("Open diagnostics") { model.page = .connector }
                }
            }

            Panel {
                connection
                if let notice = remote.notice {
                    separator
                    Label {
                        Text(verbatim: notice)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .padding(16)
                }
                if remote.paired {
                    separator
                    HStack(spacing: 12) {
                        InlineRow(
                            icon: "person.badge.key", title: "Paired conversation",
                            subtitle: "Only this chat can use the sources you share.")
                        Button("Revoke…", role: .destructive) { askRevoke = true }
                    }.padding(16)
                } else if remote.saved && !running {
                    separator
                    HStack(spacing: 12) {
                        Button("Manage key") { model.page = .credentials }
                        Spacer()
                        Button("Revoke access…", role: .destructive) { askRevoke = true }
                            .disabled(remote.revoking)
                    }.padding(16)
                }
            }

            if remote.paired {
                sources
                HStack(spacing: 8) {
                    Text("Missing tools? Refresh Dot Connect in")
                        .foregroundStyle(.secondary)
                    Link("ChatGPT plugins ↗", destination: plugins)
                }.font(.callout).padding(.leading, 3)
            } else if ready {
                pairing
            } else if !remote.saved && !running {
                tunnelSetup
            } else {
                Label(
                    "Once online, you can pair a chat or resume an existing connection.",
                    systemImage: "bubble.left"
                )
                .font(.callout).foregroundStyle(.secondary)
            }
        }
        .onDisappear { clear() }
        .onChange(of: phase) { _, state in if state != .active { clear() } }
        .onChange(of: remote.pending) { _, _ in clear() }
        .onChange(of: remote.state) { _, _ in clear() }
        .alert("Revoke ChatGPT access?", isPresented: $askRevoke) {
            Button("Cancel", role: .cancel) {}
            Button("Revoke", role: .destructive) { remote.revoke() }
        } message: {
            Text(
                "This stops the tunnel and disconnects the chat from all mailboxes and WhatsApp. You’ll need to pair again."
            )
        }
    }

    private var separator: some View { Divider().padding(.leading, 64) }

    private var connection: some View {
        HStack(spacing: 12) {
            InlineRow(
                icon: "network", title: "Private tunnel",
                subtitle: remote.enabled
                    ? "Starts automatically when you open Dot Connect."
                    : remote.saved
                        ? "Starting the tunnel also enables it when Dot Connect opens."
                        : "Connect this Mac to one ChatGPT conversation.")
            if remote.state == "starting" || remote.revoking {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(remote.revoking ? "Revoking access" : "Starting tunnel")
            }
            if remote.saved || running {
                Badge(text: channelStatus, color: ready ? Paint.active : .secondary)
            }
            if running {
                Button("Stop") {
                    clear()
                    remote.stop()
                }.help("Stop the tunnel and turn off automatic startup")
            } else if remote.saved {
                Button(remote.state == "failed" ? "Try again" : "Start") { remote.start() }
                    .buttonStyle(Primary()).disabled(remote.revoking)
            }
        }.padding(16)
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Access from this chat")
            Panel {
                HStack(spacing: 12) {
                    InlineRow(
                        icon: "envelope.fill", color: Paint.blue, title: "Email", subtitle: mailboxDetail)
                    Button("Accounts") { model.page = .accounts }
                }.padding(16)
                separator
                HStack(spacing: 12) {
                    InlineRow(
                        icon: "bubble.left.and.bubble.right.fill", color: Paint.active,
                        title: "Share WhatsApp",
                        subtitle: wa.linked
                            ? "Allow this chat to read individual and group messages while WhatsApp is online."
                            : "Link your phone before sharing chats.")
                    Button(wa.online ? "Manage" : wa.linked ? "Resume…" : "Link…") {
                        model.page = .whatsapp
                    }
                    if remote.deviceBusy {
                        ProgressView().controlSize(.small).accessibilityLabel("Updating permission")
                    }
                    Toggle(
                        "Share WhatsApp",
                        isOn: Binding(
                            get: { remote.whatsAppAllowed }, set: remote.allowWhatsApp)
                    )
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(!wa.linked || remote.deviceBusy)
                }.padding(16)
                if remote.whatsAppAllowed {
                    separator
                    SetupSending(writer: wa.writer)
                }
            }
        }
    }

    private var tunnelSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Connect ChatGPT")
            Panel {
                HStack(spacing: 12) {
                    InlineRow(
                        icon: "1.circle", title: "Create a tunnel",
                        subtitle: "In OpenAI Platform, allow only your ChatGPT workspace.")
                    Link("Open Tunnels ↗", destination: platform)
                }.padding(16)
                separator
                HStack(spacing: 12) {
                    InlineRow(
                        icon: "2.circle", title: "Save the tunnel ID and key",
                        subtitle: "Use a dedicated runtime key with Tunnels → Read and Use only.")
                    Button("Enter credentials…") { model.page = .credentials }.buttonStyle(Primary())
                }.padding(16)
                separator
                InlineRow(
                    icon: "3.circle", title: "Pair a conversation",
                    subtitle:
                        "Return here to start the tunnel and install your private plugin. You choose what to share after pairing."
                ).padding(16)
            }
        }
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(title: remote.pending ? "Confirm pairing" : "Pair a chat")
                Spacer()
                Link("ChatGPT plugins ↗", destination: plugins).font(.callout)
            }
            Panel {
                VStack(alignment: .leading, spacing: 16) {
                    if remote.pending {
                        Text(
                            "Only enter the six digits if you requested this pairing. The code expires after three minutes."
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 12) {
                            DotSecretField("Six-digit code", text: $code)
                                .textFieldStyle(.roundedBorder).controlSize(.large)
                                .privacySensitive().accessibilityLabel("Six-digit pairing code")
                                .onSubmit(confirmPairing)
                            Button("Pair", action: confirmPairing)
                                .buttonStyle(Primary()).disabled(!validCode)
                        }
                        Label("You choose which sources to share after pairing.", systemImage: "lock")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        DisclosureGroup(
                            "Install Dot Connect as a private plugin", isExpanded: $showInstructions
                        ) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("1. In ChatGPT plugins, choose + → Add custom MCP server.")
                                Text(
                                    "2. Name it Dot Connect. Under Connection, choose Tunnel and select the new tunnel."
                                )
                                Text(
                                    "3. Choose No authentication only for this private tunnel. Choose Create as a plugin, then Install if prompted."
                                )
                            }.fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(.secondary).padding(.top, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Divider()
                        Text("Select @Dot Connect in the chat you want to pair and send this prompt.")
                            .fixedSize(horizontal: false, vertical: true)
                        SetupPrompt(
                            text:
                                "Use Dot Connect in this chat. Call dot_connect directly and show me only the six-digit code."
                        )
                    }
                }.padding(16)
            }
        }
    }

    private func confirmPairing() {
        guard validCode, remote.pending, ready else { return }
        let value = code
        clear()
        remote.pair(value)
    }

    private func clear() {
        code = ""
    }
}

private struct SetupPrompt: View {
    let text: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(text, forType: .string)
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            }.fixedSize().buttonStyle(.borderless)
        }.padding(12).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copied = false
            }
    }
}

private struct SetupSending: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var remote: RemoteCenter
    @EnvironmentObject private var wa: WhatsAppController
    @ObservedObject var writer: WAWriter
    @State private var askWrites = false
    @State private var blocked = false
    private var ready: Bool {
        remote.state == "ready" && remote.paired && wa.online && writer.enabled
            && writer.pending != .permission
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                InlineRow(
                    icon: "paperplane", title: "Send WhatsApp messages",
                    subtitle:
                        "Require approval in ChatGPT for each text to an existing one-to-one chat with a verified number."
                )
                Toggle(
                    "Allow sending from ChatGPT",
                    isOn: Binding(
                        get: { remote.writes },
                        set: { value in
                            if value { askWrites = true } else { remote.setWrites(false) }
                        })
                ).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .disabled(!remote.writes && !(ready && remote.confirmedTest))
            }
            if !remote.confirmedTest && remote.paired && remote.state == "ready" {
                DisclosureGroup("Run a confirmation test") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(
                            "Set ChatGPT to ask for approval before every change. Send this prompt and approve the test once. The test won’t send a message."
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        SetupPrompt(
                            text:
                                #"Use Dot Connect. Call only send_whatsapp with these exact arguments {"name":"Test","phone":"+12025550123","text":"Simulation only","draft":"test"}"#
                        )
                    }.padding(.top, 8)
                }.padding(.leading, 48)
            } else if remote.confirmedTest {
                HStack(spacing: 12) {
                    Label("Test received", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Paint.active)
                    Spacer()
                    if !wa.online || !writer.enabled {
                        Button("Enable sending in WhatsApp…") { model.page = .whatsapp }
                            .buttonStyle(.link)
                    }
                }.padding(.leading, 48)
            }
            if blocked {
                Text("Check your connection and WhatsApp permissions on this Mac.").foregroundStyle(
                    .secondary)
            }
        }.font(.callout).padding(16)
            .alert("Allow ChatGPT to send WhatsApp messages?", isPresented: $askWrites) {
                Button("Cancel", role: .cancel) {}
                Button("Enable sending") {
                    guard ready, remote.confirmedTest, wa.canSendRemotely else {
                        blocked = true
                        return
                    }
                    blocked = false
                    remote.setWrites(true)
                }
            } message: {
                Text(
                    "Enable this only if ChatGPT requested approval during the test. Require approval for every send and review the number and text. This Mac cannot independently verify your click."
                )
            }
    }
}
