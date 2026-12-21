# Dot UI

The SwiftUI components behind [Dot Connect](../README.md). This local Swift package targets macOS 14 and later. It has no third-party dependencies and no access to the app’s accounts, Keychain or network.

<img src="../docs/images/home.png" alt="The connection summary and account rows in Dot Connect" width="800">

## Run the tests

Use Xcode 26 or later with the macOS SDK. From the repository root, run `swift test --package-path DotUI`. The app builds the package with Swift Package Manager and links it statically.

## Compose a source list

```swift
import SwiftUI
import DotUI

struct Sources: View {
    let openMailbox: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DotSectionTitle(title: "Sources")
            DotPanel {
                DotAccountRow(
                    icon: "icloud.fill",
                    color: DotTheme.blue,
                    title: "Personal",
                    subtitle: "iCloud Mail",
                    status: "Read only",
                    active: true,
                    action: openMailbox
                )
            }
        }
        .padding(DotTheme.inset)
    }
}
```

## Shortcuts and the menu bar

<table>
<tr><td align="center"><img src="../docs/images/find.png" alt="Quick find showing the page list" width="420"></td><td align="center"><img src="../docs/images/menu.png" alt="Menu bar panel with source counts and access levels" width="278"></td></tr>
<tr><td>⌘K opens Quick find in the main window.</td><td>Check sharing without displaying account names.</td></tr>
</table>

## Components

| Part | Use |
| --- | --- |
| `DotTheme` | Adaptive colors, typography, spacing and motion |
| `DotPanel`, `DotSectionTitle` | Group controls around a single task |
| `DotLabel`, `DotTile`, `DotStatus` | Pair a short explanation with an SF Symbol and a status written in words |
| `DotAccountRow`, `DotRowStyle` | Full-width actions with hover and press feedback |
| `DotPrimary` | The most important button in a view |
| `DotSecretField` | Masked, privacy-sensitive input. The form owns the binding and clears the value |
| `DotEmptyState`, `DotToast` | Describe empty views and acknowledge completed actions |

On macOS 26, transient feedback can use Liquid Glass. Earlier systems use a material background. Keep form surfaces opaque. Each status has a text label so the meaning is independent of color. The tests cover the main text palette on both panel and canvas colors and the Reduce Motion setting.

## Design references

Use [Apple Design Resources](https://developer.apple.com/design/resources/) and the [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/) for sizing and interaction. Use [SF Symbols](https://developer.apple.com/sf-symbols/) by system name. The [SwiftUI documentation](https://developer.apple.com/documentation/swiftui/) covers control behavior and availability.

Made by Convallaria · [GPL-3.0-only](../LICENSE)
