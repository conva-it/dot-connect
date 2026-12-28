# Changelog

## 0.9.2

- Request a shorter first poll when starting the ChatGPT tunnel.
- Recover from a stopped tunnel client or a stale connection after sleep. Show **Reconnecting** while retrying.
- Wait for the first successful poll before checking an incoming request’s permissions. Sending requests are never replayed.

## 0.9.1

- Publish the first signed and notarized Apple Silicon installer with a signed Sparkle update feed.
- Update the WhatsApp helper to golang.org/x/net v0.64.0 for [GO-2026-7051](https://pkg.go.dev/vuln/GO-2026-7051) and [GO-2026-7052](https://pkg.go.dev/vuln/GO-2026-7052).
- Check both Go modules against the Go vulnerability database in CI.

## 0.9.0

- Open Quick start on new installations and return to it from Settings.
- Explain custom-domain iCloud logins and flag sender aliases used as credentials.
- Guide users through the sending simulation for each shared source.
- Add optional direct sending for individual mailboxes and the linked WhatsApp device. Existing grants keep their approval settings.

## 0.8.2

- New Dock and menu bar icons. A brief wave plays when WhatsApp or the ChatGPT tunnel connects. It respects Reduce Motion.
- Use the Convallaria wordmark in Settings, About and the installer.

## 0.8.1

- Check the current WhatsApp Web revision before connecting so a stale client version does not block sync.
- Retry interrupted sync up to three times on the same linked device. Pausing sync cancels pending retries. Messages are never resent automatically.
- Distinguish a paused session from an interrupted connection and show specific errors for client updates, session conflicts and temporary limits.

## 0.8.0

- Install the distribution build by dragging Dot Connect into Applications.
- Check for updates from the app menu. Control automatic checks and installation separately in Settings.
- Verify signed Sparkle feeds and disk images. Keep local builds independent of the release channel.

## 0.7.0 · Dot UI

- See which sources the paired conversation can use from Overview and the menu bar.
- Jump to any page or mailbox with ⌘K and filter email accounts with ⌘F.
- Set up a tunnel, pair a conversation and test send permissions in separate steps.
- Review local permissions and ChatGPT sharing for the selected mailbox. Check WhatsApp sync and sending separately.
- Build the [Dot UI package](DotUI/README.md) with Swift Package Manager. Use Xcode 26 or later for this release. The app still runs on macOS 14 or later.

## 0.6.0 · Developer preview

First public source release for Apple Silicon Macs.

- Manage multiple IMAP mailboxes and one optional WhatsApp linked device from the menu bar.
- Pair a ChatGPT conversation over a private MCP tunnel. Choose which accounts to share and enable sending separately.
- Search mail across folders, read attachments and prepare messages with CC and selected files.
- Search synchronized WhatsApp text, including groups. Send text to existing individual chats.
- Run the local checks with fictional accounts and no service credentials.

See [setup](docs/setup.md) for prerequisites and [privacy](docs/privacy.md) for local storage and limits.
