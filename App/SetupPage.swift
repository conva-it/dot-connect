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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Panel {
                HStack(spacing: 12) {
                    InlineRow(
                        icon: "network", title: "Private tunnel",
                        subtitle: remote.enabled
                            ? "Starts when you open Dot Connect." : "Connect this Mac to ChatGPT.")
                    if remote.state == "starting" { ProgressView().controlSize(.small) }
                    Badge(text: channelStatus, color: ready ? Paint.active : .secondary)
                    if running {
                        Button("Stop") {
                            clear()
                            remote.stop()
                        }
                    } else if remote.saved {
                        Button(remote.state == "failed" ? "Try again" : "Start") { remote.start() }
                            .buttonStyle(Primary())
                    }
                }.padding(17)
                if !remote.saved && !running {
                    Divider().padding(.leading, 66)
                    tunnelSetup
                } else if !running {
                    HStack {
                        Text("After you start it, the tunnel will reopen with Dot Connect.")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Revoke access…", role: .destructive) { askRevoke = true }
                        Button("Tunnel key") { model.page = .credentials }
                    }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 17).padding(.bottom, 14)
                }
                if let notice = remote.notice {
                    Divider().padding(.leading, 66)
                    Text(verbatim: notice).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(17)
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                SectionTitle(title: "ChatGPT access")
                Panel {
                    HStack(spacing: 12) {
                        InlineRow(
                            icon: "bubble.left.and.bubble.right.fill", color: Paint.active,
                            title: "WhatsApp on this Mac",
                            subtitle: wa.online
                                ? "Individual and group chats are available locally."
                                : (wa.linked
                                    ? "Resume WhatsApp to use it on this Mac."
                                    : "Scan a QR code to link your phone."))
                        Button(wa.online ? "Manage" : wa.linked ? "Open WhatsApp" : "Link…") {
                            model.page = .whatsapp
                        }
                    }.padding(17)
                    Divider().padding(.leading, 66)
                    HStack {
                        InlineRow(
                            icon: "envelope.fill", color: Paint.blue, title: "Email",
                            subtitle: remote.mailRules.isEmpty
                                ? "Choose which mailboxes to share."
                                : (remote.mailRules.count == 1
                                    ? "One mailbox connected" : "\(remote.mailRules.count) mailboxes connected")
                        )
                        Button("Accounts") { model.page = .accounts }
                    }.padding(17)
                    Divider().padding(.leading, 66)
                    if remote.paired {
                        HStack(spacing: 12) {
                            InlineRow(
                                icon: "person.badge.key", title: "Paired chat",
                                subtitle: "Only the paired conversation has access to shared sources.")
                            Button("Revoke…", role: .destructive) { askRevoke = true }
                        }.padding(17)
                        Divider().padding(.leading, 66)
                        HStack {
                            InlineRow(
                                icon: "lock.shield", title: "Share WhatsApp with ChatGPT",
                                subtitle:
                                    "The paired chat can read individual and group messages while WhatsApp is online."
                            )
                            Toggle(
                                "Share WhatsApp",
                                isOn: Binding(get: { remote.whatsAppAllowed }, set: remote.allowWhatsApp)
                            )
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                            .disabled(!wa.linked || remote.deviceBusy)
                        }.padding(17)
                        if remote.whatsAppAllowed {
                            Divider().padding(.leading, 66)
                            SetupSending(writer: wa.writer)
                        }
                    } else if ready {
                        pairing
                    } else {
                        InlineRow(
                            icon: "person.badge.key", title: "Pair a chat",
                            subtitle: "Start the tunnel to install the private plugin and pair a chat."
                        ).padding(17)
                    }
                }
            }

            if remote.paired {
                HStack(spacing: 8) {
                    Link("ChatGPT plugins ↗", destination: plugins)
                    Text("Refresh Dot Connect in ChatGPT if tools are missing.")
                        .foregroundStyle(.secondary)
                }.font(.callout).padding(.leading, 3)
            }
            if health.failed {
                HStack {
                    Label("The local server check failed.", systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("Check") { model.page = .connector }
                }
            }
        }
        .onDisappear { clear() }
        .onChange(of: phase) { _, state in if state != .active { clear() } }
        .onChange(of: remote.pending) { _, _ in code = "" }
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

    private var tunnelSetup: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Create a dedicated tunnel").font(.headline)
                Spacer()
                Link("Open Tunnels ↗", destination: platform)
            }
            Text(
                "In OpenAI Platform, choose Create tunnel. Allow only your ChatGPT workspace, then create a dedicated runtime key."
            )
            .fixedSize(horizontal: false, vertical: true)
            Button("Enter tunnel ID and key…") { model.page = .credentials }.buttonStyle(Primary())
        }.font(.callout).padding(17)
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(remote.pending ? "Confirm pairing" : "Pair a chat").font(.headline)
                Spacer()
                Link("ChatGPT plugins ↗", destination: plugins)
            }
            if remote.pending {
                Text(
                    "If you requested this pairing, enter the six digits within three minutes. You choose which sources to share after pairing."
                )
                .fixedSize(horizontal: false, vertical: true)
                HStack {
                    SecureField("Six-digit code", text: $code).textFieldStyle(.roundedBorder)
                        .controlSize(.large).privacySensitive().accessibilityLabel("Six-digit pairing code")
                    Button("Pair") {
                        guard validCode, remote.pending, ready else { return }
                        let value = code
                        code = ""
                        remote.pair(value)
                    }.buttonStyle(Primary()).disabled(!validCode)
                }
            } else {
                DisclosureGroup("Install Dot Connect as a private plugin", isExpanded: $showInstructions) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. In ChatGPT plugins, choose + → Add custom MCP server.")
                        Text(
                            "2. Name it Dot Connect. Under Connection, choose Tunnel and select the new tunnel."
                        )
                        Text(
                            "3. Choose No authentication only for this private tunnel. Choose Create as a plugin, then Install if prompted."
                        )
                    }.fixedSize(horizontal: false, vertical: true).padding(.top, 5)
                }
                Text("In the chat you want to pair, select @Dot Connect and send this prompt.")
                    .fixedSize(horizontal: false, vertical: true)
                SetupPrompt(
                    text:
                        "Use Dot Connect in this chat. Call dot_connect directly and show me only the six-digit code."
                )
            }
        }.font(.callout).padding(17)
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
        }.padding(11).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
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
        remote.state == "ready" && remote.paired && wa.online && writer.enabled && writer.pending != .permission
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                InlineRow(
                    icon: "paperplane", title: "Send WhatsApp messages with confirmation",
                    subtitle: "Text only, in existing one-to-one chats with a verifiable number.")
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
                Text(
                    "Set ChatGPT to ask for approval before every change. Send this prompt and approve the test once. The test won’t send a message."
                )
                .fixedSize(horizontal: false, vertical: true)
                SetupPrompt(
                    text:
                        #"Use Dot Connect. Call only send_whatsapp with these exact arguments {"name":"Test","phone":"+12025550123","text":"Simulation only","draft":"test"}"#
                )
            } else if remote.confirmedTest {
                Label("Test received", systemImage: "checkmark.circle.fill").foregroundStyle(Paint.active)
                if !wa.online || !writer.enabled {
                    Button("Enable sending in WhatsApp settings…") { model.page = .whatsapp }.buttonStyle(.link)
                }
            }
            if blocked {
                Text("Check your connection and WhatsApp permissions on this Mac.").foregroundStyle(.secondary)
            }
        }.font(.callout).padding(17)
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
