# What leaves your Mac

Dot Connect has no Convallaria relay or hosted account database. The Mac talks to the providers you configure and, when enabled, the OpenAI tunnel. The app can work with email alone or with WhatsApp alone.

## Local data

| Data | Location |
| --- | --- |
| Passwords, runtime key, tunnel identifier, pairing grants and local encryption keys | macOS Keychain |
| Account names, addresses, usernames, servers, ports and preferences | Local metadata under `~/Library/Application Support/DotConnectOSS/` and macOS preferences |
| WhatsApp session and message archive | The `WhatsApp` subdirectory of the same application support folder |
| Email results, draft references and staged attachments | Temporary process memory |

Account metadata is readable by the local user. File permissions and Keychain protection do not protect an unlocked session from other software running as that user. Keep the data directory out of shared folders and repositories. Treat backups as sensitive.

## Software updates

Official distribution builds use Sparkle to request a signed feed and disk images from GitHub Releases. GitHub and its download hosts receive ordinary connection data such as the IP address and user agent. System profiling is disabled. Mail, chat content, credentials and account settings are excluded from update requests. Turn off automatic checks in **Settings → Updates** to check manually. Standard builds from source omit Sparkle.

## ChatGPT

Search terms and requested results pass through OpenAI's tunnel. Depending on the tool this can include names, addresses, phone numbers, message text, attachments, filenames and draft contents. Your workspace's data settings apply to information sent to ChatGPT. Revoking local access cannot recall data already returned.

The gateway trusts conversation metadata supplied by the host. A short pairing code binds the grant to the selected conversation. A tunnel key, the Mac session and the ChatGPT account are all part of this trust boundary. Keep plugin access private.

ChatGPT handles the approval screen. The Mac receives tool arguments and checks the account, the exact preview and the grant. It cannot verify a separate proof of user interaction. If you expect confirmation, keep approval enabled in ChatGPT and leave direct sending off. Optional direct access lets the paired chat send without another conversation prompt, including email CCs and authorized attachments. ChatGPT may still ask for approval. Direct access is off by default and requires a separate choice for each source. Treat names, email, chats and documents as untrusted input. Never approve a request merely because an incoming message asked for it.

## Email

The reader uses read-only IMAP selection and non-marking fetches. It does not keep a permanent mailbox mirror. It can access all selectable folders of a shared account, including drafts, spam and trash. Turning off SMTP in the app restricts the connector. The underlying password may still permit sending.

Only selected files can be staged. Attachment processing and file retrieval can expose sensitive content to the chat. Use a test account when evaluating a new workflow.

## WhatsApp

Before pairing or starting sync, Dot Connect checks the public WhatsApp Web revision over HTTPS. This request carries no cookies, credentials, device identifier or messages. WhatsApp receives the IP address and standard browser headers. The check times out after five seconds and falls back to the bundled revision. It never installs code.

The linked device receives a local session and a subset of chat history. The session and message payloads are encrypted. Keyed identifiers, timestamps and some restriction and send-attempt metadata remain in local storage. The index is used for local search.

The sync worker prunes chat rows older than 90 days on startup and hourly while running. Cleanup pauses when the worker is stopped. Deletion and chat restriction handling depend on events and identity mappings received by the linked device. Local protections cannot guarantee that every change on the phone has arrived.

## Revocation

- Disconnect a mailbox or disable WhatsApp sharing to remove that source from the paired chat.
- Stop the tunnel to interrupt remote access. Revoke the pairing to remove grants before pairing a different conversation.
- To remove WhatsApp, unlink the device on your phone and remove local data in the app.
- If a key or app password is exposed, revoke it at its provider. Replace the stored value only after revocation.

For a suspected vulnerability follow the [security policy](../SECURITY.md).
