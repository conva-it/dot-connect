import Darwin
import Security
import SwiftUI

/// The helper speaks JSON lines only over two anonymous pipes. It has no permission to change grants.
private final class RemoteProcess {
    let child = Process()
    private let input = Pipe()
    private var stopped = false

    func launch(_ credentials: TunnelRuntime, receive: @escaping @MainActor ([String: Any]) -> Void) throws {
        let bundle = Bundle.main.bundleURL
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &staticCode) == errSecSuccess,
            let verified = staticCode, SecStaticCodeCheckValidity(verified, [], nil) == errSecSuccess
        else { throw WAError.integrity }
        let output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        child.executableURL = bundle.appendingPathComponent("Contents/Resources/DotMCP/DotMCP")
        child.arguments = ["--remote"]
        child.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        child.currentDirectoryURL = URL(fileURLWithPath: "/")
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw WAError.communication
        }
        try child.run()
        do { try send(["tunnel": credentials.tunnel, "runtime": credentials.runtime]) } catch {
            close()
            throw error
        }
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            var line = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            defer { DispatchQueue.main.async { receive(["op": "exit"]) } }
            while true {
                let n = buffer.withUnsafeMutableBytes {
                    Darwin.read(reader.fileDescriptor, $0.baseAddress, $0.count)
                }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return }
                line.append(contentsOf: buffer.prefix(n))
                while let offset = line.firstIndex(of: 10) {
                    guard
                        let event = try? JSONSerialization.jsonObject(with: line.prefix(upTo: offset))
                            as? [String: Any]
                    else { return }
                    DispatchQueue.main.async { receive(event) }
                    line.removeSubrange(...offset)
                }
                if line.count > 65536 { return }
            }
        }
    }
    func send(_ payload: [String: Any]) throws {
        var bytes = try JSONSerialization.data(withJSONObject: payload)
        bytes.append(10)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard !stopped, bytes.count < 64000 else { throw WAError.communication }
        try input.fileHandleForWriting.write(contentsOf: bytes)
    }
    func close() {
        guard !stopped else { return }
        stopped = true
        try? input.fileHandleForWriting.close()
        let p = child
        DispatchQueue.global().asyncAfter(deadline: .now() + 7) { if p.isRunning { p.terminate() } }
    }
    deinit { close() }
}

@MainActor final class RemoteCenter: ObservableObject {
    @Published private(set) var state = "stopped"
    @Published private(set) var paired = false
    @Published private(set) var pending = false
    @Published private(set) var saved = false
    @Published private(set) var enabled = false
    @Published private(set) var writes = false
    @Published private(set) var whatsappDirect = false
    @Published private(set) var updatingWrites = false
    private var sendRevision = UUID()
    @Published private(set) var whatsAppAllowed = false
    @Published private(set) var deviceBusy = false
    @Published private(set) var confirmedTest = false
    @Published private(set) var notice: String?
    private let vault = TunnelCredentialStore.local
    private weak var device: WhatsAppController?
    private var job: RemoteProcess?
    private var generation = UUID()
    private var pairing: (code: String, peer: String, expiry: ContinuousClock.Instant, tries: Int)?
    private var transaction: (id: String, preview: RemotePreview)?
    private var owner: String?
    private var binding: String?
    private var profile: UUID?
    private var retryPair = ContinuousClock.now
    private let preference = "remoteEnabled"

    @Published private(set) var mailRules = [String: MailRule]()
    @Published private(set) var mailBusy: UUID?
    @Published private(set) var mailNotice: String?
    @Published private(set) var mailChecks = [UUID: CheckResult]()
    var mailReady: Bool { paired && state == "ready" && mailBusy == nil }
    func unlinkMail(_ id: UUID) async throws {
        guard mailBusy == nil else { throw AccountStoreError.busy }
        mailBusy = id
        defer { mailBusy = nil }
        try await vault.unlinkMail(id)
        mailRules[id.uuidString] = nil
        mailChecks[id] = nil
    }

