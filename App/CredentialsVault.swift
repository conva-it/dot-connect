import Foundation
import Security

enum TunnelCredentialError: Error, Equatable {
    case identifier, key, scope, confirmation, keychain, changed
}

enum TunnelCredentialAction: String, Identifiable {
    case create, replace, remove
    var id: String { rawValue }
}

struct TunnelRuntime: Codable, Sendable {
    let tunnel: String
    let runtime: String
}

private struct TunnelGrant: Codable {
    let tunnel: String
    let peer: String
    var mail: [String: MailRule]? = nil
    var device: UUID? = nil
    var tested: Bool? = nil
    var writes: Bool? = nil
    var whatsappDirect: Bool? = nil
}

protocol TunnelVault {
    func exists() throws -> Bool
    func read() throws -> Data?
    func create(_ data: Data) throws
    func replace(_ data: Data) throws
    func remove() throws
}

private enum TunnelKeychain: TunnelVault {
    case credentials, grant

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: self == .credentials
                ? "it.convallaria.dotconnect.tunnel.v1" : "it.convallaria.dotconnect.tunnel.grant.v1",
            kSecAttrAccount as String: "dot-connect",
            kSecAttrSynchronizable as String: false,
        ]
    }

    func exists() throws -> Bool {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnAttributes as String] = true
        var attributes: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &attributes)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw TunnelCredentialError.keychain }
        return true
    }

    func read() throws -> Data? {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = value as? Data else {
            throw TunnelCredentialError.keychain
        }
        return bytes
    }

    func create(_ data: Data) throws {
        var entry = query
        entry[kSecAttrLabel as String] =
            self == .credentials
            ? "Dot Connect · Tunnel credentials" : "Dot Connect · ChatGPT pairing"
        entry[kSecValueData as String] = data
        let status = SecItemAdd(entry as CFDictionary, nil)
        if status == errSecDuplicateItem { throw TunnelCredentialError.changed }
        guard status == errSecSuccess else { throw TunnelCredentialError.keychain }
    }

    func replace(_ data: Data) throws {
        let changes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound { throw TunnelCredentialError.changed }
        guard status == errSecSuccess else { throw TunnelCredentialError.keychain }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound { throw TunnelCredentialError.changed }
        guard status == errSecSuccess else { throw TunnelCredentialError.keychain }
    }
}

#if SCREENSHOTS
    private struct PreviewTunnelVault: TunnelVault {
        func exists() throws -> Bool { false }
        func read() throws -> Data? { nil }
        func create(_ data: Data) throws { throw TunnelCredentialError.keychain }
        func replace(_ data: Data) throws { throw TunnelCredentialError.keychain }
        func remove() throws { throw TunnelCredentialError.keychain }
    }
#endif

