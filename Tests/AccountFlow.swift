import Foundation

private final class FakeVault: CredentialVault {
    var values = [UUID: Data]()
    func add(_ payload: Data, id: UUID) throws { values[id] = payload }
    func read(id: UUID) throws -> Data {
        guard let value = values[id] else { throw AccountStoreError.keychain }
        return value
    }
    func remove(id: UUID) throws { values[id] = nil }
}

@main @MainActor struct AccountFlow {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dc-flow-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let memory = FakeVault()
        let repo = AccountStore(directory: dir, vault: memory)
        let model = Center(store: repo)
        let suite = "test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(WelcomePolicy.shouldPresent(defaults: defaults, existingInstall: false))
        precondition(WelcomePolicy.shouldPresent(defaults: defaults, existingInstall: true))
        model.welcome = true
        model.closeWelcome(nil, defaults: defaults)
        precondition(!model.welcome && model.page == .overview)
        precondition(!WelcomePolicy.shouldPresent(defaults: defaults, existingInstall: false))
        defaults.removeObject(forKey: WelcomePolicy.key)
        precondition(!WelcomePolicy.shouldPresent(defaults: defaults, existingInstall: true))
        for page in [Page.accounts, .whatsapp, .setup] {
            model.welcome = true
            model.closeWelcome(page, defaults: defaults)
            precondition(!model.welcome && model.page == page && model.edit == nil)
        }
        model.page = .overview
        print("Quick start: first launch, relaunch, upgrade, skip and navigation OK")
        model.reload()
        precondition(model.loaded && model.accounts.isEmpty)
        var alias = MailAccount(name: "Work", email: "work@example.org")
        Provider.icloud.configure(&alias)
        alias.allowSend = true
        precondition(alias.iCloudAlias && alias.needsCloudLogin && alias.needsCloudSMTP)
        alias.login = alias.email
        precondition(alias.needsCloudLogin)
        alias.login = "demo"
        precondition(!alias.needsCloudLogin && alias.needsCloudSMTP)
        alias.login = "demo@icloud.com"
        precondition(!alias.needsCloudLogin && !alias.needsCloudSMTP)
        alias.smtpLogin = alias.email
        precondition(alias.needsCloudSMTP)
        Provider.custom.configure(&alias)
        precondition(!alias.iCloudAlias && !alias.needsCloudLogin && !alias.needsCloudSMTP)
        let credentials = MailSecrets(password: UUID().uuidString)
        for provider in [Provider.icloud, .google, .custom] {
            var a = MailAccount(name: "  " + provider.title + "  ", email: provider.rawValue + "@example.org")
            provider.configure(&a)
            if provider == .custom { a.imapHost = "imap.example.org" }
            let saved = await model.save(a.normalized(), credentials)
            precondition(saved == nil)
        }
        let reloaded = Center(store: repo)
        reloaded.reload()
        precondition(reloaded.accounts == model.accounts && memory.values.count == 3)
        let options = JumpDestination.matches("", accounts: model.accounts)
        precondition(Set(options.map(\.id)).count == Page.allCases.count + 3)
        let found = JumpDestination.matches("  gMaIL ", accounts: model.accounts)
        precondition(found.count == 1 && found.first?.item?.id == model.accounts[1].id)
        precondition(JumpDestination.matches("@example.org", accounts: model.accounts).isEmpty)
        precondition(JumpDestination.matches("permission", accounts: []).first?.page == .access)
        print("Quick find: all pages, selected account, hidden addresses and partial matches passed")
        var a = reloaded.accounts[1]
        precondition(a.kind == .google && !a.allowSend && !a.allowAttachments)
        model.openAccount(a)
        precondition(model.page == .accounts && model.selection == a.id)
        a.name = "Studio"
        a.allowSend = true
        a.allowAttachments = true
        let changed = await model.save(a, nil)
        precondition(changed == nil && model.accounts[1] == a)
        a.enabled = false
        let paused = await model.save(a, nil)
        precondition(paused == nil && !model.accounts[1].enabled)
        model.verify(a)
        precondition(model.checking == nil)
        a.enabled = true
        let enabled = await model.save(a, nil)
        precondition(enabled == nil)
        var changedServer = model.accounts[2]
        changedServer.imapHost = "other.example.org"
        let issue = await model.save(changedServer, nil)
        precondition(issue != nil && model.accounts[2].imapHost != changedServer.imapHost)
        model.delete(a)
        while model.busy { try await Task.sleep(for: .milliseconds(20)) }
        precondition(model.accounts.count == 2 && memory.values.count == 2 && model.selection == nil)
        precondition(
            !model.history.contains(where: { $0.title.contains("@") || $0.title.contains(credentials.password) }
            ))
        print(
            "Account flow OK: presets, persistence, changes, suspension, account isolation, deletion, event privacy"
        )
    }
}
