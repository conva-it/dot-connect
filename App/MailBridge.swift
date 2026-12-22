import CryptoKit
import Foundation

/// Only macOS can select a mailbox or unlock a credential. Python receives the
/// configuration for one explicitly approved mailbox over the inherited pipe.
struct RemoteMailbox {
    let account: MailAccount
    let identity: String

    init(account: MailAccount, version: UUID) throws {
        guard account.enabled else { throw AccountStoreError.disabled }
        self.account = account
        identity = try Self.bound(account, version.uuidString)
    }
    private static func bound(_ account: MailAccount, _ revision: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(account) + Data(revision.utf8)).map {
            String(format: "%02x", $0)
        }.joined()
    }
    static func find(_ id: UUID) throws -> Self {
        guard let (account, revision) = try AccountStore().mailSnapshot().first(where: { $0.0.id == id }) else {
            throw AccountStoreError.missing
        }
        return try Self(account: account, version: revision)
    }
    func secrets() throws -> MailSecrets {
        return try AccountStore().secrets(for: account)
    }
    func descriptor(_ rule: MailRule) throws -> [String: Any] {
        guard identity == rule.identity else { throw AccountStoreError.stale }
        return [
            "account_id": account.id.uuidString, "revision": rule.revision, "name": account.name,
            "attachments": rule.files && account.allowAttachments, "allowSend": account.allowSend,
            "direct": account.allowSend && rule.directAllowed,
            "send": account.allowSend && rule.tested && rule.send,
        ]
    }
    func config(_ rule: MailRule) throws -> [String: Any] {
        let info = try descriptor(rule)
        let credentials = try secrets()
        guard
            var result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any]
        else { throw AccountStoreError.storage }
        result["password"] = credentials.password
        if info["send"] as? Bool == true { result["smtpPassword"] = credentials.smtpPassword }
        result["directAllowed"] = info["direct"]
        result["sendVerified"] = info["send"]
        result["allowAttachments"] = info["attachments"]
        return result
    }
    static func active(_ rules: [String: MailRule]) -> [[String: Any]] {
        var list = [[String: Any]]()
        let snapshot = (try? AccountStore().mailSnapshot()) ?? []
        for (item, revision) in snapshot {
            guard let rule = rules[item.id.uuidString],
                let box = try? Self(account: item, version: revision),
                let info = try? box.descriptor(rule)
            else { continue }
            list.append(info)
        }
        return list
    }
}