    func mailConsent(_ id: UUID, _ change: TunnelCredentialStore.MailChange) {
        guard mailBusy == nil, let binding, let owner, paired else { return }
        let current = generation
        mailBusy = id
        mailNotice = nil
        Task {
            defer { mailBusy = nil }
            do {
                var action = change
                if case .allow = change {
                    let result = try await Task.detached {
                        let box = try RemoteMailbox.find(id)
                        return (box, Worker.verify(box.account, try box.secrets()))
                    }.value
                    guard current == generation else { return }
                    mailChecks[id] = result.1
                    guard result.1.ok else {
                        mailNotice = result.1.summary
                        return
                    }
                    action = .allow(result.0.identity, result.0.account.allowAttachments)
                }
                guard current == generation else { return }
                let fresh = try await vault.updateMail(binding, peer: owner, id: id, change: action)
                guard current == generation else { return }
                mailRules = fresh
            } catch {
                guard current == generation else { return }
                if case .deny = change { fail("Couldn’t revoke access. The tunnel has stopped.") }
                if case .writes(false) = change { fail("Couldn’t save the change. The tunnel has stopped.") }
                if case .direct(false, _) = change { fail("Couldn’t save the change. The tunnel has stopped.") }
                if case .files(false) = change { fail("Couldn’t save the change. The tunnel has stopped.") }
                mailNotice = "Check Keychain and your mailbox settings."
            }
        }
    }

    private func mailRPC(_ op: String, _ m: [String: Any], _ peer: String, _ current: UUID, _ scope: String)
        async -> [String: Any]
    {
        guard mailBusy == nil, let rules = try? await vault.mailRules(scope, peer: peer), rules == mailRules
        else { return [:] }
        func valid() -> Bool {
            generation == current && state == "ready" && paired && peer == owner && mailBusy == nil
                && rules == mailRules
        }
        guard valid() else { return [:] }
        if op == "mail_list" {
            let list = await Task.detached { RemoteMailbox.active(rules) }.value
            return valid() ? ["accounts": list] : [:]
        }
        guard let raw = m["account_id"] as? String, let id = UUID(uuidString: raw), let rule = rules[raw],
            rule.revision == m["revision"] as? String
        else { return [:] }
        if op == "mail_config" {
            let config = try? await Task.detached { try RemoteMailbox.find(id).config(rule) }.value
            guard let config, valid() else { return [:] }
            return ["config": config]
        }
        if op == "mail_simulated",
            let fresh = try? await vault.updateMail(
                scope, peer: peer, id: id, change: .simulated(rule.revision)), current == generation
        {
            mailRules = fresh
            return ["ok": true]
        }
        return [:]
    }

    #if SCREENSHOTS
        func previewConsent(_ id: UUID, tested: Bool, send: Bool, direct: Bool) {
            mailRules[id.uuidString] = MailRule(identity: "fixture", tested: tested, send: send, direct: direct)
        }

        func preview(_ accounts: [MailAccount]) {
            state = "ready"
            paired = true
            enabled = true
            saved = true
            whatsAppAllowed = true
            confirmedTest = true
            for account in accounts {
                mailRules[account.id.uuidString] = MailRule(
                    identity: "fixture", tested: account.allowSend,
                    send: account.allowSend, files: account.allowAttachments)
            }
        }
    #endif

    func deviceChanged() {
        guard device?.profileID != profile else { return }
        profile = device?.profileID
        clearDevice()
    }

    private func clearDevice() {
        whatsAppAllowed = false
        confirmedTest = false
        writes = false
        whatsappDirect = false
        updatingWrites = false
        sendRevision = UUID()
        transaction = nil
        device?.remoteCancel()
    }

    func allowWhatsApp(_ allow: Bool) {
        guard paired, !deviceBusy, !updatingWrites, let binding, let owner, let id = device?.profileID else { return }
        let current = generation
        deviceBusy = true
        clearDevice()
        Task {
            defer { deviceBusy = false }
            do {
                try await vault.allowDevice(allow ? id : nil, scope: binding, peer: owner)
                guard current == generation, device?.profileID == id else { return }
                profile = id
                whatsAppAllowed = allow
            } catch {
                if current == generation { fail("Couldn’t save WhatsApp access. The tunnel has stopped.") }
            }
        }
    }

