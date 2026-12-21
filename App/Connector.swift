import Security
import SwiftUI

struct LocalResult: Decodable {
    let tools: [String]
    let sources: Int
    let lines: [String]
    let more: Bool
}

enum LocalCheck {
    struct Request: Encodable {
        let mode: String
        var account: MailAccount?
        var password: String?
        var key: String?
        var query: String?
    }
    static func run(_ request: Request) -> LocalResult? {
        let bundle = Bundle.main.bundleURL
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let signedApp = code,
            SecStaticCodeCheckValidity(signedApp, [], nil) == errSecSuccess
        else { return nil }
        let p = Process()
        let input = Pipe()
        let output = Pipe()
        p.executableURL = bundle.appendingPathComponent("Contents/Resources/DotMCP/DotMCP")
        p.arguments = []
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8"]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        do {
            var bytes = try JSONEncoder().encode(request)
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            guard bytes.count < 65536 else { return nil }
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                return nil
            }
            try p.run()
            let timeout = DispatchWorkItem { if p.isRunning { Darwin.kill(p.processIdentifier, SIGKILL) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: timeout)
            defer { timeout.cancel() }
            try input.fileHandleForWriting.write(contentsOf: bytes)
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 && data.count < 100000 else { return nil }
            return try JSONDecoder().decode(LocalResult.self, from: data)
        } catch {
            if p.isRunning { p.terminate() }
            return nil
        }
    }
}

@MainActor final class GatewayHealth: ObservableObject {
    @Published private(set) var checking = false
    @Published private(set) var report: LocalResult?
    @Published private(set) var failed = false
    var status: String { checking ? "Checking…" : failed ? "Failed" : report == nil ? "Waiting" : "Ready" }
    func check() {
        guard !checking else { return }
        checking = true
        Task {
            let result = await Task.detached(priority: .utility) { LocalCheck.run(.init(mode: "check")) }
                .value
            if let result, result.sources == 3, result.tools.count == 11, result.lines.isEmpty {
                report = result
            } else {
                report = nil
            }
            failed = report == nil
            checking = false
        }
    }
    #if SCREENSHOTS
        func preview() {
            report = LocalResult(
                tools: [
                    "list_accounts", "system_status", "list_folders", "search_mail", "read_mail",
                    "prepare_files", "read_attachment", "send_email", "list_whatsapp_chats", "read_whatsapp",
                    "search_whatsapp",
                ], sources: 3, lines: [], more: false)
        }
    #endif
}

