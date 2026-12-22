# How a request reaches an account

The SwiftUI app owns configuration and starts the workers. The Python gateway implements the Model Context Protocol (MCP). A change to the list of accounts changes what the paired conversation can see through `list_accounts`. The tool definitions stay the same.

```text
ChatGPT conversation
        │
        │ Secure MCP Tunnel
        ▼
  tunnel-client ──► DotMCP ◄──► Dot Connect on macOS ──► Keychain
                      │             │
                      │             └── DotWhatsApp ──► linked device
                      │                       │
                      ├── WhatsApp reader ◄── local archive
                      └── mail adapter ──► IMAP / SMTP
```

## Remote catalog

| Operation | Tools |
| --- | --- |
| Check access and request pairing | `dot_status`, `dot_connect` |
| Discover granted sources | `list_accounts` |
| Read email | `list_folders`, `search_mail`, `read_mail`, `read_attachment` |
| Stage selected files and send mail | `prepare_files`, `prepare_email`, `send_email`, `send_email_direct` |
| Read synchronized chats | `list_whatsapp_chats`, `search_whatsapp`, `read_whatsapp` |
| Preview and send individual messages | `prepare_whatsapp`, `send_whatsapp`, `send_whatsapp_direct` |

The gateway derives the conversation identity from host metadata. It trusts the configured private transport to provide that metadata. Keep it off public interfaces. The app binds a pairing to one conversation. Source access is granted separately.

For mail, start with `list_accounts`. Pass the selected `account_id` to each operation. Follow `next_cursor` while `more` is true, including when a page has zero matches. Use result handles within the same account. Restart the search if a handle expires.

A send uses a short-lived preview. The gateway checks the submitted fields against the draft and the current permissions. The standard tools request approval in ChatGPT. The separate direct tools require a local opt-in for the specific mailbox or linked device. They remain destructive write operations. A fresh preview must indicate `direct=true`. Simulations use only the standard tools. Treat an interrupted send as an unknown outcome and check the destination before doing anything else.

## Source map

| Path | Responsibility |
| --- | --- |
| [Dot UI](../DotUI/README.md) | Local Swift package for presentation, adaptive colors and interaction styles |
| [App](../App) and [Storage](../Storage) | Menu bar, account settings, Keychain, pairing and worker supervision |
| [Gateway](../Gateway) | MCP schemas, authorization, remote mail sessions, chat queries and tunnel lifecycle |
| [Engine](../Engine) | Native mail verification helper and attachment text extraction |
| [WhatsApp](../WhatsApp) | Linked device, synchronization, local storage and outbound text |
| [Scripts](../Scripts) | Dependency checks, packaging and local signing |

The local smoke test uses a smaller catalog of 11 tools and three synthetic sources. It checks the bundled processes without connecting a real account. For the remote catalog and its tests, start with [remote.py](../Gateway/remote.py) and [test_remote.py](../Gateway/test_remote.py).
