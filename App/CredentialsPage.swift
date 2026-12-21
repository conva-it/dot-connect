import SwiftUI

struct CredentialsPage: View {
    private enum StateOfVault { case loading, empty, saved, unavailable }
    @EnvironmentObject var remote: RemoteCenter
    private let store = TunnelCredentialStore.local
    @State private var state: StateOfVault = .loading
    @State private var identifier = ""
    @State private var key = ""
    @State private var restricted = false
    @State private var editing = false
    @State private var busy = false
    @State private var problem: String?
    @State private var confirmation: TunnelCredentialAction?
    @Environment(\.scenePhase) private var phase

    @EnvironmentObject private var model: Center
    private let tunnels = URL(string: "https://platform.openai.com/settings/organization/tunnels")!
    private let keys = URL(string: "https://platform.openai.com/settings/organization/api-keys")!

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Panel {
                keychain
                if state == .saved && !editing && !busy {
                    Divider().padding(.leading, 64)
                    HStack(spacing: 12) {
                        InlineRow(
                            icon: "network", title: "Private tunnel",
                            subtitle: remote.state == "ready"
                                ? (remote.paired
                                    ? "One conversation paired." : "Ready to pair a conversation.")
                                : "Manage your connection and pairing in ChatGPT.")
                        Button(remote.state == "ready" && remote.paired ? "Manage" : "Continue setup") {
                            model.page = .setup
                        }.buttonStyle(Primary())
                    }.padding(16)
                }
            }

            if state == .empty || editing {
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(title: editing ? "Replace credentials" : "OpenAI Platform")
                    Panel {
                        form
                    }.disabled(busy)
                }
            } else if state == .saved {
                HStack(spacing: 16) {
                    Text("OpenAI Platform").foregroundStyle(.secondary)
                    Link("Tunnels ↗", destination: tunnels)
                    Link("API keys ↗", destination: keys)
                }.font(.callout).padding(.leading, 3)
            }

            if let problem {
                Label {
                    Text(verbatim: problem)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await refresh() }
        .onChange(of: identifier) { _, _ in problem = nil }
        .onChange(of: key) { _, _ in problem = nil }
        .onChange(of: phase) { _, value in
            if value == .background { reset() }
        }
        .onDisappear { reset() }
        .alert(item: $confirmation) { action in
            let proceed: () -> Void = { apply(action) }
            switch action {
            case .create:
                return Alert(
                    title: Text("Save credentials on this Mac?"),
                    message: Text("Keychain will store the ID and key. The tunnel will stay off."),
                    primaryButton: .default(Text("Save"), action: proceed),
                    secondaryButton: .cancel(Text("Cancel")))
            case .replace:
                return Alert(
                    title: Text("Replace both credentials?"),
                    message: Text(
                        "This stops the tunnel and removes the pairing. The previous key stays active on OpenAI until you revoke it."
                    ),
                    primaryButton: .destructive(Text("Replace"), action: proceed),
                    secondaryButton: .cancel(Text("Cancel")))
            case .remove:
                return Alert(
                    title: Text("Remove credentials from this Mac?"),
                    message: Text(
                        "This stops the tunnel and removes the pairing, ID and key from this Mac. The tunnel and key stay on OpenAI."
                    ),
                    primaryButton: .destructive(Text("Remove"), action: proceed),
                    secondaryButton: .cancel(Text("Cancel")))
            }
        }
    }

    private var keychain: some View {
        HStack(spacing: 12) {
            InlineRow(icon: "key.fill", title: "Mac Keychain", subtitle: storageDetail)
            if busy || state == .loading {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(busy ? "Updating credentials" : "Checking credentials")
            } else if state == .unavailable {
                Button("Try again") { Task { await refresh() } }
            } else if state == .saved && !editing {
                Button("Replace…") {
                    reset()
                    editing = true
                }
                Menu {
                    Button("Remove credentials…", role: .destructive) { confirmation = .remove }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("More credential actions").help("More credential actions")
            }
        }.padding(16)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Tunnel ID").font(.headline)
                    Spacer()
                    Link("Open Tunnels ↗", destination: tunnels).font(.callout)
                }
                DotSecretField("Full tunnel ID", text: $identifier)
                    .accessibilityLabel("Tunnel ID").privacySensitive()
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Runtime API key").font(.headline)
                    Spacer()
                    Link("Open API keys ↗", destination: keys).font(.callout)
                }
                DotSecretField("Dedicated runtime key", text: $key)
                    .accessibilityLabel("Runtime API key").privacySensitive()
            }
            Toggle("I’ve restricted this key to Tunnels → Read and Use.", isOn: $restricted)
                .toggleStyle(.checkbox).controlSize(.regular)
            Divider()
            HStack(spacing: 12) {
                Text("Dot Connect checks the format locally. It can’t verify permissions.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if editing || !identifier.isEmpty || !key.isEmpty || restricted {
                    Button("Cancel") { reset() }.controlSize(.regular)
                }
                Button(editing ? "Replace…" : "Save…") { validate() }
                    .buttonStyle(Primary())
                    .disabled(identifier.isEmpty || key.isEmpty || !restricted)
            }
        }.textFieldStyle(.roundedBorder).controlSize(.large).padding(16)
    }

    private var storageDetail: String {
        switch state {
        case .loading: return "Checking…"
        case .empty: return "Save a tunnel ID and key on this Mac. The tunnel stays off until you start it."
        case .saved: return "Tunnel ID and key saved on this Mac. Manage key permissions in OpenAI Platform."
        case .unavailable: return "Unlock Keychain and try again."
        }
    }

    private func reset() {
        identifier = ""
        key = ""
        restricted = false
        editing = false
        confirmation = nil
        problem = nil
    }

    private func validate() {
        do {
            try TunnelCredentialStore.validate(identifier: identifier, key: key, restricted: restricted)
            confirmation = editing ? .replace : .create
        } catch TunnelCredentialError.identifier {
            problem = "Enter the full tunnel ID, including the tunnel_ prefix."
        } catch {
            problem = "Enter the full runtime key without spaces or masked characters."
        }
    }

    private func refresh() async {
        guard !busy else { return }
        state = .loading
        do {
            state = try await store.exists() ? .saved : .empty
        } catch {
            state = .unavailable
        }
    }

    private func apply(_ action: TunnelCredentialAction) {
        guard !busy else { return }
        remote.stop()
        let id = identifier
        let secret = key
        let accepted = restricted
        busy = true
        reset()
        Task {
            defer { remote.refresh() }
            do {
                try await store.perform(
                    action, identifier: id, key: secret, restricted: accepted, confirmed: true)
                state = action == .remove ? .empty : .saved
                busy = false
            } catch {
                busy = false
                await refresh()
                problem = "Couldn’t save this change. Check Keychain and try again."
            }
        }
    }
}
