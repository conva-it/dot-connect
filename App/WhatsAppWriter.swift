import SwiftUI

struct WACommand: Encodable {
    enum Op: String, Encodable {
        case permission = "allow_send"
        case contacts, lookup, prepare, confirm, cancel
    }
    let op: Op
    var id: String?
    var enabled: Bool?
    var query: String?
    var handle: String?
    var text: String?
    var token: String?
}

struct WAContact: Decodable, Identifiable {
    let handle: String
    let name: String
    let phone: String
    var id: String { handle }

    var valid: Bool {
        handle.utf8.count == 32 && handle.utf8.allSatisfy(waHex) && phone.utf8.first == 43
            && (8...16).contains(phone.utf8.count) && phone.utf8.dropFirst().first != 48
            && phone.utf8.dropFirst().allSatisfy { (48...57).contains($0) }
            && (1...120).contains(name.utf8.count) && name.unicodeScalars.allSatisfy(waVisible)
    }
}

private func waHex(_ byte: UInt8) -> Bool {
    (48...57).contains(byte) || (97...102).contains(byte)
}

private func waVisible(_ scalar: Unicode.Scalar) -> Bool {
    if scalar.value == 0xfffd { return false }
    switch scalar.properties.generalCategory {
    case .spaceSeparator: return scalar.value == 32
    case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned, .privateUse:
        return false
    default: return true
    }
}

struct WAPreview {
    let contact: WAContact
    let text: String
    let deadline: Date
    fileprivate let token: String

    init?(event: WAEvent, contact: WAContact, expected: String) {
        guard let actual = event.text, expected.utf8.elementsEqual(actual.utf8),
            contact.phone == event.phone, let name = event.name,
            contact.name.utf8.elementsEqual(name.utf8),
            let token = event.token, token.utf8.count == 64, token.utf8.allSatisfy(waHex),
            let ttl = event.ttl, (1...60).contains(ttl)
        else { return nil }
        self.contact = contact
        self.text = actual
        self.token = token
        deadline = Date().addingTimeInterval(Double(ttl))
    }
}

struct RemotePreview: Sendable {
    let token: String
    let name: String
    let phone: String
    let text: String
}

/// One transaction owns the worker from lookup through confirmation or cleanup.
/// The application nonce and the actual worker token never cross contexts.
@MainActor private final class WARemote {
    let nonce = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    var contact: WAContact?
    var text = ""
    var workerToken: String?
    var deadline: ContinuousClock.Instant?
    var cancelled = false
    var previewReply: CheckedContinuation<RemotePreview?, Never>?
    var confirmReply: CheckedContinuation<String, Never>?

    func clear() {
        text = ""
        contact = nil
        workerToken = nil
        deadline = nil
    }

    func finish(_ status: String) {
        clear()
        previewReply?.resume(returning: nil)
        previewReply = nil
        confirmReply?.resume(returning: status)
        confirmReply = nil
    }
}

/// At most one in-memory transaction, either a local sheet or an approved
/// remote request. Any unidentified send outcome is final for this draft.
@MainActor final class WAWriter: ObservableObject {
    private weak var device: WhatsAppController?
    private var timeout: Task<Void, Never>?
    private var requestedPermission: Bool?
    private var submitted: String?
    @Published private var remote: WARemote?
    @Published private(set) var pending: WACommand.Op?
    @Published private(set) var enabled = false
    @Published private(set) var editing = false
    @Published private(set) var notice: String?
    @Published private(set) var contacts: [WAContact]?
    @Published private(set) var selected: WAContact?
    @Published private(set) var preview: WAPreview?
    @Published var query = "" { didSet { contacts = nil } }
    @Published var text = ""

    init(device: WhatsAppController) { self.device = device }

    var idle: Bool { pending == nil && remote == nil }
    var remoteBusy: Bool { remote != nil }
    var validQuery: Bool { query.utf8.count <= 80 && query.unicodeScalars.allSatisfy(waVisible) }
    var validText: Bool { Self.valid(text) }
    private static func valid(_ text: String) -> Bool {
        text.utf8.count <= 1500 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && text.unicodeScalars.allSatisfy { $0 == "\n" || waVisible($0) }
    }

    func connect(restore: Bool) {
        if restore { setAllowed(true) }
    }

    func disconnect() {
        if pending == .confirm { notice = Self.unknown }
        remote?.finish("unknown")
        remote = nil
        resetDraft()
        finishRequest()
        enabled = false
    }

    func setAllowed(_ value: Bool) {
        if !value, remote != nil, enabled {
            do { try device?.recordGrant(false) } catch {
                failure()
                return
            }
            enabled = false
            remoteCancel()
            return
        }
        guard idle, !editing, device?.online == true, enabled != value else { return }
        requestedPermission = value
        send(WACommand(op: .permission, enabled: value))
    }

