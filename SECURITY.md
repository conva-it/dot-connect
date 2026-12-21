# Security policy

For a security issue, [open a private report](https://github.com/conva-it/dot-connect/security/advisories/new). If private reporting is unavailable, wait until a private channel is available. Keep exploit details out of public issues and pull requests.

Include the commit or version, macOS version, affected component and a minimal reproduction with fictional accounts. Tell us which permission you expected and what actually happened.

Never attach credentials, pairing codes, QR images, tunnel identifiers, local databases, mailbox exports, raw logs or user messages. Revoke exposed credentials at their provider before reporting.

## Scope

This developer preview receives fixes on `main`. We are particularly interested in cross-account access, revoked grants that still work, sends that differ from their preview, and unintended disclosure of local or remote data.

Use a dedicated account and workspace that you control. Do not involve other users or production services in a reproduction. See [privacy and revocation](docs/privacy.md) for the trust boundaries and local storage details.
