import SwiftUI

enum Paint {
    static let dot = Color(red: 0.14, green: 0.72, blue: 0.43)
    static let blue = Color(nsColor: .systemBlue)
    static let brand = Color(
        nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.76, green: 0.79, blue: 0.88, alpha: 1)
                : NSColor(srgbRed: 0.22, green: 0.245, blue: 0.315, alpha: 1)
        })
    static let active = Color(
        nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.30, green: 0.86, blue: 0.67, alpha: 1)
                : NSColor(srgbRed: 0.01, green: 0.44, blue: 0.32, alpha: 1)
        })
    static let panel = Color(
        nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.152, green: 0.152, blue: 0.165, alpha: 1) : .white
        })
    static let canvas = Color(
        nsColor: NSColor(name: nil) {
            $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(white: 0.105, alpha: 1) : NSColor(srgbRed: 0.975, green: 0.976, blue: 0.983, alpha: 1)
        })
    static let edge = Color.primary.opacity(0.085)
}

struct Panel<Contents: View>: View {
    @ViewBuilder var contents: () -> Contents
    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: contents)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Paint.panel, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Paint.edge, lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(0.025), radius: 4, y: 2)
    }
}
struct Badge: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(color).padding(.horizontal, 10).padding(.vertical, 5)
        .background(color.opacity(0.1), in: Capsule()).fixedSize()
    }
}
struct Tile: View {
    let symbol: String
    var color: Color = Paint.brand
    var size: CGFloat = 36
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.47, weight: .medium)).foregroundStyle(color)
            .frame(width: size, height: size).background(
                color.opacity(0.085), in: RoundedRectangle(cornerRadius: size * 0.31))
    }
}
struct SectionTitle: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 13, weight: .semibold)).tracking(-0.15).foregroundStyle(.secondary)
            .padding(.leading, 3)
    }
}
struct Primary: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    @Environment(\.colorScheme) var scheme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14).frame(height: 34).foregroundStyle(
                scheme == .dark ? Color.black : Color.white
            )
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.68 : 0.89),
                in: RoundedRectangle(cornerRadius: 11)
            )
            .opacity(enabled ? 1 : 0.5).contentShape(Rectangle())
    }
}
struct InlineRow: View {
    let icon: String
    var color: Color = Paint.brand
    let title: String
    let subtitle: String
    var body: some View {
        HStack(spacing: 13) {
            Tile(symbol: icon, color: color)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct Mark: View {
    var size: CGFloat
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(
            width: size, height: size)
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
        .buttonStyle(Primary()).disabled(!model.loaded || model.busy)
    }
}
