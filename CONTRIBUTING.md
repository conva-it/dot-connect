# Contributing to Dot Connect

For a bug, include the smallest example that shows the problem. For a new provider or a change to the MCP contract, open an issue before writing the integration. Describe the workflow and which permissions it needs.

Use fictional accounts, reserved example domains and generated fixtures. Keep real conversations, account identifiers, credentials and local application state out of the repository, screenshots and issues. Report sensitive problems [privately](SECURITY.md).

## Local checks

Follow the [build requirements](README.md#try-it-locally). Run from the repository root on Apple Silicon.

```sh
python3 Scripts/check-source.py
bash Scripts/check.sh
bash Scripts/build.sh
```

For a [Dot UI](DotUI/README.md) change, you can run the component checks separately with `swift test --package-path DotUI`.

The first command checks files tracked by Git. The test script exercises the Go workers with the race detector, the Python gateway and the Swift account flows. The build verifies the app signature and runs the embedded fixture check. Both scripts print their output locations.

- For UI changes, use `bash Scripts/check.sh --screens` on a Mac with a graphical session. Inspect the generated light and dark previews before attaching them.
- The optional `--keychain` flag runs an integration test against the macOS Keychain. Use a disposable macOS test user for that check.
- When changing a permission, add a test for refusal or revocation as well as a successful request.
- When changing a dependency, update the matching lock or checksum and check the generated notices.

Keep a pull request focused on one change. Include the checks you ran and identify anything you could not verify. Contributions are licensed under [GPL-3.0-only](LICENSE).