    func boot(_ wa: WhatsAppController) {
        device = wa
        Task {
            saved = (try? await vault.exists()) == true
            if saved && UserDefaults.standard.bool(forKey: preference) { start() }
        }
    }
    func refresh() { Task { saved = (try? await vault.exists()) == true } }
    func start() {
        guard job == nil, state != "starting", saved, !revoking else { return }
        notice = nil
        state = "starting"
        let current = UUID()
        generation = current
        Task { [self] in
            do {
                let config = try await vault.runtime()
                guard generation == current else { return }
                do {
                    let profileID = device?.profileID
                    let scope = config.tunnel
                    let peer = try await vault.pairedPeer(for: scope)
                    var flags = (false, false, false, false)
                    var entries = [String: MailRule]()
                    if let peer {
                        flags = try await vault.flags(scope, peer: peer, device: profileID)
                        entries = try await vault.mailRules(scope, peer: peer)
                    }
                    guard generation == current else { return }
                    mailRules = entries
                    binding = scope
                    profile = profileID
                    owner = peer
                    paired = peer != nil
                    confirmedTest = flags.0
                    writes = flags.1
                    whatsAppAllowed = flags.2
                    whatsappDirect = flags.3
                    deviceChanged()
                }
                let process = RemoteProcess()
                job = process
                try process.launch(config) { [weak self] message in
                    guard let self, self.generation == current else { return }
                    self.receive(message, current)
                }
                enabled = true
                UserDefaults.standard.set(true, forKey: preference)
            } catch {
                guard generation == current else { return }
                fail("Couldn’t start the tunnel. Check your credentials and installation.")
            }
        }
    }
    func stop() {
        UserDefaults.standard.set(false, forKey: preference)
        enabled = false
        shutdown()
        state = "stopped"
        notice = nil
    }
    func shutdown() {
        generation = UUID()
        invalidate()
        job?.close()
        job = nil
        mailRules = [:]
        mailChecks = [:]
        mailNotice = nil
        binding = nil
        profile = nil
        owner = nil
        paired = false
        writes = false
        whatsappDirect = false
        updatingWrites = false
        sendRevision = UUID()
        confirmedTest = false
        whatsAppAllowed = false
    }
    private func invalidate() {
        pairing = nil
        pending = false
        transaction = nil
        device?.remoteCancel()
    }
    private func fail(_ message: String) {
        stop()
        state = "failed"
        notice = message
    }
    @Published private(set) var revoking = false
    func revoke() {
        guard !revoking else { return }
        revoking = true
        stop()
        Task {
            defer { revoking = false }
            do {
                try await vault.revoke()
                notice = "Access revoked. Pair a chat to reconnect."
            } catch { notice = "Tunnel stopped. Try revoking access again before restarting." }
        }
    }
    func pair(_ code: String) {
        guard var request = pairing, request.expiry > .now, let binding, state == "ready", !paired else {
            return
        }
        guard code == request.code else {
            request.tries -= 1
            if request.tries > 0 {
                pairing = request
                notice = "Incorrect code. Try again."
            } else {
                invalidate()
                notice = "Request a new code in the chat."
            }
            return
        }
        let current = generation
        pending = false
        pairing = nil
        Task {
            do {
                try await vault.pair(peer: request.peer, for: binding)
                guard generation == current else { return }
                owner = request.peer
                paired = true
                notice = nil
            } catch { notice = "Couldn’t pair this chat. Revoke the previous pairing first." }
        }
    }
    func setWrites(_ allow: Bool) {
        updateSending(.writes(allow), enabling: allow)
    }

    func setDirect(_ allow: Bool) {
        guard !allow || writes else { return }
        updateSending(.direct(allow), enabling: allow)
    }

    private func updateSending(_ change: TunnelCredentialStore.WhatsAppChange, enabling: Bool) {
        guard let owner, let binding, paired, whatsAppAllowed, !deviceBusy, !updatingWrites,
            let profile, profile == device?.profileID else { return }
        guard !enabling || (confirmedTest && state == "ready" && device?.canSendRemotely == true) else { return }
        updatingWrites = true
        whatsappDirect = false
        if case .writes(false) = change { writes = false }
        let current = generation
        let revision = UUID()
        sendRevision = revision
        invalidate()
        Task {
            defer { if sendRevision == revision { updatingWrites = false } }
            do {
                let flags = try await vault.flags(binding, peer: owner, device: profile, update: change)
                guard generation == current, sendRevision == revision, self.profile == profile,
                    whatsAppAllowed else { return }
                writes = flags.writes
                whatsappDirect = flags.direct
                notice = nil
            } catch { if generation == current { fail("Couldn’t save the change. The tunnel has stopped.") } }
        }
    }

