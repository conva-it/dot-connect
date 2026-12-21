# Changelog

## Unreleased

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
