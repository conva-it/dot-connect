import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor final class WhatsAppController: ObservableObject {
    private(set) lazy var writer = WAWriter(device: self)
    @Published private(set) var online = false
    @Published private(set) var linked = false
    @Published private(set) var pairing = false
    @Published private(set) var busy = false
    @Published private(set) var running = false
    @Published private(set) var localData = false
    @Published private(set) var removing = false
    @Published private(set) var removalNeeded = false
    @Published private(set) var notice: String?
    @Published private(set) var qr: CGImage?
    @Published private(set) var expiration: Date?
    private let vault: WAVault
    private let factory: @MainActor () -> WAJob
    private var generation: UUID?
    private var job: WAJob?
    private var jobID: UUID?
    private var operation: WAOperation?
    private var closing = false
    private var queuedRemoval = false
    private var timer: Task<Void, Never>?
    private var expiryTimer: Task<Void, Never>?

    private var retry: Task<Void, Never>?
    private var retryOnExit = false
    private var attempts = 0
    private var onlineSince: ContinuousClock.Instant?
    private let delays: [Duration]
    @Published private(set) var reconnecting = false
    @Published private(set) var paused = false

    init(
        vault: WAVault = WAKeychain(),
        delays: [Duration] = [.seconds(5), .seconds(25), .seconds(90)],
        factory: @escaping @MainActor () -> WAJob = { WAWorker() }
    ) {
        self.delays = delays
        self.vault = vault
        self.factory = factory
    }

    #if SCREENSHOTS
        func preview() {
            generation = UUID()
            linked = true
            localData = true
            running = true
            online = true
        }
    #endif

    /// Opaque identity for scoping grants to a specific linked device.
    var profileID: UUID? { linked ? generation : nil }

    var status: String {
        if removing { return "Removing" }
        if closing { return "Stopping" }
        if removalNeeded { return "Removal incomplete" }
        if pairing { return "Pairing" }
        if online { return "Connected" }
        if running { return "Connecting" }
        if reconnecting { return "Reconnecting" }
        if linked { return paused ? "Paused" : "Disconnected" }
        return "Not linked"
    }

    /// The caller also checks the gateway's conversation grant and scope.
    func gatewayKey() throws -> String {
        guard linked, online, !closing, !removing, let current = try vault.load(),
            current.mode == .active, current.generation == generation
        else { throw WAError.unavailable }
        return current.key.base64EncodedString()
    }

    // The native gateway authenticates the paired conversation and its send
    // grant before each call. This layer additionally enforces the local grant.
    var canSendRemotely: Bool {
        guard linked, online, running, !closing, !removing, job != nil,
            writer.enabled, writer.pending != .permission,
            let saved = try? currentRecord()
        else { return false }
        return saved.mode == .active && saved.allowsSending == true
    }

    func remotePreview(handle: String, text: String) async -> RemotePreview? {
        await writer.remotePreview(handle: handle, text: text)
    }

    func remoteConfirm(token: String) async -> String {
        await writer.remoteConfirm(token: token)
    }

    func remoteCancel() { writer.remoteCancel() }

    private func issue(_ error: Error) {
        if case WAError.integrity = error {
            notice = "The WhatsApp helper is missing or has changed. Reinstall Dot Connect."
        } else if case WAError.keychain = error {
            notice = "Unlock Keychain and try again."
        } else {
            notice = "Can’t connect right now. Try again shortly."
        }
    }

    /// No worker is launched until a pairing has been confirmed on this Mac.
    func start() {
        guard job == nil else { return }
        do {
            guard let saved = try vault.load() else { return }
            localData = true
            generation = saved.generation
            linked = saved.mode == .active || saved.mode == .paused
            paused = saved.mode == .paused
            removalNeeded = saved.mode == .removing
            if saved.mode == .active { try launch(.sync, saved) }
            if saved.mode == .removing { notice = "Removal was interrupted. Finish deleting local data." }
        } catch { issue(error) }
    }

    func pair() {
        guard job == nil, !linked, !removalNeeded else { return }
        do {
            let item = try vault.load() ?? WARecord.fresh()
            guard item.mode == .pairing else { throw WAError.unavailable }
            try vault.store(item)
            generation = item.generation
            localData = true
            try launch(.pair, item)
        } catch { issue(error) }
    }

    func resume() {
        guard job == nil, linked else { return }
        cancelRetry()
        do {
            var item = try currentRecord()
            guard item.mode == .paused || item.mode == .active else { throw WAError.unavailable }
            if item.mode == .paused {
                item.mode = .active
                try vault.store(item)
            }
            paused = false
            try launch(.sync, item)
        } catch { issue(error) }
    }

    func pause() {
        guard linked, !removing else { return }
        paused = true
        notice = nil
        do {
            var item = try currentRecord()
            item.mode = .paused
            try vault.store(item)
        } catch {
            notice =
                "Sync paused for now. Keychain couldn’t save this preference, so syncing may resume when you reopen the app."
        }
        stop()
    }

    func cancelPairing() {
        if pairing { stop() }
    }

    func stop() {
        cancelRetry()
        queuedRemoval = false
        closeCurrent()
    }

    /// Local erasure only. The user must also revoke the linked device in WhatsApp.
    func unlink() {
        guard !removing, !closing, localData else { return }
        cancelRetry()
        online = false
        do {
            var item = try currentRecord()
            item.mode = .removing
            try vault.store(item)
            linked = false
            removalNeeded = true
            removing = true
            if job != nil {
                queuedRemoval = true
                closeCurrent()
            } else {
                try launch(.unlink, item)
            }
        } catch {
            removing = false
            issue(error)
            closeCurrent()
        }
    }

    private func currentRecord() throws -> WARecord {
        guard let item = try vault.load(), item.generation == generation else { throw WAError.keychain }
        return item
    }

    // Kept inside the native app. The gateway has no access to the child pipe.
    func writeLocally(_ command: WACommand) throws {
        guard linked, online, !closing, !removing, let job else { throw WAError.unavailable }
        let saved = try currentRecord()
        guard saved.mode == .active,
            command.op == .permission || command.op == .cancel || saved.allowsSending == true
        else { throw WAError.unavailable }
        // Revoke first, but persist an opt-in only after the worker accepts it.
        if command.op == .permission && command.enabled == false { try recordGrant(false) }
        try job.write(command)
    }

    func recordGrant(_ allowed: Bool) throws {
        var saved = try currentRecord()
        guard online, linked, saved.mode == .active else { throw WAError.unavailable }
        if (saved.allowsSending == true) != allowed {
            saved.allowsSending = allowed
            try vault.store(saved)
        }
    }

    private func cancelRetry() {
        retry?.cancel()
        retry = nil
        reconnecting = false
        retryOnExit = false
        attempts = 0
    }

    // Only restart sync for the same active device. Never replay a command.
    private func scheduleRetry() {
        guard linked, !paused, !removing, !removalNeeded, job == nil,
            retry == nil, attempts < delays.count, let generation
        else { return }
        let delay = delays[attempts]
        attempts += 1
        reconnecting = true
        retry = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.reconnecting = false
            self.retry = nil
            guard self.generation == generation, self.linked, self.job == nil,
                !self.paused, !self.removing, !self.removalNeeded else { return }
            do {
                let item = try self.currentRecord()
                guard item.mode == .active else { return }
                try self.launch(.sync, item)
            } catch { self.issue(error) }
        }
    }

    private func closeCurrent() {
        writer.disconnect()
        clearQR()
        online = false
        pairing = false
        timer?.cancel()
        if job != nil {
            closing = true
            busy = true
            job?.close()
        }
    }

    private func launch(_ op: WAOperation, _ item: WARecord) throws {
        guard job == nil else { throw WAError.unavailable }
        notice = nil
        retryOnExit = false
        let child = factory()
        let token = UUID()
        jobID = token
        job = child
        operation = op
        running = true
        pairing = op == .pair
        busy = op == .unlink
        do {
            try child.launch(op, key: item.key) { [weak self] event in
                guard let self, self.jobID == token else { return }
                self.receive(event)
            }
            if op != .sync {
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(op == .pair ? 180 : 20)) } catch { return }
                    guard let self, self.jobID == token else { return }
                    self.notice = "Timed out. Check linked devices on your phone."
                    self.closeCurrent()
                }
            }
        } catch {
            child.close()
            job = nil
            jobID = nil
            operation = nil
            pairing = false
            running = false
            busy = false
            throw error
        }
    }

    private func receive(_ event: WAEvent) {
        if let since = onlineSince, since.duration(to: .now) >= .seconds(120) {
            attempts = 0
            onlineSince = nil
        }
        if event.event == "exit" {
            writer.disconnect()
            let expected = closing
            let shouldRetry = operation == .sync && (!expected || retryOnExit)
            retryOnExit = false
            onlineSince = nil
            timer?.cancel()
            clearQR()
            online = false
            job = nil
            jobID = nil
            operation = nil
            pairing = false
            closing = false
            running = false
            busy = false
            if queuedRemoval {
                queuedRemoval = false
                do { try launch(.unlink, currentRecord()) } catch {
                    removing = false
                    issue(error)
                }
            } else {
                removing = false
                if !expected && notice == nil { notice = "Connection lost. Try again shortly." }
                if shouldRetry { scheduleRetry() }
            }
            return
        }
        guard !closing, let op = operation else { return }
        switch event.event {
        case "qr" where op == .pair && pairing:
            guard let code = event.code, let image = Self.makeQR(code) else {
                notice = "Pairing code unavailable."
                closeCurrent()
                return
            }
            timerForQR(image, ttl: event.ttl ?? 20)
        case "paired" where op == .pair && pairing:
            clearQR()
            timer?.cancel()
            do {
                var item = try currentRecord()
                item.allowsSending = false
                item.mode = .active
                try vault.store(item)
                pairing = false
                linked = true
                operation = .sync
            } catch {
                issue(error)
                closeCurrent()
            }
        case "online" where op == .sync && linked:
            if online { writer.disconnect() }
            online = true
            onlineSince = .now
            notice = nil
            do { writer.connect(restore: try currentRecord().allowsSending == true) } catch { issue(error) }
        case "offline":
            onlineSince = nil
            online = false
            writer.disconnect()
        case "send_permission", "contacts", "preview", "sent", "cancelled", "send_error":
            if online { writer.receive(event) }
        case "unlinked":
            cancelRetry()
            linked = false
            removalNeeded = true
            closeCurrent()
            do {
                _ = try currentRecord()
                try vault.remove()
                generation = nil
                localData = false
                removalNeeded = false
                notice = "Local data removed. Unlink the device on your phone if it’s still listed."
            } catch { issue(error) }
        case "error":
            retryOnExit = op == .sync && event.reason == "connection"
            notice = Self.safeReason(event.reason)
            closeCurrent()
        default:
            notice = "Unexpected device status. Check linked devices on your phone."
            closeCurrent()
        }
    }

    private func clearQR() {
        expiryTimer?.cancel()
        qr = nil
        expiration = nil
    }

    private func timerForQR(_ image: CGImage, ttl: Int) {
        clearQR()
        let seconds = min(60, max(1, ttl))
        expiration = Date().addingTimeInterval(TimeInterval(seconds))
        qr = image
        expiryTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.qr = nil
            self?.expiration = nil
        }
    }

    private static func makeQR(_ value: String) -> CGImage? {
        guard (1...2048).contains(value.utf8.count) else { return nil }
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(value.utf8)
        generator.correctionLevel = "M"
        guard let qr = generator.outputImage else { return nil }
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(qr, from: qr.extent)
    }

    private static func safeReason(_ value: String?) -> String {
        switch value {
        case "busy": return "Close the other app instance using this session and try again."
        case "already_paired", "not_paired", "session_expired":
            return "Unlink the device on your phone, delete local data and pair again."
        case "storage": return "Storage unavailable. Check available disk space and folder permissions."
        case "qr_expired", "pair_failed": return "Pairing failed. Request a new code."
        case "stream_replaced": return "This session is open elsewhere. Close the other copy before reconnecting."
        case "client_outdated": return "WhatsApp requires a newer client. Check for Dot Connect updates."
        case "temporary_limit": return "WhatsApp has temporarily limited this account. Check your phone before reconnecting."
        case "connection": return "Can’t reach WhatsApp. Check the network and try again."
        default: return "Operation interrupted. Diagnostics contain no message content."
        }
    }
}

