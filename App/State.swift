import ServiceManagement
import SwiftUI

struct EditRequest: Identifiable {
    let id = UUID()
    var original: MailAccount?
    var provider: Provider = .custom
}

enum WelcomePolicy {
    static let key = "didSeeQuickStart"

    // Snapshot before loading the account store, which creates the support folder.
    static func shouldPresent(defaults: UserDefaults, existingInstall: Bool) -> Bool {
        if let seen = defaults.object(forKey: key) as? Bool { return !seen }
        defaults.set(existingInstall, forKey: key)
        return !existingInstall
    }
}

@MainActor
final class Center: ObservableObject {
    @Published var accounts: [MailAccount] = []
    @Published var page = Page.overview
    @Published var welcome = false

    func closeWelcome(_ destination: Page?, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: WelcomePolicy.key)
        welcome = false
        if destination == .accounts { selection = nil }
        if let destination { page = destination }
    }
    @Published var selection: UUID?
    @Published var edit: EditRequest?
    @Published var alert: String?
    @Published var history: [Entry] = []
    @Published var reports: [UUID: CheckResult] = [:]
    @Published var checking: UUID?
    @Published var loaded = false
    @Published var busy = false
    @Published var starting = SMAppService.mainApp.status
    var invalidateMail: ((UUID) async throws -> Void)?
    private let store: AccountStore
    private var started = false
    init(store: AccountStore = AccountStore()) { self.store = store }

    func start() {
        guard !started else { return }
        started = true
        reload()
        record("Dot Connect started", "power")
    }
    func reload() {
        do {
            accounts = try store.load()
            loaded = true
        } catch {
            loaded = false
            accounts = []
            alert = message(error)
        }
        starting = SMAppService.mainApp.status
    }
    func message(_ error: Error) -> String {
        (error as? AccountStoreError)?.errorDescription ?? "Couldn’t complete the operation. Try again."
    }
    func record(_ text: String, _ symbol: String) {
        history.insert(Entry(icon: symbol, title: text), at: 0)
        history = Array(history.prefix(60))
    }
    func openAccount(_ account: MailAccount) {
        selection = account.id
        page = .accounts
    }
    func add(_ provider: Provider = .custom) {
        guard !busy && loaded else { return }
        edit = EditRequest(provider: provider)
    }
    func save(_ account: MailAccount, _ secrets: MailSecrets?) async -> String? {
        guard !busy && checking != account.id else { return message(AccountStoreError.busy) }
        busy = true
        defer { busy = false }
        let existing = accounts.first(where: { $0.id == account.id })
        do {
            let repo = store
            if let existing, existing != account || secrets != nil { try await invalidateMail?(account.id) }
            try await Task.detached { try repo.save(account, secrets: secrets) }.value
            if existing?.binding != account.binding || secrets != nil
                || existing?.allowSend != account.allowSend || !account.enabled
            {
                reports[account.id] = nil
            }
            record(existing == nil ? "Local account added" : "Local account updated", "person.crop.circle")
            reload()
            return nil
        } catch {
            reload()
            return message(error)
        }
    }
    func change(_ value: MailAccount) {
        Task { if let issue = await save(value, nil) { alert = issue } }
    }
    func delete(_ value: MailAccount) {
        guard !busy && checking != value.id else { return }
        busy = true
        Task {
            defer {
                busy = false
                reload()
            }
            do {
                let repo = store
                try await invalidateMail?(value.id)
                try await Task.detached { try repo.remove(value.id) }.value
                reports[value.id] = nil
                selection = nil
                record("Local account removed", "trash")
            } catch { alert = message(error) }
        }
    }
    func verify(_ account: MailAccount) {
        guard checking == nil && account.enabled && !busy else { return }
        checking = account.id
        reports[account.id] = nil
        Task {
            defer { checking = nil }
            let repo = store
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let secrets = try repo.secrets(for: account)
                    return Worker.verify(account, secrets)
                }.value
                guard accounts.contains(account) else { return }
                reports[account.id] = result
                record(
                    result.ok ? "Sign-in verified" : "Sign-in check failed",
                    result.ok ? "checkmark.circle" : "exclamationmark.triangle")
            } catch { alert = message(error) }
        }
    }
    func login(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            record("Login settings updated", "gearshape")
        } catch { alert = "Check Login Items in System Settings and try again." }
        starting = SMAppService.mainApp.status
    }
}
