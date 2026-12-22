import Foundation

private final class FakeVault: WAVault {
    var value: WARecord?
    var failWrite = false
    func load() throws -> WARecord? { value }
    func store(_ record: WARecord) throws {
        if failWrite { throw WAError.keychain }
        value = record
    }
    func remove() throws { value = nil }
}

@MainActor private final class FakeJob: WAJob {
    var operation: WAOperation?
    var receive: (@MainActor (WAEvent) -> Void)?
    var closed = false
    var failLaunch = false
    var commands: [WACommand] = []
    var reply: ((WACommand) -> WAEvent?)?
    func write(_ command: WACommand) throws {
        precondition(!closed)
        commands.append(command)
        if let event = reply?(command) { receive?(event) }
    }
    func launch(_ operation: WAOperation, key: Data, receive: @escaping @MainActor (WAEvent) -> Void) throws {
        precondition(key.count == 32)
        guard !failLaunch else { throw WAError.integrity }
        self.operation = operation
        self.receive = receive
    }
    func event(_ name: String) { receive?(WAEvent(event: name)) }
    func close() { closed = true }
}

/// Synthetic session only. Never invoke the network helper or the system Keychain.
@MainActor @main struct WhatsAppTests {
    static func main() async throws {
        let vault = FakeVault()
        var jobs = [FakeJob]()
        func controller() -> WhatsAppController {
            WhatsAppController(vault: vault) {
                let job = FakeJob()
                jobs.append(job)
                return job
            }
        }
        let wa = controller()
        wa.start()
        precondition(jobs.isEmpty && !wa.linked && !wa.localData && wa.profileID == nil)
        precondition((try? wa.gatewayKey()) == nil)

        wa.pair()
        let first = jobs[0]
        precondition(first.operation == .pair && wa.pairing && !wa.linked)
        precondition(vault.value?.mode == .pairing)
        wa.pair()
        first.receive?(WAEvent(event: "qr", code: "synthetic", ttl: 1))
        precondition(wa.qr != nil && wa.expiration != nil)
        try await Task.sleep(for: .milliseconds(1250))
        precondition(wa.qr == nil && wa.expiration == nil)
        first.receive?(WAEvent(event: "qr", code: "synthetic-rotation", ttl: 20))
        wa.cancelPairing()
        precondition(first.closed && !wa.pairing && wa.qr == nil)
        first.event("paired")
        first.event("online")
        first.event("exit")
        controller().start()
        precondition(jobs.count == 1 && !wa.linked && (try? wa.gatewayKey()) == nil)

        wa.pair()
        let second = jobs[1]
        second.event("online")
        precondition(!wa.online && second.closed)
        second.event("exit")
        wa.pair()
        let third = jobs[2]
        first.event("exit")
        precondition(wa.pairing)
        third.receive?(WAEvent(event: "qr", code: "synthetic", ttl: 20))
        third.event("paired")
        let identity = wa.profileID
        precondition(identity != nil && wa.qr == nil && wa.linked && !wa.online && vault.value?.mode == .active)
        precondition((try? wa.gatewayKey()) == nil)
        third.event("online")
        let key = try wa.gatewayKey()
        precondition(Data(base64Encoded: key) == vault.value?.key)
        let original = vault.value
        vault.value = try WARecord.fresh()
        vault.value?.mode = .active
        precondition((try? wa.gatewayKey()) == nil)
        vault.value = original
        third.event("offline")
        precondition(!wa.online && (try? wa.gatewayKey()) == nil)
        third.event("online")
        wa.pause()
        precondition(third.closed && !wa.online && vault.value?.mode == .paused)
        third.event("exit")
        let paused = controller()
        paused.start()
        precondition(paused.linked && !paused.running && jobs.count == 3)
        paused.resume()
        precondition(jobs[3].operation == .sync && vault.value?.mode == .active)
        jobs[3].event("online")
        paused.stop()
        jobs[3].event("exit")
        precondition(!paused.online && (try? paused.gatewayKey()) == nil)
        let restored = controller()
        restored.start()
        precondition(jobs[4].operation == .sync && restored.profileID == identity)
        jobs[4].event("online")
        restored.unlink()
        precondition(restored.removing && !restored.linked && jobs[4].closed && jobs.count == 5)
        precondition((try? restored.gatewayKey()) == nil && restored.profileID == nil)
        let interrupted = controller()
        interrupted.start()
        interrupted.pair()
        precondition(interrupted.removalNeeded)
        precondition(jobs.count == 5 && vault.value?.mode == .removing)
        jobs[4].event("exit")
        precondition(jobs[5].operation == .unlink && vault.value != nil)
        jobs[5].event("unlinked")
        jobs[5].event("exit")
        precondition(!restored.localData && !restored.removing && !restored.removalNeeded && vault.value == nil)

        restored.pair()
        precondition(vault.value?.generation != identity)
        vault.failWrite = true
        jobs[6].event("paired")
        jobs[6].event("online")
        precondition(!restored.online && !restored.linked && jobs[6].closed)
        jobs[6].event("exit")
        vault.failWrite = false
        restored.pair()
        jobs[7].receive?(WAEvent(event: "error", reason: "synthetic-unsafe"))
        jobs[7].event("exit")
        precondition(restored.notice?.contains("synthetic-unsafe") == false)
        let broken = WhatsAppController(vault: vault) {
            let job = FakeJob()
            job.failLaunch = true
            return job
        }
        broken.pair()
        precondition(!broken.running && !broken.pairing && broken.notice != nil)
        restored.pair()
        jobs[8].event("paired")
        jobs[8].event("online")
        jobs[8].event("unlinked")
        jobs[8].event("exit")
        precondition(!restored.online && !restored.linked && !restored.localData && vault.value == nil)
        try await recovery()
        try await writing()
        try await remoteWriting()
        print("WhatsApp Swift · synthetic session lifecycle, QR, permission and error checks passed")
    }
}

