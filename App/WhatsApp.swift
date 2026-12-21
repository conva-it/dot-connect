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

    init(vault: WAVault = WAKeychain(), factory: @escaping @MainActor () -> WAJob = { WAWorker() }) {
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
        if linked { return "Paused" }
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
        do {
            var item = try currentRecord()
            guard item.mode == .paused || item.mode == .active else { throw WAError.unavailable }
            item.mode = .active
            try vault.store(item)
            try launch(.sync, item)
        } catch { issue(error) }
    }

    func pause() {
        guard linked, !removing else { return }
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
        queuedRemoval = false
        closeCurrent()
    }

    /// Local erasure only. The user must also revoke the linked device in WhatsApp.
    func unlink() {
        guard !removing, !closing, localData else { return }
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
        if event.event == "exit" {
            writer.disconnect()
            let expected = closing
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
            notice = nil
            do { writer.connect(restore: try currentRecord().allowsSending == true) } catch { issue(error) }
        case "offline":
            online = false
            writer.disconnect()
        case "send_permission", "contacts", "preview", "sent", "cancelled", "send_error":
            if online { writer.receive(event) }
        case "unlinked":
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
        case "connection": return "Can’t reach WhatsApp. Check the network and try again."
        default: return "Operation interrupted. Diagnostics contain no message content."
        }
    }
}

struct WhatsAppPage: View {
    @EnvironmentObject private var wa: WhatsAppController
    @Environment(\.scenePhase) private var phase
    @State private var askPair = false
    @State private var askErase = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            group {
                HStack(spacing: 14) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 44, height: 44)
                        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("WhatsApp on this Mac").font(.headline)
                        HStack(spacing: 6) {
                            Circle().fill(wa.online ? Color.green : .secondary).frame(width: 6, height: 6)
                            Text(wa.status).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if wa.busy {
                        ProgressView().controlSize(.small)
                    } else if wa.removalNeeded {
                        Button("Finish removing…", role: .destructive) { askErase = true }
                    } else if wa.pairing {
                        Button("Cancel") { wa.cancelPairing() }
                    } else if wa.linked {
                        if wa.running {
                            Button("Pause") { wa.pause() }
                        } else {
                            Button("Resume") { wa.resume() }
                        }
                    } else {
                        Button {
                            askPair = true
                        } label: {
                            Label("Link device", systemImage: "qrcode")
                        }
                        .controlSize(.large).buttonStyle(.borderedProminent)
                    }
                }
                if let notice = wa.notice {
                    Divider()
                    Text(notice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if wa.pairing {
                    Divider()
                    HStack(spacing: 22) {
                        if let qr = wa.qr, let deadline = wa.expiration {
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                if context.date < deadline && phase == .active {
                                    Image(decorative: qr, scale: 1).interpolation(.none).resizable()
                                        .frame(width: 204, height: 204).padding(18)
                                        .background(.white, in: RoundedRectangle(cornerRadius: 14))
                                        .privacySensitive()
                                } else {
                                    ProgressView().frame(width: 240, height: 240)
                                }
                            }
                        } else {
                            ProgressView("Waiting for code…").frame(width: 240, height: 240)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            Text("On your phone").font(.headline)
                            Text(
                                "Open WhatsApp settings or the main menu. Choose Linked devices, then Link a device."
                            ).fixedSize(horizontal: false, vertical: true)
                            Text("Scan the code on this Mac. Keep the code private and avoid screenshots.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Text("Access and privacy").font(.headline).padding(.leading, 2)
            group {
                row(
                    "eye", "Reading messages",
                    "Individual and group chat text. Dot Connect doesn’t download media or send read receipts.")
                Divider()
                WAWriteSettings(wa: wa, writer: wa.writer)
                Divider()
                row(
                    "lock", "Storage on this Mac",
                    "Up to 90 days of available message text, encrypted with a key in Keychain. Keep Dot Connect open to sync."
                )
                Divider()
                row(
                    "person.badge.key", "ChatGPT access",
                    "Choose ChatGPT in the sidebar to share this device. Require confirmation for each send.")
            }
            if wa.localData && !wa.removalNeeded {
                HStack {
                    Button("Remove local data…", role: .destructive) { askErase = true }
                        .disabled(wa.busy || wa.pairing)
                    Spacer()
                }
            }
            Text(
                "Dot Connect uses whatsmeow, an unofficial client. WhatsApp may disconnect this device or restrict your account."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
            Text(
                "An unofficial client can put your account at risk. After pairing, Dot Connect will sync available text, including groups, and reconnect when the app opens."
            )
        }
        .alert("Delete WhatsApp data from this Mac?", isPresented: $askErase) {
            Button("Cancel", role: .cancel) {}
            Button("Delete from this Mac", role: .destructive) { wa.unlink() }
        } message: {
            Text(
                "This removes the local session, key and history. Chats stay on your phone. Also unlink this device in WhatsApp on your phone."
            )
        }
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
                    .primary.opacity(0.09), lineWidth: 0.7))
    }

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 22, height: 18)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            }
        }
    }
}
