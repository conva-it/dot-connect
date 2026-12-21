# macOS releases

A release starts from a clean checkout of [main](https://github.com/conva-it/dot-connect). The build targets Apple Silicon and macOS 14 or newer. Install the [build tools](../README.md#try-it-locally), the full Xcode toolchain and GitHub CLI. Keep signing materials on a trusted Mac.

## Test the installer

Run `bash Scripts/release.sh ci`. It builds the app with Sparkle, creates a Finder disk image and mounts it read-only. The checks run against synthetic accounts. This mode needs no Apple account, update key or GitHub token. The app has an ad hoc signature and automatic checks are disabled.

For a signed rehearsal, run `bash Scripts/release.sh preview`. This also creates or reuses a **test** key in the login Keychain, generates a feed with an invalid download domain and verifies both signatures. The test account is `it.convallaria.dotconnect.preview`. Keep the output local. These modes never call the notary service or publish files.

## Set up the signing Mac

1. Install a [Developer ID Application](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) identity with its private key. The certificate holder is visible to anyone who inspects the signature. With several installed identities, select one by its certificate fingerprint in `DOT_SIGN_HASH`.
2. Run `xcrun notarytool store-credentials dot-connect-public` and answer Apple's prompts locally. Use a dedicated App Store Connect key or an app-specific password. Validate the profile before packaging.
3. Restore the original Sparkle Ed25519 key in Keychain under `it.convallaria.dotconnect.updates`. The matching public key is in [Updates.plist](../Scripts/Updates.plist). Keep an encrypted backup separate from the checkout. Losing this key can break the upgrade path.
4. Sign in to GitHub CLI as a maintainer. The workflow on GitHub tests local builds without any of the above credentials.

Forks need a separate bundle identifier, Keychain namespaces, repository, update URL and signing key. Never point a fork at the upstream feed.

## Ship a release

Update both version fields in [Info.plist](../App/Info.plist). Increase the integer build number on every release. Review the [release notes](release-notes.md), changelog, dependency licenses and source availability. Push the exact source to main and wait for checks to pass.

- `bash Scripts/release.sh distribution` creates verified release files locally. It submits the app and disk image to Apple. Nothing goes to GitHub.
- `bash Scripts/release.sh publish` runs the production build and publishes it. Use this command once per release. It checks the source commit and version, creates a draft, downloads the assets again and compares them to the local checksums before publishing.

The signing order matters. The tunnel and mail helpers are signed before the build records their fingerprints. Nested Python and Sparkle code is signed before the app. Distribution builds use hardened runtime and secure timestamps. The app is submitted in a ZIP, stapled and placed in the DMG. The DMG is signed, submitted and stapled separately. Both tickets and Gatekeeper assessments must pass. Only then does Sparkle sign the final disk image and appcast.

The three published files are the DMG, `appcast.xml` and `SHA256.txt`. Each stable release must carry its own feed. Sparkle fetches `https://github.com/conva-it/dot-connect/releases/latest/download/appcast.xml`. Each enclosure points to a specific release tag. Keep older downloads available. Never edit a signed feed or replace a DMG in place. Ship fixes with a higher build number.

If notarization fails, consult `notarytool history` and `notarytool log` locally. If publication fails, inspect the draft and tag before retrying. Never publish rehearsal artifacts or share signing logs with credentials.

See [Apple's notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) and [Sparkle publishing](https://sparkle-project.org/documentation/publishing/).
