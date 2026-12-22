<p align="center">
  <img src="docs/images/icon.png" width="104" alt="">
</p>

<h1 align="center">Dot Connect</h1>
<p align="center">Email and WhatsApp in one ChatGPT conversation, with access managed on your Mac.</p>
<p align="center">
  <strong><a href="https://github.com/conva-it/dot-connect/releases/download/v0.9.1/Dot-Connect-0.9.1-arm64.dmg">Download for Mac</a></strong> ·
  <a href="docs/setup.md">Setup</a> ·
  <a href="docs/privacy.md">Privacy</a> ·
  <a href="docs/architecture.md">Architecture</a> ·
  <a href="DotUI/README.md">Dot UI</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/home-dark.png">
  <img src="docs/images/home.png" alt="Dot Connect on macOS with two example mailboxes and a read-only WhatsApp account" width="100%">
</picture>

Dot Connect is a menu bar app for Apple Silicon Macs. Pair one ChatGPT conversation, choose which mailboxes to share and decide whether to include WhatsApp. Each source can be read-only. Adding another mailbox requires no changes to the plugin.

For example, you can ask *“Find the delivery date in my Studio mailbox and check whether it changed in the project group chat.”* You can then draft a reply, review the recipient and text, and approve it in ChatGPT.

**Apple Silicon · macOS 14 or later**. The [latest release](https://github.com/conva-it/dot-connect/releases/latest) includes the signed, notarized disk image and SHA-256 checksums. Remote access requires a ChatGPT workspace with custom MCP and [Secure MCP Tunnel](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels) support. Check availability before configuring accounts.

## Try it locally

Install Xcode 26 or later, Go 1.27.5 and [uv](https://docs.astral.sh/uv/). Run these commands in a native arm64 shell.

```sh
git clone https://github.com/conva-it/dot-connect.git
cd dot-connect
bash Scripts/check.sh
bash Scripts/build.sh
```

The scripts fetch build dependencies, run synthetic checks and print the path to the locally signed app. Move **Dot Connect.app** to Applications before turning on launch at login. Local builds leave automatic updates off.

The first run checks the embedded MCP server with two fictional mailboxes and one sample chat. You can try it without credentials. When you want to connect a real account, follow the [setup guide](docs/setup.md).

## Installing a binary release

[Download the DMG](https://github.com/conva-it/dot-connect/releases/download/v0.9.1/Dot-Connect-0.9.1-arm64.dmg), open it and drag **Dot Connect** into **Applications**. Eject the image and launch the app from Applications. Source previews up to 0.7.0 need this first installation by hand.

Official DMG builds check GitHub for updates. **Settings → Updates** controls background checks and automatic installation. You can also choose **Dot Connect → Check for Updates…**. See [how releases are signed and verified](docs/releasing.md).

## Finding your way around

Press **⌘K** to jump to a page or mailbox by name. Use **⌘F** in Email accounts to filter the list and **⌘N** to add an account. The menu bar shows the tunnel status and the number of mailboxes shared with ChatGPT, even when the main window is closed.

[Dot UI](DotUI/README.md) is the local Swift package used throughout the app. It has no third-party dependencies.

## What works

| Source | Read | Send |
| --- | --- | --- |
| Email | Search across IMAP folders and history, read messages and supported attachments | Text email, CC and selected files through SMTP |
| WhatsApp | Search synchronized text in individual conversations and groups | Text to existing individual chats with a verified number |

WhatsApp is optional. It uses [whatsmeow](https://github.com/tulir/whatsmeow), an unofficial linked-device client. Using it can result in disconnection or account restrictions. The local archive covers up to 90 days of available text.

## Before you connect

- Your Mac runs the MCP server and keeps credentials in Keychain. Requested messages, contact information and attachments can reach ChatGPT. [See the data flow](docs/privacy.md).
- Sending is off by default. We recommend keeping ChatGPT set to ask before **every change**. [Direct sending](docs/setup.md#optional-direct-sending) is a high-risk opt-in per mailbox or linked WhatsApp device. The app checks a short-lived draft against the submitted message. ChatGPT controls the approval prompt and the Mac cannot independently verify your click.
- The Mac must be awake, signed in and online for remote access. The window can stay closed.

## Project

Made by <a href="https://www.convallaria.it/"><img src="Design/Convallaria.svg" width="118" alt="Convallaria"></a>

Independent software, unaffiliated with OpenAI, Apple and WhatsApp.

[GPL-3.0-only](LICENSE) · [Third-party notices](THIRD_PARTY.md) · [Security](SECURITY.md) · [Changelog](CHANGELOG.md)
