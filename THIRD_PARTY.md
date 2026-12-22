# Third-party software

Dot Connect's original source is licensed under [GPL-3.0-only](LICENSE). External projects retain their own licenses. This repository distributes source for Dot Connect. The local build fetches additional components.

| Component | Purpose and license |
| --- | --- |
| [whatsmeow](https://github.com/tulir/whatsmeow/tree/2e338d0ee73d) | Linked-device client, MPL-2.0 |
| [libsignal](https://pkg.go.dev/go.mau.fi/libsignal@v0.2.2) | Messaging protocol dependency, GPL-3.0 |
| [MCP Python SDK](https://github.com/modelcontextprotocol/python-sdk) | MCP tools and transport, MIT |
| [OpenAI tunnel client](https://github.com/openai/tunnel-client/releases/tag/v0.0.23) | Standalone tunnel executable, Apache-2.0 |
| [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0) | Signed software updates, MIT and bundled third-party notices |
| [PyInstaller](https://pyinstaller.org/en/stable/license.html) | Python packaging, GPL with a bootloader exception |

See the [Go module list](WhatsApp/go.mod), [checksums](WhatsApp/go.sum) and [Python lock file](Scripts/requirements-build.txt) for resolved versions. The [tunnel script](Scripts/tunnel.sh) verifies both the archive and the extracted executable.

Local builds place the project license, `ThirdParty.txt`, `PythonNotices.txt` and the tunnel client's license and notices in `Dot Connect.app/Contents/Resources`. DMG builds include SparkleLicense.txt and the Sparkle framework. [dmgbuild](https://github.com/dmgbuild/dmgbuild) and its [pinned dependencies](Scripts/requirements-media.txt) run only during packaging. Review the licenses and corresponding source requirements before redistributing any compiled package.

WhatsApp, ChatGPT and macOS are trademarks of their respective owners. These projects and their maintainers do not sponsor Dot Connect.

## Brand artwork

[Convallaria](https://www.convallaria.it/) supplies the agency wordmark in `Design/Convallaria.svg`. The app and installer use the same vector paths as the agency website.