struct ConnectorPage: View {
    @EnvironmentObject var model: Center
    @EnvironmentObject var wa: WhatsAppController
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject var health: GatewayHealth
    @State private var result: LocalResult?
    @State private var selection = ""
    @State private var query = ""
    @State private var busy = false
    @State private var failed = false
    @State private var generation = UUID()
    private var accounts: [MailAccount] { model.accounts.filter { $0.enabled } }
    private var canSearch: Bool {
        !busy && !selection.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && query.count <= 120
    }
    private var checkDetail: String {
        if health.checking { return "Testing the local server with sample data…" }
        if health.failed { return "Check your installation and try again." }
        if let report = health.report {
            return "\(report.tools.count) tools checked with \(report.sources) sample sources."
        }
        return "Run the check with sample data. No credentials required."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Panel {
                HStack(spacing: 12) {
                    InlineRow(icon: Page.connector.icon, title: "Built-in MCP server", subtitle: checkDetail)
                    if health.checking {
                        ProgressView().controlSize(.small).accessibilityLabel("Checking local server")
                    } else if health.report != nil || health.failed {
                        Badge(
                            text: health.failed ? "Failed" : "Passed",
                            color: health.failed ? .red : Paint.active)
                    }
                    Button(health.report == nil ? "Run check" : "Run again") { health.check() }
                        .disabled(busy || health.checking)
                }.padding(16)
                if let report = health.report, !health.checking {
                    Divider().padding(.leading, 64)
                    DisclosureGroup("Local tools") {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)],
                            alignment: .leading, spacing: 8
                        ) {
                            ForEach(report.tools, id: \.self) { tool in
                                Text(verbatim: tool).font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }.padding(.top, 12)
                    }.padding(.leading, 48).padding(16)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "Search on this Mac")
                Panel {
                    if accounts.isEmpty && !wa.online {
                        HStack(spacing: 12) {
                            InlineRow(
                                icon: "magnifyingglass", title: "No active sources",
                                subtitle: "Add a mailbox or link WhatsApp to try a search.")
                            Button("Email…") { model.page = .accounts }
                            Button("WhatsApp…") { model.page = .whatsapp }
                        }.padding(16)
                    } else {
                        searchForm
                        if let result {
                            Divider()
                            searchResults(result).padding(16).privacySensitive()
                        } else if failed {
                            Divider()
                            Label {
                                Text("Check your access to this source and try again.")
                            } icon: {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                            }.padding(16)
                        }
                    }
                }
            }

            Panel {
                HStack(spacing: 12) {
                    InlineRow(
                        icon: "network", title: "ChatGPT connection",
                        subtitle: "Review the tunnel, paired conversation and sharing permissions.")
                    Button("Manage") { model.page = .setup }
                }.padding(16)
            }
        }
        .onChange(of: selection) { _, _ in
            result = nil
            query = ""
            failed = false
        }
        .onChange(of: query) { _, _ in
            result = nil
            failed = false
        }
        .onChange(of: wa.online) { _, _ in reset() }
        .onChange(of: model.accounts) { _, _ in reset() }
        .onChange(of: phase) { _, value in if value != .active { reset() } }
        .onDisappear { reset() }
    }

    private var searchForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Picker("Source", selection: $selection) {
                    Text("Choose source").tag("")
                    ForEach(accounts) { account in
                        Text(verbatim: account.name).tag(account.id.uuidString)
                    }
                    if wa.online { Text("WhatsApp").tag("whatsapp") }
                }.labelsHidden().frame(width: 156).privacySensitive()
                TextField(
                    selection.isEmpty
                        ? "Search" : selection == "whatsapp" ? "Chat, sender or message" : "Subject in Inbox",
                    text: $query
                ).textFieldStyle(.roundedBorder).privacySensitive()
                    .onSubmit { search() }.disabled(selection.isEmpty)
                if busy {
                    ProgressView().controlSize(.small).accessibilityLabel("Searching")
                }
                Button("Search") { search() }.buttonStyle(Primary()).disabled(!canSearch)
            }.controlSize(.large).disabled(busy)
            if query.count > 120 {
                Label("Keep your search to 120 characters or fewer.", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
            } else {
                Text("Read-only preview of up to 10 results. Nothing is sent to ChatGPT.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.padding(16)
    }

    private func searchResults(_ response: LocalResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if response.lines.isEmpty {
                Label("No matches on the first page.", systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary)
            }
            ForEach(response.lines.indices, id: \.self) { index in
                if index > 0 { Divider() }
                Text(verbatim: response.lines[index]).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if response.more {
                Text("Narrow your search to see other matches.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func reset() {
        generation = UUID()
        selection = ""
        query = ""
        result = nil
        busy = false
        failed = false
    }
    private func search() {
        guard canSearch else { return }
        let token = UUID()
        generation = token
        busy = true
        result = nil
        failed = false
        let chosen = accounts.first { $0.id.uuidString == selection }
        let text = query
        let source = selection
        Task {
            defer { if generation == token { busy = false } }
            let request: LocalCheck.Request
            do {
                if source == "whatsapp" {
                    request = .init(mode: "whatsapp", key: try wa.gatewayKey(), query: text)
                } else if let account = chosen {
                    try account.validate()
                    let secret = try await Task.detached { try AccountStore().secrets(for: account) }.value
                    request = .init(mode: "mail", account: account, password: secret.password, query: text)
                } else {
                    failed = true
                    return
                }
                guard generation == token else { return }
                let payload = request
                let response = await Task.detached { LocalCheck.run(payload) }.value
                guard generation == token else { return }
                failed = response == nil
                result = response
                model.record(
                    failed ? "Local MCP check failed" : "Local search completed", Page.connector.icon)
            } catch { if generation == token { failed = true } }
        }
    }
}
