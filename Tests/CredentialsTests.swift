import Foundation

private final class SyntheticTunnelVault: TunnelVault {
    var payload: Data?
    var fail = false
    var writes = 0
    var reads = 0

    func exists() throws -> Bool {
        guard !fail else { throw TunnelCredentialError.keychain }
        return payload != nil
    }

    func read() throws -> Data? {
        guard !fail else { throw TunnelCredentialError.keychain }
        reads += 1
        return payload
    }

    func create(_ data: Data) throws {
        guard try !exists() else { throw TunnelCredentialError.changed }
        payload = data
        writes += 1
    }

    func replace(_ data: Data) throws {
        guard try exists() else { throw TunnelCredentialError.changed }
        payload = data
        writes += 1
    }

    func remove() throws {
        guard try exists() else { throw TunnelCredentialError.changed }
        payload = nil
        writes += 1
    }
}

@main struct CredentialsTests {
    static func main() async throws {
        let vault = SyntheticTunnelVault()
        let grants = SyntheticTunnelVault()
        let store = TunnelCredentialStore(vault: vault, grants: grants)
        let id = "tunnel_" + String(repeating: "a", count: 32)
        let key = "sk-" + String(repeating: "synthetic_", count: 7)
        var checks = 0
        func check(_ condition: Bool) {
            precondition(condition, "Unexpected credential store state")
            checks += 1
        }
        func rejected(_ reason: TunnelCredentialError, _ operation: () async throws -> Void) async {
            let count = vault.writes
            do {
                try await operation()
                preconditionFailure("An unapproved credential change was accepted")
            } catch {
                check((error as? TunnelCredentialError) == reason && vault.writes == count)
            }
        }

        check(try await !store.exists())
        check(vault.reads == 0)
        await rejected(.changed) { _ = try await store.runtime() }
        let peer = String(repeating: "abc012ef", count: 8)
        let another = String(repeating: "5", count: 64)
        try await store.revoke()
        check(try await store.pairedPeer(for: id) == nil)
        for invalid in [
            peer.uppercased(), String(peer.dropLast()), peer + "\n", String(repeating: "g", count: 64),
        ] {
            await rejected(.changed) { try await store.pair(peer: invalid, for: id) }
        }
        await rejected(.identifier) { try await store.pair(peer: peer, for: id + " ") }
        check(grants.writes == 0)
        try await store.pair(peer: peer, for: id)
        check(try await store.pairedPeer(for: id) == peer)
        check(vault.reads == 1 && vault.writes == 0 && grants.writes == 1)
        for action in [TunnelCredentialAction.create, .replace, .remove] {
            await rejected(.confirmation) {
                try await store.perform(action, identifier: id, key: key, restricted: true, confirmed: false)
            }
        }
        for invalid in [id + "\n", String(id.dropLast()), "x" + id, id.uppercased(), ""] {
            await rejected(.identifier) {
                try await store.perform(
                    .create, identifier: invalid, key: key, restricted: true, confirmed: true)
            }
        }
        for invalid in [
            "sk-admin-" + key, key + "\n", key + "…", "sk-fake", key + " ", String(repeating: key, count: 10),
        ] {
            await rejected(.key) {
                try await store.perform(
                    .create, identifier: id, key: invalid, restricted: true, confirmed: true)
            }
        }
        await rejected(.scope) {
            try await store.perform(.create, identifier: id, key: key, confirmed: true)
        }
        await rejected(.changed) {
            try await store.perform(.replace, identifier: id, key: key, restricted: true, confirmed: true)
        }

        try await store.perform(.create, identifier: id, key: key, restricted: true, confirmed: true)
        check(try await store.exists())
        check(try await store.pairedPeer(for: id) == nil)
        let runtime = try await store.runtime()
        check(runtime.tunnel == id && runtime.runtime == key)
        let wire = try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(runtime))
        check(wire == ["tunnel": id, "runtime": key])
        let old = try JSONDecoder().decode([String: String].self, from: vault.payload!)
        check(old == ["tunnel_id": id, "runtime_key": key] && vault.writes == 1)
        let nextID = "tunnel_" + String(repeating: "b", count: 32)
        let nextKey = key + "replacement"
        try await store.pair(peer: peer, for: id)
        check(try await store.pairedPeer(for: nextID) == nil)
        let grant = try JSONDecoder().decode([String: String].self, from: grants.payload!)
        check(grant == ["tunnel": id, "peer": peer])
        await rejected(.changed) { try await store.pair(peer: another, for: id) }
        await rejected(.changed) { try await store.pair(peer: another, for: nextID) }
        check(try await store.pairedPeer(for: id) == peer)
        grants.fail = true
        await rejected(.keychain) { _ = try await store.pairedPeer(for: id) }
        await rejected(.keychain) { try await store.revoke() }
        await rejected(.keychain) {
            try await store.perform(.replace, identifier: id, key: nextKey, restricted: true, confirmed: true)
        }
        await rejected(.keychain) { try await store.perform(.remove, confirmed: true) }
        grants.fail = false
        await rejected(.changed) {
            try await store.perform(
                .create, identifier: nextID, key: nextKey, restricted: true, confirmed: true)
        }
        vault.fail = true
        await rejected(.keychain) { _ = try await store.exists() }
        await rejected(.keychain) { _ = try await store.runtime() }
        await rejected(.keychain) {
            try await store.perform(
                .replace, identifier: nextID, key: nextKey, restricted: true, confirmed: true)
        }
        await rejected(.keychain) { try await store.perform(.remove, confirmed: true) }
        vault.fail = false
        check(try await store.pairedPeer(for: id) == peer)
        check(try JSONDecoder().decode([String: String].self, from: vault.payload!) == old)
        try await store.perform(.replace, identifier: nextID, key: nextKey, restricted: true, confirmed: true)
        let new = try JSONDecoder().decode([String: String].self, from: vault.payload!)
        check(new == ["tunnel_id": nextID, "runtime_key": nextKey] && vault.writes == 2)
        check(try await store.pairedPeer(for: id) == nil)
        try await store.pair(peer: another, for: nextID)
        try await store.perform(.replace, identifier: nextID, key: key, restricted: true, confirmed: true)
        check(try await store.pairedPeer(for: nextID) == nil)
        try await store.pair(peer: peer, for: nextID)
        await rejected(.confirmation) { try await store.perform(.remove, confirmed: false) }
        check(try await store.pairedPeer(for: nextID) == peer)
        try await store.perform(.remove, confirmed: true)
        check(try await !store.exists())
        check(vault.writes == 4 && grants.payload == nil)
        try await store.revoke()
        try await store.revoke()
        vault.payload = try JSONEncoder().encode(["tunnel_id": id, "source": "external"])
        await rejected(.changed) { _ = try await store.runtime() }
        vault.payload = Data("{}".utf8)
        grants.payload = Data("{}".utf8)
        await rejected(.keychain) { _ = try await store.runtime() }
        await rejected(.keychain) { _ = try await store.pairedPeer(for: id) }
        grants.payload = try JSONEncoder().encode(["tunnel": id, "peer": peer.uppercased()])
        await rejected(.changed) { _ = try await store.pairedPeer(for: id) }
        vault.payload = try JSONEncoder().encode(["tunnel_id": id, "runtime_key": "sk-admin-" + key])
        await rejected(.key) { _ = try await store.runtime() }
        try await store.revoke()
        check(grants.payload == nil)
        try await store.pair(peer: peer, for: id)
        let account = UUID()
        let other = UUID()
        // An existing 0.8 grant can still send with approval after upgrading.
        let legacyPhone = UUID()
        let legacy: [String: Any] = [
            "tunnel": id, "peer": peer, "device": legacyPhone.uuidString, "tested": true, "writes": true,
            "mail": [
                account.uuidString: [
                    "identity": "fixture", "revision": "legacy", "tested": true, "send": true, "files": false,
                ]
            ],
        ]
        grants.payload = try JSONSerialization.data(withJSONObject: legacy)
        let oldPhone = try await store.flags(id, peer: peer, device: legacyPhone)
        let oldMail = try await store.mailRules(id, peer: peer)[account.uuidString]!
        check(oldPhone.writes && !oldPhone.direct)
        check(oldMail.send && !oldMail.directAllowed)
        try await store.allowDevice(nil, scope: id, peer: peer)
        let rules = try await store.updateMail(id, peer: peer, id: account, change: .allow("synthetic", true))
        let version = rules[account.uuidString]!.revision
        check(rules[account.uuidString]?.send == false)
        await rejected(.confirmation) {
            _ = try await store.updateMail(
                id, peer: peer, id: account, change: .direct(true, revision: version))
        }
        await rejected(.confirmation) {
            _ = try await store.updateMail(id, peer: peer, id: account, change: .writes(true))
        }
        await rejected(.changed) {
            _ = try await store.updateMail(id, peer: another, id: account, change: .deny)
        }
        await rejected(.changed) {
            _ = try await store.updateMail(id, peer: peer, id: other, change: .simulated(version))
        }
        _ = try await store.updateMail(id, peer: peer, id: account, change: .simulated(version))
        await rejected(.changed) {
            _ = try await store.updateMail(id, peer: peer, id: account, change: .simulated(version))
        }
        _ = try await store.updateMail(id, peer: peer, id: account, change: .writes(true))
        let rule = try await store.mailRules(id, peer: peer)[account.uuidString]!
        check(!rule.directAllowed)
        await rejected(.changed) {
            _ = try await store.updateMail(
                id, peer: peer, id: account, change: .direct(true, revision: "stale"))
        }
        let opted = try await store.updateMail(
            id, peer: peer, id: account, change: .direct(true, revision: rule.revision))
        check(opted[account.uuidString]?.directAllowed == true)
        let phone = UUID()
        check(try await !store.flags(id, peer: peer, device: nil).allowed)
        await rejected(.changed) {
            _ = try await store.flags(id, peer: peer, device: phone, update: .simulated)
        }
        try await store.allowDevice(phone, scope: id, peer: peer)
        await rejected(.confirmation) {
            _ = try await store.flags(id, peer: peer, device: phone, update: .writes(true))
        }
        _ = try await store.flags(id, peer: peer, device: phone, update: .simulated)
        await rejected(.confirmation) {
            _ = try await store.flags(id, peer: peer, device: phone, update: .direct(true))
        }
        check(try await store.flags(id, peer: peer, device: phone, update: .writes(true)).writes)
        check(try await !store.flags(id, peer: peer, device: UUID()).allowed)
        check(try await !store.flags(id, peer: peer, device: phone).direct)
        check(try await store.flags(id, peer: peer, device: phone, update: .direct(true)).direct)
        check(try await !store.flags(id, peer: peer, device: phone, update: .writes(false)).direct)
        check(try await !store.flags(id, peer: peer, device: phone, update: .writes(true)).direct)
        check(try await store.flags(id, peer: peer, device: phone, update: .direct(true)).direct)
        try await store.allowDevice(nil, scope: id, peer: peer)
        check(try await !store.flags(id, peer: peer, device: phone).allowed)
        check(try await store.pairedPeer(for: id) == peer)
        check(try await store.mailRules(id, peer: peer)[account.uuidString]?.send == true)
        check(try await store.mailRules(id, peer: peer)[account.uuidString]?.directAllowed == true)
        _ = try await store.updateMail(id, peer: peer, id: account, change: .writes(false))
        let restored = try await store.updateMail(id, peer: peer, id: account, change: .writes(true))
        check(restored[account.uuidString]?.directAllowed == false)
        _ = try await store.updateMail(id, peer: peer, id: account, change: .deny)
        check(try await store.mailRules(id, peer: peer).isEmpty)
        try await store.revoke()
        await rejected(.changed) { _ = try await store.mailRules(id, peer: peer) }
        print("Tunnel credentials · \(checks) synthetic checks passed")
    }
}
