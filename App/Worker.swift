import CryptoKit
import Foundation

struct CheckResult: Decodable, Equatable {
    let ok: Bool
    let code: String
    let folders: Int
    let imap: Bool
    let smtp: Bool

    static func failure(_ code: String) -> Self {
        .init(ok: false, code: code, folders: 0, imap: false, smtp: false)
    }
    var summary: String {
        if ok {
            return "IMAP verified · \(folders) folders" + (smtp ? " · SMTP verified" : "")
        }
        let reasons = [
            "invalid_request": "Check your sign-in details.",
            "blocked_host": "Use your provider’s public server name.",
            "dns": "Couldn’t resolve the server name.",
            "timeout": "Timed out. Check your network and server.",
            "network": "Couldn’t reach the server.",
            "tls": "TLS verification failed. Check the server and certificate.",
            "imap_login": "IMAP sign-in failed. Check the username and app password.",
            "imap_list": "The server didn’t return a folder list.",
            "smtp_starttls": "The SMTP server doesn’t support STARTTLS.",
            "smtp_auth": "SMTP sign-in failed. Check your outgoing mail settings.",
            "protocol": "The server doesn’t support this sign-in method.",
            "integrity": "The verification helper is missing or has changed. Reinstall Dot Connect.",
        ]
        return (imap ? "IMAP verified. " : "") + (reasons[code] ?? "Check failed.")
    }
}

enum Worker {
    // Bind this build to its signed helper. Nothing user-configurable is executed.
    static var url: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/DotMail")
    }
    static func trusted(_ path: URL) -> Bool {
        guard let data = try? Data(contentsOf: path, options: .mappedIfSafe) else { return false }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return hash == engineFingerprint
    }
    static func verify(_ account: MailAccount, _ credentials: MailSecrets) -> CheckResult {
        guard account.enabled else { return .failure("invalid_request") }
        guard trusted(url) else { return .failure("integrity") }
        let task = Process()
        let input = Pipe()
        let output = Pipe()
        task.executableURL = url
        task.environment = ["PATH": "/usr/bin:/bin", "GOMAXPROCS": "2", "GOTRACEBACK": "none"]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try account.validate()
            try credentials.validate(for: account)
            let message: [String: Any] = [
                "operation": "verify", "email": account.email, "login": account.login,
                "imapHost": account.imapHost, "imapPort": account.imapPort,
                "verifySMTP": account.allowSend, "smtpHost": account.allowSend ? account.smtpHost : "",
                "smtpLogin": account.allowSend ? account.smtpLogin : "",
                "smtpPort": account.smtpPort, "password": credentials.password,
                "smtpPassword": account.allowSend ? credentials.smtpPassword : "",
            ]
            var payload = try JSONSerialization.data(withJSONObject: message)
            defer { payload.resetBytes(in: 0..<payload.count) }
            try task.run()
            let watchdog = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 28, execute: watchdog)
            defer { watchdog.cancel() }
            try input.fileHandleForWriting.write(contentsOf: payload)
            try input.fileHandleForWriting.close()
            task.waitUntilExit()
            guard task.terminationStatus == 0,
                let reply = try output.fileHandleForReading.read(upToCount: 2048), reply.count < 2048
            else {
                return .failure("internal")
            }
            let result = try JSONDecoder().decode(CheckResult.self, from: reply)
            guard
                !result.ok
                    || (result.imap && result.smtp == account.allowSend && result.folders >= 0
                        && result.code == "ok")
            else { return .failure("internal") }
            return result
        } catch {
            if task.isRunning { task.terminate() }
            return .failure("internal")
        }
    }
}