    private func receive(_ m: [String: Any], _ current: UUID) {
        guard let op = m["op"] as? String else { return }
        if op == "exit" {
            fail("Connection lost. Check the client and Keychain.")
            return
        }
        if op == "state", let new = m["state"] as? String {
            if new == "failed" {
                fail("Client unavailable. Try again.")
                return
            }
            if new != "ready" { invalidate() }
            state = new
            notice = new == "offline" ? "The tunnel isn’t responding. Dot Connect will retry automatically. If this continues, check your network and tunnel permissions." : nil
            return
        }
        guard let tag = m["tag"] as? String, let peer = m["peer"] as? String, peer.utf8.count == 64 else {
            return
        }
        Task {
            var response = await handle(op, m, peer, current)
            guard generation == current, let job else { return }
            response["tag"] = tag
            do { try job.send(response) } catch { fail("Connection lost. Try again.") }
        }
    }
    private func handle(_ op: String, _ m: [String: Any], _ peer: String, _ current: UUID) async -> [String:
        Any]
    {
        guard generation == current, state == "ready", let device, let binding else { return [:] }
        if op == "connect" && owner == nil {
            if let pair = pairing, pair.expiry > .now {
                return peer == pair.peer ? ["code": pair.code] : [:]
            }
            guard ContinuousClock.now >= retryPair else { return [:] }
            let code = String(Int.random(in: 100000...999999))
            retryPair = .now + .seconds(30)
            pairing = (code, peer, .now + .seconds(180), 3)
            pending = true
            notice = nil
            Task {
                try? await Task.sleep(for: .seconds(181))
                if pairing?.code == code && generation == current {
                    pairing = nil
                    pending = false
                }
            }
            return ["code": code]
        }
        guard paired, peer == owner else { return [:] }
        if op.hasPrefix("mail_") { return await mailRPC(op, m, peer, current, binding) }
        let id = device.profileID
        let revision = sendRevision
        guard let flags = try? await vault.flags(binding, peer: peer, device: id),
            generation == current, state == "ready", paired, owner == peer
        else { return [:] }
        let shared = whatsAppAllowed && !deviceBusy && flags.allowed && id == profile && id == device.profileID
        let send = shared && writes && flags.writes && device.canSendRemotely
            && !updatingWrites && revision == sendRevision
        let direct = send && flags.direct && whatsappDirect
        if op == "access" || op == "connect" {
            var response: [String: Any] = [
                "paired": true, "online": shared && device.online, "writes": send, "direct": direct,
                "tested": shared && confirmedTest,
            ]
            if shared, m["read"] as? Bool == true, device.online { response["key"] = try? device.gatewayKey() }
            return response
        }
        guard shared else { return [:] }
        if op == "simulation" {
            guard let updated = try? await vault.flags(binding, peer: peer, device: id, update: .simulated),
                current == generation, profile == id, whatsAppAllowed
            else { return [:] }
            confirmedTest = updated.tested
            return ["ok": true]
        }
        guard send, let text = m["text"] as? String else { return [:] }
        if op == "prepare", let handle = m["handle"] as? String {
            guard let preview = await device.remotePreview(handle: handle, text: text), generation == current,
                whatsAppAllowed, device.profileID == profile, state == "ready", writes, device.online,
                revision == sendRevision, !updatingWrites, device.canSendRemotely
            else { return [:] }
            let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            transaction = (id, preview)
            return ["draft": id, "name": preview.name, "phone": preview.phone, "text": preview.text]
        }
        guard op == "confirm" || (op == "confirm_direct" && direct), let draft = transaction else { return [:] }
        transaction = nil
        guard draft.id == m["draft"] as? String, draft.preview.phone == m["phone"] as? String,
            draft.preview.name.utf8.elementsEqual((m["name"] as? String ?? "").utf8),
            draft.preview.text.utf8.elementsEqual(text.utf8)
        else {
            device.remoteCancel()
            return [:]
        }
        let result = await device.remoteConfirm(token: draft.preview.token)
        return ["result": result]
    }
}