    func begin() {
        guard idle, !editing, enabled, device?.online == true else { return }
        notice = nil
        editing = true
    }

    func search() {
        guard editable, selected == nil, validQuery else { return }
        contacts = nil
        notice = nil
        send(WACommand(op: .contacts, query: query))
    }

    func choose(_ id: String) {
        guard editable, let choice = contacts?.first(where: { $0.handle == id }) else { return }
        selected = choice
        query = ""
        text = ""
        notice = nil
    }

    func changeRecipient() {
        guard editable else { return }
        selected = nil
        text = ""
        notice = nil
    }

    func prepare() {
        guard editable, let selected, validText else { return }
        submitted = text
        notice = nil
        send(WACommand(op: .prepare, handle: selected.handle, text: text))
    }

    func confirm(_ shown: WAPreview) {
        guard editing, idle, enabled, let preview, shown.token == preview.token,
            preview.deadline > Date(), preview.text.utf8.elementsEqual(text.utf8),
            preview.contact.handle == selected?.handle
        else { return }
        // Consume before writing, including on an exception or a double click.
        resetDraft()
        send(WACommand(op: .confirm, token: preview.token))
    }

    func cancel() {
        guard editing else { return }
        let mustCancel = idle
        resetDraft()
        notice = nil
        if mustCancel { send(WACommand(op: .cancel)) }
        // A prepare arriving after cancellation is discarded in receive().
    }

    private var editable: Bool { editing && enabled && idle && preview == nil }
    private static let unknown =
        "Delivery uncertain. Check your phone before sending again. Dot Connect won’t retry automatically."

    private func resetDraft() {
        if preview != nil { timeout?.cancel() }
        preview = nil
        editing = false
        selected = nil
        query = ""
        text = ""
        submitted = nil
    }

    private func finishRequest() {
        timeout?.cancel()
        pending = nil
        requestedPermission = nil
        submitted = nil
    }

    private func failure() {
        notice = pending == .confirm ? Self.unknown : "Sending unavailable. Check Keychain and reconnect."
        device?.stop()
    }

    private func send(_ command: WACommand) {
        guard pending == nil, let device, device.online else { return }
        pending = command.op
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.failure()
        }
        do { try device.writeLocally(command) } catch { failure() }
    }

    func receive(_ event: WAEvent) {
        guard let op = pending else { return }
        if let remote {
            receiveRemote(event, op, remote)
            return
        }
        if event.event == "send_error" {
            finishRequest()
            resetDraft()
            if op == .permission { enabled = false }
            switch event.reason {
            case "expired": notice = "Confirmation expired. No message was sent."
            case "duplicate": notice = "Duplicate message. Check the chat on your phone."
            case "disabled":
                enabled = false
                notice = "Sending is off."
            case "invalid": notice = "Check the message and recipient."
            case "unavailable": notice = "Recipient unavailable. Check the chat on your phone."
            case "offline": notice = "Device disconnected. Check the chat on your phone."
            default: notice = op == .confirm ? Self.unknown : "Action unavailable."
            }
            return
        }
        switch (op, event.event) {
        case (.permission, "send_permission"):
            guard let allowed = event.enabled, allowed == requestedPermission else {
                failure()
                return
            }
            do { try device?.recordGrant(allowed) } catch {
                failure()
                return
            }
            enabled = allowed
            finishRequest()
        case (.contacts, "contacts"):
            let result = event.contacts ?? []
            guard result.count <= 8, Set(result.map(\.handle)).count == result.count,
                result.allSatisfy(\.valid)
            else {
                failure()
                return
            }
            finishRequest()
            if editing { contacts = result } else { send(WACommand(op: .cancel)) }
        case (.prepare, "preview"):
            guard editing else {
                finishRequest()
                send(WACommand(op: .cancel))
                return
            }
            guard let selected, let submitted, let ttl = event.ttl,
                text.utf8.elementsEqual(submitted.utf8),
                let verified = WAPreview(event: event, contact: selected, expected: submitted)
            else {
                failure()
                return
            }
            finishRequest()
            preview = verified
            let token = verified.token
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(ttl)) } catch { return }
                guard let self, self.preview?.token == token else { return }
                self.cancel()
                self.notice = "Confirmation expired. No message was sent."
            }
        case (.confirm, "sent"):
            finishRequest()
            notice = "Message sent."
        case (.cancel, "cancelled"):
            finishRequest()
        default:
            failure()
        }
    }
}