#if !WHATSAPP_TESTS
struct WhatsAppPage: View {
    @EnvironmentObject private var wa: WhatsAppController
    @Environment(\.scenePhase) private var phase
    @State private var askPair = false
    @State private var askErase = false

    var body: some View {
        VStack(alignment: .leading, spacing: Paint.sectionGap) {
            Panel {
                HStack(spacing: Paint.gap) {
                    Tile(symbol: "bubble.left.and.bubble.right.fill", color: Paint.active, size: 44)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(wa.linked ? "WhatsApp on this Mac" : "Link your phone")
                            .font(.system(size: 16, weight: .semibold))
                        Badge(text: wa.status, color: wa.online ? Paint.active : Paint.muted)
                    }
                    Spacer(minLength: 4)
                    connectionAction
                }.padding(Paint.inset)
                if let notice = wa.notice {
                    Divider().padding(.leading, 16)
                    Label {
                        Text(verbatim: notice).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "info.circle")
                    }.font(.callout).padding(Paint.inset)
                }
                if wa.pairing {
                    Divider()
                    linkInstructions.padding(Paint.inset)
                } else if !wa.linked && !wa.removalNeeded && !wa.busy {
                    Divider().padding(.leading, 16)
                    Text("Scan a QR code with WhatsApp to sync your chats. You can decide what to share with ChatGPT after linking.")
                        .font(.callout).foregroundStyle(Paint.muted)
                        .fixedSize(horizontal: false, vertical: true).padding(Paint.inset)
                }
            }

