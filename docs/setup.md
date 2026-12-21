# Set up Dot Connect

Start with [the local build](../README.md#try-it-locally). Keep sending off while testing. Use accounts you are authorized to share with ChatGPT.

## 1. Add a source

### Email

Open **Email accounts** and choose a provider, or press **⌘N** to open the editor. Pick a recognizable name for each mailbox, especially if two accounts use the same provider. Choose iCloud Mail, Gmail or custom IMAP.

- Use the provider's [Apple app-specific password](https://support.apple.com/en-us/102525) or [Google app password](https://support.google.com/accounts/answer/185833) where supported. This version does not implement a browser OAuth flow.
- For an iCloud custom domain, use the mailbox's primary login if the alias cannot sign in. For sending, check the SMTP username and allowed sender with your provider.
- Custom servers must resolve to public addresses and present trusted TLS certificates. IMAP uses port 993. SMTP uses implicit TLS on 465 or mandatory STARTTLS on 587.
- Saving stores the configuration locally. **Verify access** signs in and lists folders. If SMTP is configured it also tests authentication without sending mail.

Under **Mail permissions**, configure outgoing mail and attachment access if needed. Changes to a saved account can revoke an existing chat grant. Check the account and reconnect it after editing.

### WhatsApp

This optional integration uses an unofficial client. Review the [privacy notes](privacy.md#whatsapp) first. In **WhatsApp**, generate a QR code. On the phone, use **Linked devices → Link a device**. Scan the code directly from the Mac. Never share a screenshot of the QR code.

Only text synchronized to the linked device is searchable. A newly linked device may have little history. You can skip WhatsApp entirely.

## 2. Connect a private tunnel

1. Open **ChatGPT** in the sidebar for the three setup steps. Check the [OpenAI tunnel guide](https://developers.openai.com/api/docs/guides/secure-mcp-tunnels) and your workspace policy. If the required controls are missing, stay in local mode.
2. Create a dedicated tunnel on [OpenAI Platform](https://platform.openai.com/settings/organization/tunnels). Limit access to the intended organization and workspace. Do not reuse a tunnel that another connector is serving.
3. Create a restricted runtime key with only **Tunnels → Read and Use**. In the app, open **Tunnel key** and enter the tunnel ID and key. Never send these values to a chat, issue or contributor.
4. Go to **ChatGPT → Start** and wait for **Online**. Keep the Mac awake. You do not need to configure port forwarding or a public web server.
5. In [ChatGPT plugins](https://chatgpt.com/plugins), add a custom MCP server named **Dot Connect**. Select **Tunnel** and the dedicated tunnel. Choose **No authentication** only for this private transport. The local app enforces pairing and source access. Never expose the gateway as an unauthenticated public URL.
6. Connect the plugin privately. Set its permissions to allow reads and **ask before each change**. Keep the plugin private to the intended user.

## 3. Pair one conversation

In the conversation you intend to use, ask *“Use Dot Connect. Call dot_connect once and show me the six-digit pairing code.”* Check the plugin name before approving. Enter the code in the app on the Mac within three minutes. Ignore unexpected prompts.

Pairing starts with no shared sources. For each mailbox choose **Connect to ChatGPT → Verify and connect**. For WhatsApp enable **Share WhatsApp** in the ChatGPT panel. Review the list by asking *“Call list_accounts with Dot Connect and show just the enabled sources and permissions.”*

## 4. Test sending before enabling it

The app offers separate tests for email and WhatsApp. Use the test prompt from the app in the paired conversation. Check the native permission prompt as well as the preview. If the prompt is missing or incomplete, cancel and leave sending disabled.

| Channel | Fixed test data | Expected status |
| --- | --- | --- |
| Email | `test@example.invalid`, subject `Confirmation test`, body `Simulation only` | `simulated_no_smtp` |
| WhatsApp | `Test`, `+12025550123`, text `Simulation only`, draft `test` | `simulated_no_send` |

Only after the correct result and a visible permission request should you switch on sending for that source. WhatsApp also requires local sending to be enabled. Check the account, number, recipients, text and filenames on every send. Email drafts expire after three minutes and WhatsApp previews after one minute. After an uncertain result, check the destination app before trying again.

## Navigation and privacy

Open **Overview** to check which sources are available to the paired chat. **Read only** and **Send with approval** describe the chat’s access. **On this Mac** indicates a local source without an active chat connection. The native menu bar panel omits mailbox names and addresses.

Use **⌘K** to find a page or account. Use the arrow keys to select a result, Return to open it and Escape to dismiss. Quick find only searches page titles, account names and provider names in memory. In **Email accounts**, **⌘F** filters the list. Address matching follows **Settings → Hide email addresses in lists**.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| No tools after an update | Refresh tools in the existing plugin settings and reload the chat. |
| No mailboxes | Confirm the conversation is paired and the specific mailbox is enabled and connected. |
| Tunnel offline | Check the Mac's network, workspace access, key permissions and tunnel selection. |
| No results on the first page | Continue with the returned cursor while `more` is true. |
| An attachment fails | Use a supported file from the current chat. Keep the file under 5 MiB and avoid local paths or links pasted from other sites. |
| Mac restarted | Sign in and open the app. Launch at login starts after macOS authentication. |

**Stop** disconnects the tunnel. **Revoke** removes the paired chat's grants. Removing a local key does not revoke it on OpenAI Platform. See [revocation and cleanup](privacy.md#revocation).