extension WAWriter {
    func remotePreview(handle: String, text: String) async -> RemotePreview? {
        guard !Task.isCancelled, idle, !editing, handle.utf8.count == 64,
            handle.utf8.allSatisfy(waHex), Self.valid(text),
            device?.canSendRemotely == true
        else { return nil }
        let session = WARemote()
        let nonce = session.nonce
        remote = session
        notice = nil
        return await withTaskCancellationHandler {
            let result: RemotePreview? = await withCheckedContinuation { reply in
                guard !Task.isCancelled, remote === session, !session.cancelled else {
                    reply.resume(returning: nil)
                    return
                }
                session.text = text
                session.previewReply = reply
                send(WACommand(op: .lookup, id: handle))
            }
            guard !Task.isCancelled, remote === session, !session.cancelled,
                device?.canSendRemotely == true
            else {
                if remote === session { remoteCancel() }
                return nil
            }
            return result
        } onCancel: { [weak self] in
            Task { @MainActor in
                if self?.remote?.nonce == nonce { self?.remoteCancel() }
            }
        }
    }

    func remoteConfirm(token: String) async -> String {
        guard let session = remote, session.nonce == token, pending == nil,
            !session.cancelled, let secret = session.workerToken,
            let deadline = session.deadline
        else { return "unavailable" }
        guard !Task.isCancelled, device?.canSendRemotely == true else {
            remoteCancel()
            return "unavailable"
        }
        guard ContinuousClock.now < deadline else {
            remoteCancel()
            return "expired"
        }
        timeout?.cancel()
        session.clear()
        // Consume once before writing. After the write even cancellation cannot
        // guarantee that WhatsApp did not receive the message.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                guard !Task.isCancelled, remote === session, !session.cancelled else {
                    if remote === session { remoteCancel() }
                    reply.resume(returning: "unavailable")
                    return
                }
                session.confirmReply = reply
                send(WACommand(op: .confirm, token: secret))
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                if self?.remote?.nonce == token { self?.remoteCancel() }
            }
        }
    }

    func remoteCancel() {
        guard let session = remote, !session.cancelled else { return }
        session.cancelled = true
        if pending == .confirm { notice = Self.unknown }
        session.finish("unknown")
        // A pending lookup or prepare must drain before issuing cancel. Never
        // let its reply reach a newly opened sheet or a second conversation.
        if pending == nil {
            timeout?.cancel()
            send(WACommand(op: .cancel))
        }
    }

    private func releaseRemote(_ status: String) {
        finishRequest()
        remote?.finish(status)
        remote = nil
        if !enabled && device?.online == true {
            requestedPermission = false
            send(WACommand(op: .permission, enabled: false))
        }
    }

    private func receiveRemote(_ event: WAEvent, _ op: WACommand.Op, _ session: WARemote) {
        if event.event == "send_error" {
            let safe = ["expired", "duplicate", "disabled", "invalid", "unavailable", "offline", "unknown"]
            let reason = event.reason ?? ""
            if reason == "disabled" { enabled = false }
            let status = safe.contains(reason) ? reason : "unknown"
            if op == .confirm && status == "unknown" { notice = Self.unknown }
            releaseRemote(status)
            return
        }
        if session.cancelled && (op == .lookup || op == .prepare) {
            finishRequest()
            send(WACommand(op: .cancel))
            return
        }
        switch (op, event.event) {
        case (.lookup, "contacts"):
            guard device?.canSendRemotely == true, let contacts = event.contacts,
                contacts.count == 1, let contact = contacts.first, contact.valid
            else {
                finishRequest()
                remoteCancel()
                return
            }
            session.contact = contact
            finishRequest()
            send(WACommand(op: .prepare, handle: contact.handle, text: session.text))
        case (.prepare, "preview"):
            guard device?.canSendRemotely == true, let contact = session.contact,
                let ttl = event.ttl, let reply = session.previewReply,
                let verified = WAPreview(event: event, contact: contact, expected: session.text)
            else {
                finishRequest()
                remoteCancel()
                return
            }
            finishRequest()
            session.clear()
            session.previewReply = nil
            session.workerToken = verified.token
            session.deadline = ContinuousClock.now.advanced(by: .seconds(ttl))
            timeout = Task { [weak self, weak session] in
                do { try await Task.sleep(for: .seconds(ttl)) } catch { return }
                if let session, self?.remote === session { self?.remoteCancel() }
            }
            reply.resume(
                returning: RemotePreview(
                    token: session.nonce, name: contact.name,
                    phone: contact.phone, text: verified.text))
        case (.cancel, "cancelled"):
            releaseRemote("unavailable")
        case (.confirm, "sent"):
            notice = "Message sent from ChatGPT."
            releaseRemote("sent")
        default:
            failure()
        }
    }
}

