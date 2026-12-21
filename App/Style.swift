import DotUI
import SwiftUI

typealias Paint = DotTheme
typealias Panel = DotPanel
typealias Badge = DotStatus
typealias Tile = DotTile
typealias SectionTitle = DotSectionTitle
typealias Primary = DotPrimary
typealias InlineRow = DotLabel

struct Mark: View {
    var size: CGFloat
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct AddButton: View {
    @EnvironmentObject var model: Center
    var body: some View {
        Button {
            model.add()
        } label: {
            Label("Add account", systemImage: "plus")
        }
        .buttonStyle(Primary()).disabled(!model.loaded || model.busy || model.edit != nil)
        .help("Add an email account (⌘N)")
    }
}
typealias DotSecretField = DotUI.DotSecretField
