import Foundation

// Compiled as an isolated test bundle with a copy of the exact signed worker.
// No contacts with live mail servers. The reserved domain is rejected before DNS.
@main struct Integration {
    static func main() {
        do {
            try check()
            print("Dot Connect integration OK")
        } catch {
            print("Integration failed: " + ((error as? AccountStoreError)?.errorDescription ?? "test error"))
            exit(1)
        }
    }
    static func check() throws {
        precondition(Worker.trusted(Worker.url))
        var account = MailAccount(name: "Demo", email: "sample@example.org", imapHost: "imap.example.org")
        let synthetic = MailSecrets(password: UUID().uuidString)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "dc-smoke-" + UUID().uuidString)
        let repo = AccountStore(directory: root, vault: LocalKeychain())
        try repo.save(account, secrets: synthetic)
        defer {
            try? repo.remove(account.id)
            try? FileManager.default.removeItem(at: root)
        }
        let restored = try repo.secrets(for: account)
        precondition(restored.password == synthetic.password)
        var extra = account
        extra.name = "Second"
        extra.email = "second@example.org"
        extra.id = UUID()
        try repo.save(extra, secrets: MailSecrets(password: UUID().uuidString))
        defer { try? repo.remove(extra.id) }
        let other = try repo.secrets(for: extra)
        precondition(other.password != restored.password)
        try repo.remove(extra.id)
        try repo.remove(account.id)
        let count = try repo.load().count
        precondition(count == 0)
        print("Keychain: two isolated synthetic entries saved, read and removed")
        // A DNS name rejected locally by the worker's stricter TLD validation.
        account.imapHost = "imap.a1"
        let report = Worker.verify(account, synthetic)
        precondition(report.code == "blocked_host" && !report.imap && !report.smtp)
        print("Swift-to-Go: stdin, validation, structured response OK")
    }
}