struct WAWriteSettings: View {
    @ObservedObject var wa: WhatsAppController
    @ObservedObject var writer: WAWriter

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "paperplane").font(.system(size: 15, weight: .medium))
                .frame(width: 22, height: 18).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text("Send messages").font(.system(size: 13, weight: .medium))
                Text(
                    "Text only in existing one-to-one chats with a verifiable number. Review each message before sending."
                )
                .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
                if let notice = writer.notice {
                    Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if writer.enabled {
                    if writer.pending == .confirm {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Sending…")
                        }
                    } else if writer.remoteBusy {
                        HStack {
                            Text("Request from ChatGPT").font(.callout)
                            Button("Cancel") { wa.remoteCancel() }.disabled(writer.pending == .cancel)
                        }
                    } else {
                        Button("Write a message…") { writer.begin() }
                            .disabled(!writer.idle || !wa.online).padding(.top, 3)
                    }
                }
            }
            Spacer(minLength: 12)
            if wa.linked && !wa.online {
                Text("Unavailable").font(.callout).foregroundStyle(.secondary).fixedSize()
                    .help("Reconnect to change this permission")
            } else {
                Toggle("Send messages", isOn: Binding(get: { writer.enabled }, set: { writer.setAllowed($0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(
                        !wa.online || (!writer.idle && !(writer.remoteBusy && writer.enabled)) || writer.editing
                    )
                    .help(
                        wa.online
                            ? "Change sending permission for this device"
                            : "Link WhatsApp to change this permission")
            }
        }
        .sheet(isPresented: Binding(get: { writer.editing }, set: { if !$0 { writer.cancel() } })) {
            WAComposeSheet(writer: writer)
        }
    }
}

private struct WAComposeSheet: View {
    @ObservedObject var writer: WAWriter
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(writer.preview == nil ? "New message" : "Confirm send").font(.title2.weight(.semibold))
                Spacer()
                if !writer.idle { ProgressView().controlSize(.small) }
                Text("WhatsApp").font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            if let preview = writer.preview {
                review(preview)
            } else {
                if let selected = writer.selected { draft(selected) } else { search }
                Divider()
                HStack {
                    cancelButton
                    Spacer()
                    if writer.selected != nil {
                        Button("Review message") { writer.prepare() }
                            .disabled(!writer.idle || !writer.validText)
                    }
                }
            }
        }
        .controlSize(.large).padding(24).frame(width: 500)
        .privacySensitive()
        .onDisappear { writer.cancel() }
        .onChange(of: phase) { _, state in if state != .active && writer.preview != nil { writer.cancel() } }
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { writer.cancel() }.keyboardShortcut(.cancelAction)
    }

    private func identity(_ contact: WAContact) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: contact.phone).monospacedDigit().fontWeight(.semibold)
                .environment(\.layoutDirection, .leftToRight).fixedSize()
            if !contact.name.isEmpty {
                Text(verbatim: contact.name).font(.callout).lineLimit(1).foregroundStyle(.secondary)
            }
        }
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Name or phone number", text: $writer.query)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .onSubmit { writer.search() }.disabled(!writer.idle)
                Button("Search") { writer.search() }.disabled(!writer.idle || !writer.validQuery)
            }
            if !writer.validQuery {
                Text("Use a shorter search without control characters.").foregroundStyle(.secondary)
            } else {
                Text("Search chats on this Mac or leave the field blank for recent chats.")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let matches = writer.contacts {
                        if matches.isEmpty {
                            Text("No individual chats available.").foregroundStyle(.secondary).padding(
                                .vertical)
                        }
                        ForEach(matches) { contact in
                            Button {
                                writer.choose(contact.handle)
                            } label: {
                                HStack {
                                    identity(contact)
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 9).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 215)
        }
    }

    private func draft(_ contact: WAContact) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                identity(contact)
                Spacer()
                Button("Change") { writer.changeRecipient() }.disabled(!writer.idle)
            }
            Text("Message").font(.headline)
            TextEditor(text: $writer.text).font(.body).autocorrectionDisabled()
                .scrollContentBackground(.hidden).padding(8).frame(height: 152)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.13)))
                .disabled(!writer.idle)
            HStack {
                if !writer.text.isEmpty && !writer.validText {
                    Text("Enter a shorter message without unsupported characters.")
                }
                Spacer()
                Text("\(writer.text.utf8.count) / 1500 bytes").monospacedDigit().fixedSize()
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func review(_ preview: WAPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recipient number").font(.callout).foregroundStyle(.secondary)
            identity(preview.contact)
            ScrollView {
                Text(verbatim: preview.text).font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(height: 175).padding(12)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            Text("Check the number even if you recognize the name.").foregroundStyle(.secondary).font(.callout)
            Divider()
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack {
                    // Kept away from the previous “Review message” target, with no Return shortcut.
                    Button {
                        writer.confirm(preview)
                    } label: {
                        Label("Confirm and send", systemImage: "paperplane")
                    }.disabled(context.date >= preview.deadline || phase != .active)
                    Spacer()
                    Text(preview.deadline, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    cancelButton
                }
            }
        }
    }
}
