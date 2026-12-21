import Foundation

enum Page: String, CaseIterable, Identifiable {
    case setup = "ChatGPT"
    case credentials = "Tunnel key"
    case whatsapp = "WhatsApp"
    case connector = "Diagnostics"
    case overview = "Home"
    case accounts = "Email accounts"
    case access = "Mail permissions"
    case events = "Activity"
    case settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .setup: return "sparkles"
        case .credentials: return "key.horizontal"
        case .whatsapp: return "bubble.left.and.bubble.right"
        case .connector: return "point.3.connected.trianglepath.dotted"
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
