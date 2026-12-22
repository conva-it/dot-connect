import Foundation

enum Page: String, CaseIterable, Identifiable {
    case setup = "ChatGPT"
    case credentials = "Tunnel key"
    case whatsapp = "WhatsApp"
    case connector = "Diagnostics"
    case overview = "Overview"
    case accounts = "Email accounts"
    case access = "Mail permissions"
    case events = "Activity"
    case settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .setup: return "bubble.left.and.text.bubble.right"
        case .credentials: return "key.horizontal"
        case .whatsapp: return "bubble.left.and.bubble.right"
        case .connector: return "stethoscope"
        case .overview: return "square.grid.2x2"
        case .accounts: return "envelope"
        case .access: return "lock.shield"
        case .events: return "waveform.path.ecg"
        case .settings: return "gearshape"
        }
    }
}

enum Provider: String, CaseIterable, Identifiable {
    case custom, icloud, google
    var id: String { rawValue }
    var title: String {
        switch self {
        case .custom: return "IMAP"
        case .icloud: return "iCloud Mail"
        case .google: return "Gmail"
        }
    }
    var symbol: String {
        switch self {
        case .custom: return "envelope.fill"
        case .icloud: return "icloud.fill"
        case .google: return "envelope.badge.fill"
        }
    }
    func configure(_ draft: inout MailAccount) {
        draft.provider = rawValue
        draft.login = ""
        draft.smtpLogin = ""
        switch self {
        case .custom:
            draft.imapHost = ""
            draft.smtpHost = ""
            draft.smtpPort = 465
        case .icloud:
            draft.imapHost = "imap.mail.me.com"
            draft.smtpHost = "smtp.mail.me.com"
            draft.smtpPort = 587
        case .google:
            draft.imapHost = "imap.gmail.com"
            draft.smtpHost = "smtp.gmail.com"
            draft.smtpPort = 465
        }
    }
}
extension MailAccount {
    var kind: Provider { Provider(rawValue: provider) ?? .custom }
    var user: String { login.isEmpty ? email : login }
    var smtpUser: String { smtpLogin.isEmpty ? user : smtpLogin }
    // An iCloud custom domain changes the visible sender, not the mailbox login.
    private static func appleMailbox(_ value: String) -> Bool {
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty
            && ["icloud.com", "me.com", "mac.com"].contains(parts[1].lowercased())
    }
    var iCloudAlias: Bool {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return kind == .icloud && address.contains("@") && !Self.appleMailbox(address)
    }
    var needsCloudLogin: Bool {
        guard iCloudAlias else { return false }
        let value = login.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || (value.contains("@") && !Self.appleMailbox(value))
    }
    var needsCloudSMTP: Bool {
        iCloudAlias && allowSend && !Self.appleMailbox(normalized().smtpUser)
    }
    func normalized() -> Self {
        var copy = self
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        copy.name = clean(name)
        copy.email = clean(email)
        copy.login = clean(login)
        copy.smtpLogin = clean(smtpLogin)
        copy.imapHost = clean(imapHost).lowercased()
        copy.smtpHost = clean(smtpHost).lowercased()
        return copy
    }
}
struct Entry: Identifiable {
    let id = UUID()
    var time = Date()
    var icon: String
    var title: String
}

struct JumpDestination: Identifiable {
    let page: Page
    var item: MailAccount?
    var id: String { item?.id.uuidString ?? page.rawValue }
    var title: String { item?.name ?? page.rawValue }
    var icon: String { item?.kind.symbol ?? page.icon }
    var category: String { item?.kind.title ?? "Page" }

    static func matches(_ query: String, accounts: [MailAccount]) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let pages: [Page] = [
            .overview, .accounts, .whatsapp, .setup, .access, .credentials, .connector, .events, .settings,
        ]
        let options = pages.map { Self(page: $0) } + accounts.map { Self(page: .accounts, item: $0) }
        return options.filter {
            term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)
                || $0.category.localizedCaseInsensitiveContains(term)
        }
    }
}
