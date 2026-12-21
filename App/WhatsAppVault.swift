import CryptoKit
import Darwin
import Foundation
import Security

enum WAError: Error { case keychain, integrity, unavailable, communication }

/// The pairing marker lives alongside the key. An interrupted attempt never
/// grants startup permission to a previously unknown device.
struct WARecord: Codable {
    enum Mode: String, Codable { case pairing, active, paused, removing }
    var mode: Mode
    let generation: UUID
    let key: Data
    // Only an explicit true grants local writing.
    var allowsSending: Bool?

    static func fresh() throws -> Self {
        var key = Data(count: 32)
        let result = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard result == errSecSuccess else { throw WAError.keychain }
        return Self(mode: .pairing, generation: UUID(), key: key)
    }
}

protocol WAVault {
    func load() throws -> WARecord?
    func store(_ value: WARecord) throws
    func remove() throws
}

struct WAKeychain: WAVault {
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "it.convallaria.dotconnect.whatsapp.v1",
            kSecAttrAccount as String: "archive-key",
            kSecAttrSynchronizable as String: false,
        ]
    }

    func load() throws -> WARecord? {
        var q = query
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
            let record = try? JSONDecoder().decode(WARecord.self, from: bytes),
            record.key.count == 32
        else { throw WAError.keychain }
        return record
    }

    func store(_ value: WARecord) throws {
        var item = query
        let payload = try JSONEncoder().encode(value)
        item[kSecValueData as String] = payload
        item[kSecAttrLabel as String] = "Dot Connect · WhatsApp archive"
        if let prior = try load() {
            guard prior.generation == value.generation, prior.key == value.key,
                SecItemUpdate(query as CFDictionary, [kSecValueData as String: payload] as CFDictionary)
                    == errSecSuccess
            else { throw WAError.keychain }
        } else {
            guard value.mode == .pairing, SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw WAError.keychain
            }
        }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw WAError.keychain }
    }
}

enum WAOperation: String { case pair, sync, unlink }
struct WAEvent: Decodable {
    let event: String
    var code: String?
    var ttl: Int?
    var reason: String?
    var enabled: Bool?
    var contacts: [WAContact]?
    var token: String?
    var name: String?
    var phone: String?
    var text: String?
}

@MainActor protocol WAJob: AnyObject {
    func launch(_ operation: WAOperation, key: Data, receive: @escaping @MainActor (WAEvent) -> Void) throws
    func write(_ command: WACommand) throws
    func close()
}

/// A private, one-operation worker. Input is kept open as a liveness signal.
/// Nothing in the QR/credentials protocol is printed, even on failure.
@MainActor final class WAWorker: WAJob {
    private let process = Process()
    private let input = Pipe()
    private var closed = false

    func launch(_ operation: WAOperation, key: Data, receive: @escaping @MainActor (WAEvent) -> Void) throws {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/DotWhatsApp")
        guard key.count == 32, let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == whatsappFingerprint
        else {
            throw WAError.integrity
        }
        let output = Pipe()
        process.executableURL = url
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin", "GOMAXPROCS": "2", "GOTRACEBACK": "none",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var request = try JSONEncoder().encode(["op": operation.rawValue, "key": key.base64EncodedString()])
        request.append(10)
        defer { request.resetBytes(in: 0..<request.count) }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw WAError.communication
        }
        try process.run()
        do { try input.fileHandleForWriting.write(contentsOf: request) } catch {
            close()
            throw WAError.communication
        }
        let reader = output.fileHandleForReading
        let child = process
        DispatchQueue.global(qos: .utility).async {
            var pending = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            do {
                // FileHandle.read(upToCount:) can wait for a full buffer on
                // macOS. A QR must arrive before this long-lived pipe closes.
                while true {
                    let count = chunk.withUnsafeMutableBytes {
                        Darwin.read(reader.fileDescriptor, $0.baseAddress, $0.count)
                    }
                    if count == 0 { break }
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw WAError.communication }
                    pending.append(contentsOf: chunk.prefix(count))
                    chunk.resetBytes(in: 0..<count)
                    while let delim = pending.firstIndex(of: 10) {
                        guard pending.distance(from: pending.startIndex, to: delim) <= 32768,
                            let msg = try? JSONDecoder().decode(
                                WAEvent.self, from: pending.prefix(upTo: delim)),
                            [
                                "online", "offline", "paired", "unlinked", "qr", "error",
                                "send_permission", "contacts", "preview", "sent", "cancelled", "send_error",
                            ].contains(msg.event)
                        else {
                            throw WAError.communication
                        }
                        pending.removeSubrange(...delim)
                        DispatchQueue.main.async { receive(msg) }
                    }
                    if pending.count > 32768 { throw WAError.communication }
                }
            } catch {
                if child.isRunning { child.terminate() }
                DispatchQueue.main.async { receive(WAEvent(event: "error", reason: "communication")) }
            }
            try? reader.close()
            child.waitUntilExit()
            DispatchQueue.main.async { receive(WAEvent(event: "exit")) }
        }
    }

    func write(_ command: WACommand) throws {
        guard !closed, process.isRunning else { throw WAError.communication }
        var line = try JSONEncoder().encode(command)
        line.append(10)
        defer { line.resetBytes(in: 0..<line.count) }
        guard line.count < 16384 else { throw WAError.communication }
        try input.fileHandleForWriting.write(contentsOf: line)
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        let child = process
        Task {
            try? await Task.sleep(for: .seconds(4))
            if child.isRunning { child.terminate() }
        }
    }
}
