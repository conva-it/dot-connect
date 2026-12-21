import Darwin
import Foundation

/// No Keychain operations and no use of the app's production directory.
private final class FakeVault: CredentialVault {
    var values: [UUID: Data] = [:]
    var reads = 0
    var failAdd = false
    var failDelete = false
    var onAdd: (() -> Void)?

    func add(_ payload: Data, id: UUID) throws {
        if failAdd || values[id] != nil { throw AccountStoreError.keychain }
        values[id] = payload
        onAdd?()
    }

    func read(id: UUID) throws -> Data {
        reads += 1
        guard let value = values[id] else { throw AccountStoreError.keychain }
        return value
    }

    func remove(id: UUID) throws {
        if failDelete { throw AccountStoreError.keychain }
        values.removeValue(forKey: id)
    }
}

private enum Failure: Error { case invalid }

@main
struct StorageTests {
    private static var checks = 0

    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else {
            print("Storage check failed at line \(line)")
            throw Failure.invalid
        }
        checks += 1
    }

    private static func expect(_ error: AccountStoreError, line: Int = #line, _ operation: () throws -> Void)
        throws
    {
        do {
            try operation()
            try check(false, line: line)
        } catch let actual as AccountStoreError {
            try check(actual == error, line: line)
        }
    }

    private static func example(_ number: Int) -> MailAccount {
        let address = "demo\(number)@example.org"
        return MailAccount(
            name: "Mailbox \(number)", email: address, login: address,
            imapHost: "imap.example.org", smtpHost: "smtp.example.org")
    }

    private static func run() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/dot-connect-tests-" + UUID().uuidString)
        try fm.createDirectory(
            at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let dir = root.appendingPathComponent("private")
        let json = dir.appendingPathComponent("accounts.json")
        let vault = FakeVault()
        let store = AccountStore(directory: dir, vault: vault)
        let first = example(1)
        let second = example(2)
        let one = MailSecrets(password: "fixture-password-one", smtpPassword: "fixture-smtp-only")
        let two = MailSecrets(password: "fixture-password-two")
        try check(try store.load().isEmpty)
        try expect(.credentialsRequired) { try store.save(first, secrets: nil) }
        try expect(.invalidPassword) { try store.save(first, secrets: MailSecrets()) }
        try store.save(first, secrets: one)
        try store.save(second, secrets: two)
        try check(vault.values.count == 2)
        let reopened = AccountStore(directory: dir, vault: vault)
        try check(try reopened.load() == [first, second])
        try check(vault.reads == 0)
        try check(try reopened.secrets(for: first).smtpPassword == one.smtpPassword)
        try check(try reopened.secrets(for: second).password == two.password)
        try check(try reopened.secrets(for: second).smtpPassword.isEmpty)
        let plain = try String(contentsOf: json, encoding: .utf8)
        try check(!plain.lowercased().contains("password") && !plain.contains("fixture-"))
        func permissions(_ url: URL) throws -> Int? {
            try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        try check(try permissions(dir) == 0o700)
        try check(try permissions(json) == 0o600)
        try check(try permissions(dir.appendingPathComponent("accounts.lock")) == 0o600)

        var duplicate = example(3)
        duplicate.email = first.email.uppercased()
        try expect(.duplicate) { try store.save(duplicate, secrets: one) }
        duplicate.email = "alias@example.org"
        duplicate.login = first.login.uppercased()
        try expect(.duplicate) { try store.save(duplicate, secrets: one) }
        var invalid = example(4)
        invalid.imapHost = "127.0.0.1"
        try expect(.invalidServer) { try store.save(invalid, secrets: one) }
        invalid.imapHost = "localhost"
        try expect(.invalidServer) { try store.save(invalid, secrets: one) }
        invalid.imapHost = "imap.example.org"
        invalid.smtpPort = 25
        try expect(.invalidServer) { try store.save(invalid, secrets: one) }
        invalid = example(4)
        invalid.email = "invalid\n@example.org"
        try expect(.invalidAccount) { try store.save(invalid, secrets: one) }
        invalid = example(4)
        invalid.email = "invalid..address@example.org"
        try expect(.invalidIdentity) { try store.save(invalid, secrets: one) }
        try check(vault.values.count == 2)

        for (provider, domain, port) in [("icloud", "mail.me.com", 587), ("google", "gmail.com", 465)] {
            var preset = example(5)
            preset.provider = provider
            preset.imapHost = "imap." + domain
            preset.smtpHost = "smtp." + domain
            preset.smtpPort = port
            preset.allowSend = true
            try store.save(preset, secrets: two)
            try check(try store.secrets(for: preset).password == two.password)
            for path in [\MailAccount.imapHost, \.smtpHost] {
                var altered = preset
                altered[keyPath: path] += ".example.org"
                try expect(.invalidServer) { try store.save(altered, secrets: one) }
            }
            var altered = preset
            altered.imapPort = 143
            try expect(.invalidServer) { try store.save(altered, secrets: one) }
            altered = preset
            altered.smtpPort = port == 465 ? 587 : 465
            try expect(.invalidServer) { try store.save(altered, secrets: one) }
            altered.allowSend = false
            try expect(.invalidServer) { try store.save(altered, secrets: one) }
            altered.smtpHost = ""
            altered.allowSend = true
            try expect(.invalidServer) { try store.save(altered, secrets: two) }
            altered.allowSend = false
            try store.save(altered, secrets: two)
            try check(try store.load().last == altered)
            try store.remove(preset.id)
        }

        for path in [\MailAccount.login, \.email, \.smtpLogin, \.imapHost, \.smtpHost] {
            var other = first
            other[keyPath: path] = "changed." + other[keyPath: path]
            try check(other.requiresNewCredentials(comparedTo: first))
            try expect(.credentialsRequired) { try store.save(other, secrets: nil) }
            try expect(.stale) { _ = try store.secrets(for: other) }
        }
        var newPort = first
        newPort.smtpPort = 587
        try expect(.credentialsRequired) { try store.save(newPort, secrets: nil) }
        var disabled = first
        disabled.enabled = false
        let oldReads = vault.reads
        try store.save(disabled, secrets: nil)
        try expect(.disabled) { _ = try store.secrets(for: first) }
        try expect(.disabled) { _ = try store.secrets(for: disabled) }
        try check(vault.reads == oldReads)
        try store.save(first, secrets: nil)
        try check(try store.secrets(for: first).password == one.password)

        // A modified JSON target cannot access the saved credential.
        let original = try String(contentsOf: json, encoding: .utf8)
        try original.replacingOccurrences(of: "imap.example.org", with: "wrong.example.org")
            .write(to: json, atomically: false, encoding: .utf8)
        let modified = try store.load()[0]
        try expect(.credentialsRequired) { _ = try store.secrets(for: modified) }
        try original.write(to: json, atomically: false, encoding: .utf8)

        let saved = vault.values
        let ids = Array(saved.keys)
        vault.values[ids[0]] = saved[ids[1]]
        vault.values[ids[1]] = saved[ids[0]]
        try expect(.credentialsRequired) { _ = try store.secrets(for: first) }
        try expect(.credentialsRequired) { _ = try store.secrets(for: second) }
        vault.values = saved
        vault.failAdd = true
        try expect(.keychain) { try store.save(newPort, secrets: two) }
        vault.failAdd = false
        try check(try store.load() == [first, second])
        try check(vault.values == saved)

        // Force a metadata commit failure after the new secret is created.
        // Restore the metadata file and check recovery of the previous revision.
        let parked = dir.appendingPathComponent("parked")
        vault.onAdd = {
            try? fm.moveItem(at: json, to: parked)
            try? fm.createDirectory(at: json, withIntermediateDirectories: false)
        }
        try expect(.storage) { try store.save(newPort, secrets: two) }
        vault.onAdd = nil
        try fm.removeItem(at: json)
        try fm.moveItem(at: parked, to: json)
        try check(try store.load() == [first, second])
        try check(vault.values == saved)
        try store.save(newPort, secrets: two)
        try check(vault.values.count == 2)
        try check(try store.secrets(for: newPort).password == two.password)
        try expect(.stale) { _ = try store.secrets(for: first) }

        vault.failDelete = true
        try expect(.pendingCleanup) { try store.remove(second.id) }
        try check(try store.load() == [newPort])
        try expect(.missing) { _ = try store.secrets(for: second) }
        vault.failDelete = false
        try check(try reopened.load() == [newPort])
        try check(vault.values.count == 1)
        try store.remove(first.id)
        try check(try store.load().isEmpty)
        try check(vault.values.isEmpty)

        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: json.path)
        try expect(.storage) { _ = try store.load() }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: json.path)
        try Data("malformed".utf8).write(to: json)
        try expect(.storage) { try store.save(first, secrets: one) }
        try check(vault.values.isEmpty)
        try fm.removeItem(at: json)
        try fm.createSymbolicLink(at: json, withDestinationURL: dir.appendingPathComponent("accounts.lock"))
        try expect(.storage) { _ = try store.load() }
        let link = root.appendingPathComponent("alternate")
        try fm.createSymbolicLink(at: link, withDestinationURL: dir)
        try expect(.storage) { _ = try AccountStore(directory: link, vault: vault).load() }
    }

    static func main() {
        do {
            try run()
            print("Storage: \(checks) checks passed (synthetic vault)")
        } catch {
            print("Storage tests failed")
            exit(1)
        }
    }
}
