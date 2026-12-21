import SwiftUI

public struct DotPanel<Content: View>: View {
    private let content: Content
    @Environment(\.colorSchemeContrast) private var contrast
    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: DotTheme.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DotTheme.panel, in: shape)
            .overlay(
                shape.strokeBorder(
                    contrast == .increased ? .secondary : DotTheme.edge,
                    lineWidth: contrast == .increased ? 1 : 0.8
                )
                .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(0.025), radius: 3, y: 1)
    }
}

public struct DotStatus: View {
    let text: String
    let color: Color
    public init(text: String, color: Color = DotTheme.muted) {
        self.text = text
        self.color = color
    }
    public var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(text).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(color).fixedSize(horizontal: true, vertical: false)
    }
}

public struct DotTile: View {
    let symbol: String
    let color: Color
    let size: CGFloat
    public init(symbol: String, color: Color = DotTheme.brand, size: CGFloat = 36) {
        self.symbol = symbol
        self.color = color
        self.size = size
    }
    public var body: some View {
        Image(systemName: symbol).symbolRenderingMode(.hierarchical)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

public struct DotSectionTitle: View {
    let title: String
    public init(title: String) { self.title = title }
    public var body: some View {
        Text(title).font(.system(size: 14, weight: .semibold)).tracking(-0.2)
            .foregroundStyle(DotTheme.ink).padding(.leading, 2).accessibilityAddTraits(.isHeader)
    }
}

public struct DotLabel: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    public init(icon: String, color: Color = DotTheme.brand, title: String, subtitle: String) {
        self.icon = icon
        self.color = color
        self.title = title
        self.subtitle = subtitle
    }
    public var body: some View {
        HStack(spacing: DotTheme.gap) {
            DotTile(symbol: icon, color: color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).lineLimit(2).truncationMode(.middle)
                if !subtitle.isEmpty {
                    Text(subtitle).font(DotTheme.detail).foregroundStyle(DotTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

/// A temporary control above the document. Reserve glass for navigation and actions.
extension View {
    @ViewBuilder public func dotFloatingSurface() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .capsule)
        } else {
            self.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(DotTheme.edge))
        }
    }
}

public struct DotEmptyState: View {
    private let title: String
    private let icon: String
    private let detail: String
    public init(_ title: String, icon: String, detail: String) {
        self.title = title
        self.icon = icon
        self.detail = detail
    }
    public var body: some View {
        VStack(spacing: 8) {
            DotTile(symbol: icon, size: 44).padding(.bottom, 4)
            Text(title).font(.headline)
            Text(detail).font(DotTheme.detail).foregroundStyle(DotTheme.muted)
        }.padding(.vertical, 32).padding(.horizontal, 16).frame(maxWidth: .infinity)
            .multilineTextAlignment(.center).accessibilityElement(children: .combine)
    }
}

public struct DotToast: View {
    private let text: String
    private let icon: String
    public init(_ text: String, icon: String) {
        self.text = text
        self.icon = icon
    }
    public var body: some View {
        Label(text, systemImage: icon).font(DotTheme.label)
            .padding(.horizontal, 16).padding(.vertical, 11)
            .dotFloatingSurface()
    }
}
