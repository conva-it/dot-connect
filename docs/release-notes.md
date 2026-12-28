## Dot Connect 0.9.2

[Download Dot Connect for Mac](https://github.com/conva-it/dot-connect/releases/download/v0.9.2/Dot-Connect-0.9.2-arm64.dmg) · Apple Silicon · macOS 14 or later

Dot Connect now checks the ChatGPT tunnel sooner at launch. If the tunnel client stops or the connection goes stale while your Mac sleeps, Dot Connect reconnects automatically. The menu bar shows **Reconnecting** while it retries.

This release also fixes a timing issue that could reject the first ChatGPT request during startup. Your existing pairing and sending permissions stay in place. Dot Connect never resends messages automatically.

## Install on an Apple Silicon Mac

Requires macOS 14 or later. Open the DMG, drag **Dot Connect** into **Applications**, eject the image and open the app from Applications.

Use **Dot Connect → Check for Updates…** to check manually. In **Settings → Updates** you can disable background checks or automatic installation. The app installs downloaded updates when you quit.

If you built an earlier preview from source, quit that copy before installing. Keep your local data and Keychain entries. Review any macOS access requests after the signing identity changes.

[Setup guide](https://github.com/conva-it/dot-connect/blob/main/docs/setup.md) · [Privacy](https://github.com/conva-it/dot-connect/blob/main/docs/privacy.md) · [Source and licenses](https://github.com/conva-it/dot-connect/blob/main/THIRD_PARTY.md)
