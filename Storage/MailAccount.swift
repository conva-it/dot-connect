import Foundation

/// User-editable metadata. Credentials are deliberately not part of this type.
struct MailAccount: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var name: String = ""
    var provider: String = "custom"
    var email: String = ""
    var login: String = ""
    var imapHost: String = ""
    var imapPort: Int = 993
    var smtpHost: String = ""
    var smtpPort: Int = 465
    var smtpLogin: String = ""
    var enabled: Bool = true
    var allowSend: Bool = false
    var allowAttachments: Bool = false

    func requiresNewCredentials(comparedTo old: MailAccount) -> Bool {
        binding != old.binding
    }

    /// The binding is stored alongside the secrets in the Keychain. Editing
    /// the JSON metadata cannot redirect saved credentials to another server.
    var binding: [String] {
        [id.uuidString, provider, email, login, imapHost.lowercased(), String(imapPort),
         smtpHost.lowercased(), String(smtpPort), smtpLogin]
    }

    func validate() throws {
        guard ["custom", "icloud", "google"].contains(provider) else {
            throw AccountStoreError.invalidAccount
        }
        guard !name.isEmpty, name.count <= 80,
              [name, email, login, smtpLogin].allSatisfy({
                  $0.utf8.count <= 512 && !$0.contains("\u{fffd}") && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) &&
                  !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
              }) else { throw AccountStoreError.invalidAccount }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard email.utf8.count <= 254, parts.count == 2, (1...64).contains(parts[0].utf8.count),
              !parts[0].hasPrefix("."), !parts[0].hasSuffix("."), !parts[0].contains(".."),
              parts[0].utf8.allSatisfy({ (33...126).contains($0) && !"(),:;<>[\\]\"".utf8.contains($0) }),
              Self.hostname(String(parts[1])) else { throw AccountStoreError.invalidIdentity }
        guard imapPort == 993, Self.hostname(imapHost),
              [465, 587].contains(smtpPort),
              (smtpHost.isEmpty ? (!allowSend && smtpLogin.isEmpty) : Self.hostname(smtpHost))
        else { throw AccountStoreError.invalidServer }
        // A preset may hide its host fields. Never trust a modified catalog
        // to redirect a new credential to a different mail provider.
        let preset: (imap: String, smtp: String, port: Int)
        switch provider {
        case "icloud": preset = ("imap.mail.me.com", "smtp.mail.me.com", 587)
        case "google": preset = ("imap.gmail.com", "smtp.gmail.com", 465)
        default: return
        }
        guard imapHost.lowercased() == preset.imap,
              smtpHost.isEmpty || (smtpHost.lowercased() == preset.smtp && smtpPort == preset.port)
        else { throw AccountStoreError.invalidServer }
    }

    private static func hostname(_ value: String) -> Bool {
        guard value.utf8.count <= 253, value.utf8.allSatisfy({ $0 < 128 }) else { return false }
        let labels = value.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2,
              tld.utf8.contains(where: { (97...122).contains($0) }),
              !["local", "localhost", "internal", "home", "lan", "localdomain", "arpa", "test", "invalid", "example", "onion"].contains(tld) else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
            label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }
}

struct MailSecrets {
    var password: String = ""
    var smtpPassword: String = ""

    func validate(for account: MailAccount) throws {
        guard !password.isEmpty, !account.smtpHost.isEmpty || smtpPassword.isEmpty,
              [password, smtpPassword].allSatisfy({
                  $0.utf8.count <= 4096 && !$0.contains("\u{fffd}") && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
              }) else { throw AccountStoreError.invalidPassword }
    }
}

enum AccountStoreError: LocalizedError, Equatable {
    case invalidAccount, invalidIdentity, invalidServer, invalidPassword, duplicate
    case missing, disabled, stale, credentialsRequired, keychain, storage, busy, pendingCleanup

    var errorDescription: String? {
        switch self {
        case .invalidAccount: return "Check the account name and type. Remove any leading or trailing spaces."
        case .invalidIdentity: return "Check the email address and IMAP username."
        case .invalidServer: return "Use public server names, IMAP port 993 and SMTP port 465 or 587."
        case .invalidPassword: return "Check your credentials and enter the IMAP password."
        case .duplicate: return "This mailbox is already set up in Dot Connect."
        case .missing: return "This mailbox is no longer available."
        case .disabled: return "Enable this mailbox before testing the connection."
        case .stale: return "Settings changed. Reopen this mailbox and try again."
        case .credentialsRequired: return "Reenter your credentials for these settings."
        case .keychain: return "Keychain is unavailable. Check access and try again."
        case .storage: return "Check the permissions and integrity of the local Dot Connect files."
        case .busy: return "Another mailbox operation is in progress. Try again shortly."
        case .pendingCleanup: return "Changes saved. Unlock Keychain and reopen Dot Connect to finish removing the old credentials."
        }
    }
}
