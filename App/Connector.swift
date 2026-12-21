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
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { return nil }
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
            let result = await Task.detached(priority: .utility) { LocalCheck.run(.init(mode: "check")) }.value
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
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "ChatGPT")
            Panel {
                HStack {
                    InlineRow(
                        icon: "sparkles", color: .indigo, title: "Dot Connect",
                        subtitle: "Manage the private tunnel and choose what the paired chat can access.")
                    Button("Manage") { model.page = .setup }
                }.padding(17)
            }.padding(.bottom, 12)
            SectionTitle(title: "Local diagnostics")
            Panel {
                HStack {
                    InlineRow(
                        icon: Page.connector.icon, title: "Built-in MCP server",
                        subtitle: health.failed
                            ? "The check failed. Verify your installation."
                            : "Dot Connect runs a startup check with three sample sources.")
                    if health.checking { ProgressView().controlSize(.small) }
                    Button("Run again") { health.check() }.disabled(busy || health.checking)
                }.padding(17)
                if let report = health.report {
                    Divider().padding(.leading, 66)
                    DisclosureGroup {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)],
                            alignment: .leading, spacing: 8
                        ) {
                            ForEach(report.tools, id: \.self) {
                                Text($0).font(.system(.caption, design: .monospaced))
                            }
                        }.padding(.top, 12)
                    } label: {
                        Label("\(report.tools.count) tools checked", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Paint.active)
                    }.padding(17)
                }
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Search on this Mac")
            Panel {
                if accounts.isEmpty && !wa.online {
                    HStack {
                        InlineRow(
                            icon: "magnifyingglass", title: "No active sources",
                            subtitle: "Add a mailbox or link WhatsApp to try a search.")
                        Button("Email…") { model.page = .accounts }
                        Button("WhatsApp…") { model.page = .whatsapp }
                    }.padding(17)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Source", selection: $selection) {
                            Text("Choose…").tag("")
                            ForEach(accounts) { a in Text(a.name).tag(a.id.uuidString) }
                            if wa.online { Text("WhatsApp").tag("whatsapp") }
                        }
                        HStack {
                            TextField(
                                selection == "whatsapp" ? "Chat, sender or message" : "Subject in Inbox",
                                text: $query
                            ).textFieldStyle(.roundedBorder)
                            Button("Search") { search() }
                                .disabled(
                                    selection.isEmpty
                                        || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        || query.count > 120)
                        }
                        Text("Read-only preview of up to 10 results.").font(.caption).foregroundStyle(
                            .secondary)
                    }.padding(17).disabled(busy)
                    if let result {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            if result.lines.isEmpty { Text("No matches on the first page.") }
                            ForEach(result.lines.indices, id: \.self) { i in
                                Text(verbatim: result.lines[i]).lineLimit(3)
                            }
                            if result.more {
                                Text("There may be more results. Narrow your search.").foregroundStyle(
                                    .secondary)
                            }
                        }.padding(17).privacySensitive()
                    }
                }
            }
            if failed {
                Label(
                    "Check your access to this source and try again.", systemImage: "exclamationmark.triangle"
                ).foregroundStyle(.orange)
            }
        }
        .onChange(of: selection) { _, _ in
            result = nil
            query = ""
            failed = false
        }
        .onChange(of: query) { _, _ in result = nil }
        .onChange(of: wa.online) { _, _ in reset() }
        .onChange(of: model.accounts) { _, _ in reset() }
        .onChange(of: phase) { _, value in if value != .active { reset() } }
        .onDisappear { reset() }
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
        guard !busy else { return }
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
                model.record(failed ? "Local MCP check failed" : "Local search completed", Page.connector.icon)
            } catch { if generation == token { failed = true } }
        }
    }
}
