import Foundation
import Darwin

/// The metadata and Keychain are two separate stores. The unreferenced
/// revision in pendingRemoval is safe to remove after any interruption.
private struct Catalog: Codable {
    struct Entry: Codable {
        var account: MailAccount
        let revision: UUID
    }

    var version = 1
    var entries: [Entry] = []
    var pendingRemoval: UUID?

    func validate() throws {
        guard version == 1, entries.count <= 512,
              Set(entries.map { $0.account.id }).count == entries.count,
              Set(entries.map { $0.revision }).count == entries.count,
              !entries.contains(where: { $0.revision == pendingRemoval }) else {
            throw AccountStoreError.storage
        }
        var addresses = Set<String>()
        var identities = Set<[String]>()
        for item in entries {
            let a = item.account
            try a.validate()
            let user = a.login.isEmpty ? a.email : a.login
            guard addresses.insert(a.email.lowercased()).inserted,
                  identities.insert([a.imapHost.lowercased(), user.lowercased()]).inserted else {
                throw AccountStoreError.duplicate
            }
        }
    }
}

/// Encoded ONLY to a buffer passed to Security.framework. Never written to
/// the metadata directory. Revision binding prevents replay across entries.
private struct CredentialRecord: Codable {
    let revision: UUID
    let binding: [String]
    let password: String
    let smtpPassword: String
}

final class AccountStore {
    private let directory: URL
    private let vault: CredentialVault

    convenience init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.init(directory: home.appendingPathComponent("Library/Application Support/DotConnectOSS", isDirectory: true),
                  vault: LocalKeychain())
    }

    init(directory: URL, vault: CredentialVault) {
        self.directory = directory
        self.vault = vault
    }

    func load() throws -> [MailAccount] {
        try locked { file, catalog in
            // An inaccessible Keychain must not hide already committed
            // account settings. Mutations retry cleanup before new writes.
            if catalog.pendingRemoval != nil { _ = try? finish(catalog, file) }
            return catalog.entries.map { $0.account }
        }
    }

    func mailSnapshot() throws -> [(MailAccount,UUID)] {
        try locked { _,catalog in catalog.entries.map { ($0.account,$0.revision) } }
    }

    func save(_ account: MailAccount, secrets: MailSecrets?) throws {
        try account.validate()
        try secrets?.validate(for: account)
        try locked { file, original in
            let before = try finish(original, file)
            var after = before
            let i = before.entries.firstIndex { $0.account.id == account.id }
            let previous = i.map { before.entries[$0] }
            if secrets == nil {
                guard let previous, !account.requiresNewCredentials(comparedTo: previous.account) else {
                    throw AccountStoreError.credentialsRequired
                }
            }
            let revision = secrets == nil ? (previous?.revision ?? UUID()) : UUID()
            let entry = Catalog.Entry(account: account, revision: revision)
            if let i { after.entries[i] = entry } else { after.entries.append(entry) }
            try after.validate()
            guard let secrets else {
                try file.write(after)
                return
            }
            let credentials = CredentialRecord(revision: revision, binding: account.binding,
                                               password: secrets.password, smtpPassword: secrets.smtpPassword)
            let data = try JSONEncoder().encode(credentials)
            var reserved = before
            reserved.pendingRemoval = revision
            try file.write(reserved)
            do {
                try vault.add(data, id: revision)
            } catch {
                try file.write(before)
                throw AccountStoreError.keychain
            }
            after.pendingRemoval = previous?.revision
            do {
                try file.write(after)
            } catch {
                // Keep the previous active item on failed publication.
                _ = try? finish(reserved, file)
                throw AccountStoreError.storage
            }
            try finish(after, file)
        }
    }

    func secrets(for account: MailAccount) throws -> MailSecrets {
        try locked { _, catalog in
            guard let entry = catalog.entries.first(where: { $0.account.id == account.id }) else {
                throw AccountStoreError.missing
            }
            guard entry.account.enabled else { throw AccountStoreError.disabled }
            guard entry.account == account else { throw AccountStoreError.stale }
            let payload = try vault.read(id: entry.revision)
            guard let record = try? JSONDecoder().decode(CredentialRecord.self, from: payload),
                  record.revision == entry.revision,
                  record.binding == account.binding else { throw AccountStoreError.credentialsRequired }
            let value = MailSecrets(password: record.password, smtpPassword: record.smtpPassword)
            try value.validate(for: account)
            return value
        }
    }

    func remove(_ id: UUID) throws {
        try locked { file, original in
            var catalog = try finish(original, file)
            guard let index = catalog.entries.firstIndex(where: { $0.account.id == id }) else {
                throw AccountStoreError.missing
            }
            catalog.pendingRemoval = catalog.entries.remove(at: index).revision
            try file.write(catalog)
            try finish(catalog, file)
        }
    }

    @discardableResult
    private func finish(_ catalog: Catalog, _ file: CatalogFile) throws -> Catalog {
        guard let id = catalog.pendingRemoval else { return catalog }
        do {
            try vault.remove(id: id)
            var clean = catalog
            clean.pendingRemoval = nil
            try file.write(clean)
            return clean
        } catch { throw AccountStoreError.pendingCleanup }
    }

    private func locked<T>(_ work: (CatalogFile, Catalog) throws -> T) throws -> T {
        do {
            let file = try CatalogFile(directory)
            defer { file.closeFiles() }
            let catalog = try file.read()
            return try work(file, catalog)
        } catch let error as AccountStoreError {
            throw error
        } catch { throw AccountStoreError.storage }
    }
}

/// Use file descriptors relative to a private, owner-only directory. The lock
/// serializes mutations even if two instances of the app are started.
private struct CatalogFile {
    private let folder: Int32
    private let lock: Int32
    private let filename = "accounts.json"
    private let limit = 2 * 1024 * 1024

    init(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else { throw AccountStoreError.storage }
        let dir = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw AccountStoreError.storage }
        do {
            var info = stat()
            guard fstat(dir, &info) == 0, info.st_uid == geteuid(),
                  info.st_mode & 0o777 == 0o700 else { throw AccountStoreError.storage }
            let fd = openat(dir, "accounts.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw AccountStoreError.storage }
            guard Self.valid(fd), flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                throw AccountStoreError.busy
            }
            folder = dir
            lock = fd
        } catch {
            close(dir)
            throw error
        }
    }

    private static func valid(_ fd: Int32) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_uid == geteuid() && info.st_nlink == 1 &&
            info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o777 == 0o600
    }

    func closeFiles() {
        close(lock)
        close(folder)
    }

    func read() throws -> Catalog {
        let fd = openat(folder, filename, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return Catalog() }
            throw AccountStoreError.storage
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard Self.valid(fd), let data = try file.read(upToCount: limit + 1), data.count <= limit,
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data),
              (try? catalog.validate()) != nil else { throw AccountStoreError.storage }
        return catalog
    }

    func write(_ catalog: Catalog) throws {
        try catalog.validate()
        let data = try JSONEncoder().encode(catalog)
        guard data.count <= limit else { throw AccountStoreError.storage }
        let temporary = ".accounts-" + UUID().uuidString
        let fd = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw AccountStoreError.storage }
        defer { unlinkat(folder, temporary, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard Self.valid(fd) else { throw AccountStoreError.storage }
        try file.write(contentsOf: data)
        try file.synchronize()
        guard renameat(folder, temporary, folder, filename) == 0 else { throw AccountStoreError.storage }
        _ = fsync(folder)
    }
}