            if !wa.pairing && !wa.removalNeeded {
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(title: "Access")
                    Panel {
                        InlineRow(
                            icon: "text.bubble", title: "Individual and group chats",
                            subtitle: "Only message text syncs. Dot Connect skips media and never sends read receipts."
                        ).padding(Paint.inset)
                        if wa.linked {
                            Divider().padding(.leading, 64)
                            WAWriteSettings(wa: wa, writer: wa.writer).padding(Paint.inset)
                            Divider().padding(.leading, 64)
                            WAConversationAccess(wa: wa, writer: wa.writer).padding(Paint.inset)
                        }
                    }
                }
            }

            if !wa.pairing {
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(title: "Local storage")
                    Panel {
                        HStack(spacing: Paint.gap) {
                            InlineRow(
                                icon: "lock.shield", title: "Encrypted history",
                                subtitle: "Up to 90 days of available text. The encryption key stays in Keychain."
                            )
                            if wa.localData && !wa.removalNeeded {
                                Button("Remove local data…", role: .destructive) { askErase = true }
                                    .disabled(wa.busy).fixedSize()
                            }
                        }.padding(Paint.inset)
                    }
                }
            }

            Label {
                Text("Dot Connect uses whatsmeow, an unofficial client. WhatsApp may disconnect this device or restrict your account.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.callout).foregroundStyle(Paint.muted).padding(.horizontal, 4)
        }
        .onDisappear {
            wa.cancelPairing()
            wa.writer.cancel()
        }
        .onChange(of: phase) { _, value in if value != .active { wa.cancelPairing() } }
        .alert("Link WhatsApp to this Mac?", isPresented: $askPair) {
            Button("Cancel", role: .cancel) {}
            Button("Generate QR code") { wa.pair() }
        } message: {
            Text("An unofficial client can put your account at risk. After pairing, Dot Connect will sync available text, including groups, and reconnect when the app opens.")
        }
        .alert("Delete WhatsApp data from this Mac?", isPresented: $askErase) {
            Button("Cancel", role: .cancel) {}
            Button("Delete from this Mac", role: .destructive) { wa.unlink() }
        } message: {
            Text("This removes the local session, key and history. Chats stay on your phone. Also unlink this device in WhatsApp on your phone.")
        }
    }

    @ViewBuilder private var connectionAction: some View {
        if wa.busy {
            ProgressView().controlSize(.small).accessibilityLabel(wa.status)
        } else if wa.removalNeeded {
            Button("Finish removing…", role: .destructive) { askErase = true }
        } else if wa.pairing {
            Button("Cancel") { wa.cancelPairing() }.keyboardShortcut(.cancelAction)
        } else if wa.linked {
            if wa.running || wa.reconnecting {
                Button { wa.pause() } label: { Label("Pause sync", systemImage: "pause.fill") }
                    .help("Stop syncing and disconnect WhatsApp until you resume.")
            } else {
                Button { wa.resume() } label: {
                    Label(wa.paused ? "Resume sync" : "Reconnect", systemImage: wa.paused ? "play.fill" : "arrow.clockwise")
                }
                .buttonStyle(Primary())
            }
        } else {
            Button { askPair = true } label: { Label("Link device", systemImage: "qrcode") }
                .buttonStyle(Primary())
        }
    }

    private var linkInstructions: some View {
        HStack(spacing: Paint.sectionGap) {
            Group {
                if let qr = wa.qr, let deadline = wa.expiration {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if context.date < deadline && phase == .active {
                            Image(decorative: qr, scale: 1).interpolation(.none).resizable()
                                .frame(width: 204, height: 204).padding(18)
                                .background(.white, in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityElement().accessibilityLabel("WhatsApp pairing QR code")
                        } else {
                            ProgressView("Waiting for code…")
                        }
                    }
                } else {
                    ProgressView("Waiting for code…")
                }
            }.frame(width: 240, height: 240).privacySensitive()

            VStack(alignment: .leading, spacing: Paint.inset) {
                Text("On your phone").font(.headline)
                step(1, "Open WhatsApp settings or the main menu.")
                step(2, "Choose Linked devices, then Link a device.")
                step(3, "Scan the code on this Mac.")
                Text("Keep the code private. Avoid screenshots.")
                    .font(.callout).foregroundStyle(Paint.muted)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "\(number).circle").foregroundStyle(Paint.muted)
            Text(text)
        }.accessibilityElement(children: .combine)
    }
}

private struct WAConversationAccess: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var remote: RemoteCenter
    @ObservedObject var wa: WhatsAppController
    @ObservedObject var writer: WAWriter

    private var summary: String {
        if remote.deviceBusy { return "Updating permissions…" }
        guard remote.state == "ready" else { return "Start the tunnel to manage sharing." }
        guard remote.paired else { return "Pair one conversation to share chats." }
        guard remote.whatsAppAllowed else { return "WhatsApp is private to this Mac." }
        guard wa.online else { return "Sharing resumes when WhatsApp reconnects." }
        if remote.writes && writer.enabled && writer.pending != .permission {
            if remote.whatsappDirect { return "The paired chat can send without confirmation." }
            return "The paired chat can read and send. Require approval for every send."
        }
        return "The paired chat can only read synced messages."
    }

    var body: some View {
        HStack(spacing: Paint.gap) {
            InlineRow(icon: "sparkles", title: "ChatGPT access", subtitle: summary)
            Button("Manage…") { model.page = .setup }
                .accessibilityLabel("Manage ChatGPT access")
        }
    }
}
#endif