extension WhatsAppTests {
    private static func waitForRetry(_ wa: WhatsAppController) async throws {
        for _ in 0..<200 {
            if !wa.reconnecting { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        precondition(!wa.reconnecting)
    }

    private static func recovery() async throws {
        for reason in ["connection", "unexpected", "stream_replaced", "client_outdated",
                       "temporary_limit", "storage", "busy", "untrusted", "pause", "stop", "changed"] {
            let vault = FakeVault()
            var record = try WARecord.fresh()
            record.mode = .active
            vault.value = record
            var jobs = [FakeJob]()
            let wa = WhatsAppController(vault: vault, delays: [.milliseconds(10), .milliseconds(10)]) {
                let job = FakeJob()
                jobs.append(job)
                return job
            }
            wa.start()
            jobs[0].event("online")
            if !["unexpected", "pause", "stop", "changed"].contains(reason) {
                jobs[0].receive?(WAEvent(event: "error", reason: reason))
            }
            jobs[0].event("exit")
            if reason == "pause" { wa.pause() }
            if reason == "stop" { wa.stop() }
            if reason == "changed" {
                var replacement = try WARecord.fresh()
                replacement.mode = .active
                vault.value = replacement
            }
            try await waitForRetry(wa)
            if ["unexpected", "connection"].contains(reason) {
                precondition(jobs.count == 2 && wa.profileID == record.generation)
                precondition(jobs[1].operation == .sync && jobs[1].commands.isEmpty)
                jobs[1].event("exit")
                try await waitForRetry(wa)
                precondition(jobs.count == 3 && jobs[2].operation == .sync)
                jobs[2].event("exit")
                precondition(!wa.reconnecting && !wa.online && wa.status == "Disconnected")
            } else {
                precondition(jobs.count == 1 && !wa.reconnecting)
                if reason == "client_outdated" { precondition(wa.notice?.contains("newer client") == true) }
                if reason == "stream_replaced" { precondition(wa.notice?.contains("open elsewhere") == true) }
                if reason == "temporary_limit" { precondition(wa.notice?.contains("temporarily limited") == true) }
                if reason == "pause" { precondition(wa.status == "Paused" && vault.value?.mode == .paused) }
                if reason == "untrusted" { precondition(wa.notice?.contains(reason) == false) }
            }
        }
    }

    fileprivate static func writing() async throws {
        let vault = FakeVault()
        // Fresh records have no sending grant.
        var record = try WARecord.fresh()
        record.mode = .active
        let serialized = try JSONEncoder().encode(record)
        let freshRecord = try JSONDecoder().decode(WARecord.self, from: serialized)
        precondition(freshRecord.allowsSending == nil)
        vault.value = freshRecord
        var job = FakeJob()
        let wa = WhatsAppController(vault: vault) { job }
        wa.start()
        job.event("online")
        let writer = wa.writer
        writer.begin()
        writer.search()
        precondition(!writer.editing && !writer.enabled && job.commands.isEmpty)
        writer.setAllowed(true)
        precondition(job.commands.count == 1 && job.commands.last?.enabled == true)
        precondition(vault.value?.allowsSending != true)
        writer.begin()
        precondition(!writer.editing)
        job.receive?(WAEvent(event: "send_permission", enabled: true))
        precondition(writer.enabled && vault.value?.allowsSending == true)

        let contact = WAContact(handle: String(repeating: "a", count: 32), name: "Test", phone: "+12025550123")
        let message = "Synthetic\nSample ☀"
        var tokenIndex = 0
        func draft() {
            writer.begin()
            writer.query = String(repeating: "a", count: 81)
            writer.search()
            precondition(writer.idle)
            writer.query = "Test"
            writer.search()
            precondition(job.commands.last?.op == .contacts && job.commands.last?.query == "Test")
            job.receive?(WAEvent(event: "contacts", contacts: [contact]))
            writer.choose("invalid")
            precondition(writer.selected == nil)
            writer.choose(contact.handle)
            precondition(writer.selected?.phone == contact.phone)
            for unsafe in ["", "  ", "a\u{202e}b", String(repeating: "🌱", count: 376)] {
                writer.text = unsafe
                writer.prepare()
                precondition(writer.idle)
            }
            writer.text = message
            writer.prepare()
            precondition(job.commands.last?.op == .prepare && job.commands.last?.text == message)
        }
        func preview(_ ttl: Int = 60) -> WAEvent {
            tokenIndex += 1
            return WAEvent(
                event: "preview", ttl: ttl, token: String(repeating: String(tokenIndex, radix: 16), count: 64),
                name: contact.name, phone: contact.phone, text: message)
        }
        func sentCount() -> Int { job.commands.filter { $0.op == .confirm }.count }

        draft()
        writer.cancel()
        job.receive?(preview())
        precondition(job.commands.last?.op == .cancel && writer.preview == nil)
        job.event("cancelled")
        draft()
        job.receive?(preview(1))
        let expired = writer.preview!
        try await Task.sleep(for: .milliseconds(1250))
        writer.confirm(expired)
        precondition(
            sentCount() == 0 && !writer.editing && writer.preview == nil && job.commands.last?.op == .cancel)
        job.event("cancelled")

        draft()
        job.receive?(preview())
        let cancelled = writer.preview!
        writer.cancel()
        job.event("cancelled")
        draft()
        job.receive?(preview())
        writer.confirm(cancelled)
        precondition(sentCount() == 0)
        let shown = writer.preview!
        writer.confirm(shown)
        writer.confirm(shown)
        precondition(!writer.editing && writer.text.isEmpty && writer.selected == nil && writer.preview == nil)
        precondition(sentCount() == 1 && job.commands.last?.text == nil && job.commands.last?.token != nil)
        job.event("sent")
        precondition(writer.idle && writer.notice == "Message sent.")

        draft()
        job.receive?(preview())
        let race = writer.preview!
        job.event("offline")
        writer.confirm(race)
        precondition(!writer.editing && !writer.enabled && sentCount() == 1)
        job.event("online")
        precondition(job.commands.last?.enabled == true && !writer.enabled)
        job.receive?(WAEvent(event: "send_permission", enabled: true))
        draft()
        job.receive?(preview())
        writer.confirm(writer.preview!)
        job.receive?(WAEvent(event: "send_error", reason: "synthetic-private-data"))
        precondition(sentCount() == 2 && writer.idle && writer.notice?.contains("uncertain") == true)
        precondition(writer.notice?.contains("synthetic-private-data") == false)
        draft()
        job.receive?(preview())
        wa.pause()
        precondition(!writer.enabled && writer.text.isEmpty && writer.preview == nil && sentCount() == 2)
        job.event("exit")

        func resume() {
            job = FakeJob()
            wa.resume()
            job.event("online")
            precondition(job.commands.last?.enabled == true)
            job.receive?(WAEvent(event: "send_permission", enabled: true))
        }
        resume()
        draft()
        var changed = preview()
        changed.phone = "+12025550124"
        job.receive?(changed)
        precondition(job.closed && !writer.enabled && sentCount() == 0 && writer.preview == nil)
        job.event("exit")
        resume()
        draft()
        var changedText = preview()
        changedText.text = message + "."
        job.receive?(changedText)
        precondition(job.closed && !writer.enabled && sentCount() == 0)
        job.event("exit")
        resume()
        draft()
        job.receive?(preview())
        let beforeChange = vault.value
        vault.value = try WARecord.fresh()
        vault.value?.mode = .active
        vault.value?.allowsSending = true
        writer.confirm(writer.preview!)
        precondition(job.closed && sentCount() == 0)
        job.event("exit")
        vault.value = beforeChange
        resume()
        writer.setAllowed(false)
        precondition(vault.value?.allowsSending == false)
        job.receive?(WAEvent(event: "send_permission", enabled: false))
        writer.begin()
        precondition(!writer.editing && !writer.enabled && vault.value?.allowsSending == false)
        print("WhatsApp Swift · local consent, recipient, preview, expiry, pause and simulated send passed")
    }
}

extension WhatsAppTests {
    fileprivate static func remoteWriting() async throws {
        let vault = FakeVault()
        var record = try WARecord.fresh()
        record.mode = .active
        vault.value = record
        let job = FakeJob()
        let wa = WhatsAppController(vault: vault) { job }
        let writer = wa.writer
        let id = String(repeating: "d", count: 64)
        let text = "Remote test\nCafé"
        let contact = WAContact(handle: String(repeating: "e", count: 32), name: "Test", phone: "+12025550123")
        let secret = String(repeating: "b", count: 64)
        var matches = [contact]
        var ttl = 60
        var body = text
        var phone = contact.phone
        var suspend: WACommand.Op?
        var sendResult = WAEvent(event: "sent")
        job.reply = { command in
            if suspend == command.op { return nil }
            switch command.op {
            case .permission: return WAEvent(event: "send_permission", enabled: command.enabled)
            case .lookup:
                precondition(command.id == id && command.query == nil && command.handle == nil)
                return WAEvent(event: "contacts", contacts: matches)
            case .prepare:
                precondition(command.handle == contact.handle && command.text == text)
                return WAEvent(
                    event: "preview", ttl: ttl, token: secret, name: contact.name, phone: phone, text: body)
            case .confirm:
                precondition(command.token == secret && command.text == nil && command.handle == nil)
                return sendResult
            case .cancel: return WAEvent(event: "cancelled")
            case .contacts: preconditionFailure()
            }
        }
        func attempts() -> Int { job.commands.filter { $0.op == .confirm }.count }
        func prepare() async -> RemotePreview? { await wa.remotePreview(handle: id, text: text) }
        func wait(_ operation: WACommand.Op) async {
            for _ in 0..<100 {
                if writer.pending == operation { return }
                await Task.yield()
            }
            preconditionFailure("Synthetic operation missing")
        }

        wa.start()
        job.event("online")
        var result = await prepare()
        precondition(result == nil && !wa.canSendRemotely && job.commands.isEmpty)
        writer.setAllowed(true)
        precondition(wa.canSendRemotely)
        result = await wa.remotePreview(handle: contact.handle, text: text)
        precondition(result == nil)
        result = await wa.remotePreview(handle: id, text: "abc\u{202e}")
        precondition(result == nil && job.commands.count == 1)
        writer.begin()
        result = await prepare()
        wa.remoteCancel()
        precondition(result == nil && writer.editing && job.commands.count == 1)
        writer.cancel()

        matches = [contact, contact]
        result = await prepare()
        precondition(result == nil && writer.idle && attempts() == 0)
        matches = [contact]
        phone = "+12025550124"
        result = await prepare()
        precondition(result == nil && writer.idle && attempts() == 0)
        phone = contact.phone
        body = text.decomposedStringWithCanonicalMapping
        result = await prepare()
        precondition(result == nil && writer.idle && attempts() == 0)
        body = text

        let reviewed = await prepare()!
        precondition(reviewed.text == text && reviewed.phone == phone && reviewed.name == contact.name)
        precondition(reviewed.token != secret && reviewed.token.count == 64 && wa.canSendRemotely)
        writer.begin()
        precondition(!writer.editing && writer.text.isEmpty && writer.preview == nil)
        result = await prepare()
        precondition(result == nil && !writer.idle)
        var outcome = await wa.remoteConfirm(token: secret)
        precondition(outcome == "unavailable" && attempts() == 0)
        outcome = await wa.remoteConfirm(token: reviewed.token)
        precondition(outcome == "sent" && attempts() == 1 && writer.idle)
        outcome = await wa.remoteConfirm(token: reviewed.token)
        precondition(outcome == "unavailable" && attempts() == 1)

        let cancelled = await prepare()!
        wa.remoteCancel()
        outcome = await wa.remoteConfirm(token: cancelled.token)
        precondition(outcome == "unavailable" && attempts() == 1)
        ttl = 1
        let timed = await prepare()!
        try await Task.sleep(for: .milliseconds(1250))
        outcome = await wa.remoteConfirm(token: timed.token)
        precondition(outcome != "sent" && writer.idle && attempts() == 1)
        ttl = 60

        suspend = .lookup
        let lookup = Task { await prepare() }
        await wait(.lookup)
        lookup.cancel()
        result = await lookup.value
        precondition(result == nil && !writer.idle)
        writer.begin()
        precondition(!writer.editing)
        suspend = nil
        job.receive?(WAEvent(event: "contacts", contacts: [contact]))
        precondition(writer.idle && job.commands.last?.op == .cancel)
        suspend = .prepare
        let late = Task { await prepare() }
        await wait(.prepare)
        wa.remoteCancel()
        result = await late.value
        precondition(result == nil && !writer.idle)
        suspend = nil
        job.receive?(
            WAEvent(event: "preview", ttl: 60, token: secret, name: contact.name, phone: phone, text: body))
        precondition(writer.idle && attempts() == 1)
        let revoked = await prepare()!
        writer.setAllowed(false)
        outcome = await wa.remoteConfirm(token: revoked.token)
        precondition(outcome == "unavailable" && !wa.canSendRemotely && vault.value?.allowsSending == false)
        writer.setAllowed(true)
        let identity = await prepare()!
        let previous = vault.value
        var newProfile = try WARecord.fresh()
        newProfile.mode = .active
        newProfile.allowsSending = true
        vault.value = newProfile
        outcome = await wa.remoteConfirm(token: identity.token)
        precondition(outcome == "unavailable" && !wa.canSendRemotely && attempts() == 1)
        vault.value = previous
        // A changed profile makes even cancellation on the old pipe unsafe.
        precondition(job.closed)
        job.event("exit")

        let replacement = FakeJob()
        replacement.reply = job.reply
        let reconnected = WhatsAppController(vault: vault) { replacement }
        reconnected.start()
        replacement.event("online")
        sendResult = WAEvent(event: "send_error", reason: "never-echo-this")
        let unknown = await reconnected.remotePreview(handle: id, text: text)!
        outcome = await reconnected.remoteConfirm(token: unknown.token)
        precondition(outcome == "unknown" && reconnected.writer.idle)
        suspend = .confirm
        let pending = await reconnected.remotePreview(handle: id, text: text)!
        let sending = Task { await reconnected.remoteConfirm(token: pending.token) }
        for _ in 0..<100 {
            if reconnected.writer.pending == .confirm { break }
            await Task.yield()
        }
        precondition(reconnected.writer.pending == .confirm)
        outcome = await reconnected.remoteConfirm(token: pending.token)
        precondition(outcome == "unavailable")
        replacement.event("offline")
        outcome = await sending.value
        precondition(outcome == "unknown" && !reconnected.canSendRemotely)
        replacement.event("online")
        outcome = await reconnected.remoteConfirm(token: pending.token)
        precondition(outcome == "unavailable" && replacement.commands.filter { $0.op == .confirm }.count == 2)
        let last = await reconnected.remotePreview(handle: id, text: text)!
        let abandoned = Task { await reconnected.remoteConfirm(token: last.token) }
        for _ in 0..<100 {
            if reconnected.writer.pending == .confirm { break }
            await Task.yield()
        }
        precondition(reconnected.writer.pending == .confirm)
        abandoned.cancel()
        outcome = await abandoned.value
        precondition(outcome == "unknown" && !reconnected.writer.idle)
        replacement.receive?(WAEvent(event: "send_error", reason: "unknown"))
        precondition(reconnected.writer.idle && replacement.commands.filter { $0.op == .confirm }.count == 3)
        print(
            "WhatsApp Swift · remote request, exact preview, revocation, local exclusion and single simulated send passed"
        )
    }
}
