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

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Panel {
                HStack {
                    InlineRow(
                        icon: "network", color: .indigo, title: "OpenAI tunnel",
                        subtitle:
                            "After saving, open ChatGPT in the sidebar to start the tunnel and pair a chat.")
                    Badge(text: remote.state == "ready" ? "Online" : "Local")
                }.padding(17)
                Divider().padding(.leading, 66)
                HStack {
                    InlineRow(icon: "key.fill", title: "Mac Keychain", subtitle: storageDetail)
                    if busy || state == .loading {
                        ProgressView().controlSize(.small)
                    } else if state == .unavailable {
                        Button("Try again") { Task { await refresh() } }
                    } else if state == .saved && !editing {
                        Button("Remove…", role: .destructive) { confirmation = .remove }
                        Button("Replace…") {
                            reset()
                            editing = true
                        }
                    }
                }.padding(17)
            }

            if state == .empty || editing {
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(title: editing ? "New credentials" : "Tunnel credentials")
                    Panel {
                        VStack(alignment: .leading, spacing: 16) {
                            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                                GridRow {
                                    Text("Tunnel ID")
                                    SecureField("Full tunnel ID", text: $identifier)
                                        .accessibilityLabel("Tunnel ID")
                                }
                                GridRow {
                                    Text("API key")
                                    SecureField("Dedicated runtime key", text: $key)
                                        .accessibilityLabel("Runtime API key")
                                }
                            }.textFieldStyle(.roundedBorder).controlSize(.large).privacySensitive()

                            Toggle("I’ve restricted this key to Tunnels → Read and Use.", isOn: $restricted)
                                .toggleStyle(.checkbox)
                            Divider()
                            HStack(spacing: 12) {
                                Text("Dot Connect checks the format locally. It can’t verify permissions.")
                                    .font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                if editing || !identifier.isEmpty || !key.isEmpty || restricted {
                                    Button("Cancel") { reset() }
                                }
                                Button(editing ? "Replace…" : "Save…") { validate() }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(identifier.isEmpty || key.isEmpty || !restricted)
                            }.controlSize(.large)
                        }.padding(17)
                    }.disabled(busy)
                }
            }

            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 18) {
                Text("OpenAI Platform").foregroundStyle(.secondary)
                Link(destination: URL(string: "https://platform.openai.com/settings/organization/tunnels")!) {
                    Label("Tunnels", systemImage: "arrow.up.right")
                }
                Link(destination: URL(string: "https://platform.openai.com/settings/organization/api-keys")!) {
                    Label("API keys", systemImage: "arrow.up.right")
                }
            }.font(.callout)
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

    private var storageDetail: String {
        switch state {
        case .loading: return "Checking…"
        case .empty: return "No credentials saved yet."
        case .saved: return "Saved on this Mac. Check permissions in OpenAI Platform."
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