actor TunnelCredentialStore {
    private let vault: any TunnelVault
    private let grants: any TunnelVault
    init(vault: any TunnelVault, grants: any TunnelVault) {
        self.vault = vault
        self.grants = grants
    }

    #if SCREENSHOTS
        static let local = TunnelCredentialStore(vault: PreviewTunnelVault(), grants: PreviewTunnelVault())
    #else
        static let local = TunnelCredentialStore(
            vault: TunnelKeychain.credentials,
            grants: TunnelKeychain.grant)
    #endif

    // The settings screen only needs an attributes query. The runtime alone
    // decodes the credentials, after explicit activation.
    func exists() throws -> Bool { try vault.exists() }

    func runtime() throws -> TunnelRuntime {
        guard var data = try vault.read() else { throw TunnelCredentialError.changed }
        defer { data.resetBytes(in: 0..<data.count) }
        guard data.count <= 4096,
            let fields = try? JSONDecoder().decode([String: String].self, from: data),
            fields.count == 2, let id = fields["tunnel_id"]
        else { throw TunnelCredentialError.keychain }
        guard let key = fields["runtime_key"] else { throw TunnelCredentialError.changed }
        try Self.validateFormat(identifier: id, key: key)
        return TunnelRuntime(tunnel: id, runtime: key)
    }

    private func saveGrant(_ grant: TunnelGrant) throws {
        let data = try JSONEncoder().encode(grant)
        guard data.count <= 32000 else { throw TunnelCredentialError.changed }
        try grants.replace(data)
    }

    // A WhatsApp grant belongs to one device. Replacing it always resets send permission.
    func allowDevice(_ device: UUID?, scope: String, peer: String) throws {
        var grant = try authorizedGrant(scope, peer)
        grant.device = device
        grant.tested = false
        grant.writes = false
        grant.whatsappDirect = nil
        try saveGrant(grant)
    }

    enum WhatsAppChange: Sendable {
        case simulated, writes(Bool), direct(Bool)
    }

    func flags(
        _ binding: String, peer: String, device: UUID?,
        update: WhatsAppChange? = nil
    ) throws -> (tested: Bool, writes: Bool, allowed: Bool, direct: Bool) {
        var grant = try authorizedGrant(binding, peer)
        guard let device, grant.device == device else {
            if update != nil { throw TunnelCredentialError.changed }
            return (false, false, false, false)
        }
        if let update {
            switch update {
            case .simulated:
                grant.tested = true
            case .writes(let value):
                guard !value || grant.tested == true else { throw TunnelCredentialError.confirmation }
                grant.writes = value
                grant.whatsappDirect = nil
            case .direct(let value):
                guard !value || (grant.tested == true && grant.writes == true)
                else { throw TunnelCredentialError.confirmation }
                grant.whatsappDirect = value
            }
            try saveGrant(grant)
        }
        let writes = grant.tested == true && grant.writes == true
        return (grant.tested == true, writes, true, writes && grant.whatsappDirect == true)
    }

    func pairedPeer(for tunnel: String) throws -> String? {
        try Self.validateTunnel(tunnel)
        guard var data = try grants.read() else { return nil }
        defer { data.resetBytes(in: 0..<data.count) }
        guard data.count <= 32000, let grant = try? JSONDecoder().decode(TunnelGrant.self, from: data)
        else { throw TunnelCredentialError.keychain }
        try Self.validateTunnel(grant.tunnel)
        try Self.validatePeer(grant.peer)
        return grant.tunnel == tunnel ? grant.peer : nil
    }

    // The caller supplies the selected tunnel. The grant neither contains a
    // runtime key nor needs access to a different connector's Keychain items.
    func pair(peer: String, for tunnel: String) throws {
        try Self.validateTunnel(tunnel)
        try Self.validatePeer(peer)
        var data = try JSONEncoder().encode(TunnelGrant(tunnel: tunnel, peer: peer))
        defer { data.resetBytes(in: 0..<data.count) }
        try grants.create(data)
    }

    func revoke() throws {
        do { try grants.remove() } catch TunnelCredentialError.changed { /* Already absent. */  }
    }

    private static func validatePeer(_ peer: String) throws {
        guard peer.utf8.count == 64,
            peer.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil
        else { throw TunnelCredentialError.changed }
    }

    private static func validateTunnel(_ identifier: String) throws {
        guard identifier.utf8.count == 39,
            identifier.range(of: #"^tunnel_[a-z0-9]{32}\z"#, options: .regularExpression) != nil
        else { throw TunnelCredentialError.identifier }
    }

    private static func validateFormat(identifier: String, key: String) throws {
        try validateTunnel(identifier)
        guard (32...512).contains(key.utf8.count),
            key.range(of: #"^sk-[a-zA-Z0-9_-]+\z"#, options: .regularExpression) != nil,
            !key.lowercased().hasPrefix("sk-admin")
        else { throw TunnelCredentialError.key }
    }

    // Only the syntax can be checked offline. Permission scope is declared by
    // the user, never inferred from the prefix or advertised as verified.
    static func validate(identifier: String, key: String, restricted: Bool) throws {
        try validateFormat(identifier: identifier, key: key)
        guard restricted else { throw TunnelCredentialError.scope }
    }

    func perform(
        _ action: TunnelCredentialAction, identifier: String = "", key: String = "",
        restricted: Bool = false, confirmed: Bool
    ) throws {
        guard confirmed else { throw TunnelCredentialError.confirmation }
        if action == .remove {
            guard try vault.exists() else { throw TunnelCredentialError.changed }
            try revoke()
            try vault.remove()
            return
        }
        try Self.validate(identifier: identifier, key: key, restricted: restricted)
        // Keep both fields in a single item. A failed update must never leave
        // a new key paired with an old identifier, or remove the previous item.
        var payload = try JSONEncoder().encode(["tunnel_id": identifier, "runtime_key": key])
        defer { payload.resetBytes(in: 0..<payload.count) }
        guard try vault.exists() == (action == .replace) else { throw TunnelCredentialError.changed }
        // Revoke first, including on same-tunnel key rotation. A crash or failed
        // write may require re-pairing but cannot grant access to new credentials.
        try revoke()
        if action == .create {
            try vault.create(payload)
        } else {
            try vault.replace(payload)
        }
    }
}

// These are consent receipts, never mailbox credentials. Removing the conversation
// atomically removes every mail grant together with the WhatsApp grant.
struct MailRule: Codable, Equatable, Sendable {
    let identity: String
    var revision = UUID().uuidString
    var tested = false
    var send = false
    var files = false
    var direct: Bool? = nil
    var directAllowed: Bool { tested && send && direct == true }
}

extension TunnelCredentialStore {
    func unlinkMail(_ id: UUID) throws {
        guard let data = try grants.read() else { return }
        let grant = try JSONDecoder().decode(TunnelGrant.self, from: data)
        if grant.mail?[id.uuidString] != nil {
            _ = try updateMail(grant.tunnel, peer: grant.peer, id: id, change: .deny)
        }
    }

    func mailRules(_ scope: String, peer: String) throws -> [String: MailRule] {
        try authorizedGrant(scope, peer).mail ?? [:]
    }
    private func authorizedGrant(_ scope: String, _ peer: String) throws -> TunnelGrant {
        guard let data = try grants.read(), data.count <= 32000,
            let value = try? JSONDecoder().decode(TunnelGrant.self, from: data),
            value.tunnel == scope, value.peer == peer
        else { throw TunnelCredentialError.changed }
        return value
    }
    enum MailChange: Sendable {
        case allow(String, Bool)
        case deny
        case simulated(String)
        case writes(Bool)
        case direct(Bool, revision: String)
        case files(Bool)
    }
    func updateMail(_ scope: String, peer: String, id: UUID, change: MailChange) throws -> [String: MailRule] {
        var grant = try authorizedGrant(scope, peer)
        var rules = grant.mail ?? [:]
        let key = id.uuidString
        switch change {
        case .allow(let identity, let files):
            guard !identity.isEmpty else { throw TunnelCredentialError.changed }
            rules[key] = MailRule(identity: identity, files: files)
        case .deny: rules[key] = nil
        default:
            guard var rule = rules[key] else { throw TunnelCredentialError.changed }
            switch change {
            case .simulated(let revision):
                guard rule.revision == revision else { throw TunnelCredentialError.changed }
                rule.tested = true
            case .writes(let value):
                guard !value || rule.tested else { throw TunnelCredentialError.confirmation }
                rule.send = value
                rule.direct = nil
            case .direct(let value, let revision):
                guard rule.revision == revision else { throw TunnelCredentialError.changed }
                guard !value || (rule.tested && rule.send) else { throw TunnelCredentialError.confirmation }
                rule.direct = value
            case .files(let value): rule.files = value
            default: throw TunnelCredentialError.changed
            }
            rule.revision = UUID().uuidString
            rules[key] = rule
        }
        grant.mail = rules
        try saveGrant(grant)
        return rules
    }
}
