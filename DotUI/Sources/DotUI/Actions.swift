import SwiftUI

public struct DotPrimary: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(DotTheme.label)
            .padding(.horizontal, 15).frame(minHeight: 34)
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .background(DotTheme.ink, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.46)
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .animation(DotTheme.feedback(reduced: reduced), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

public struct DotRowStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HoverSurface(isPressed: configuration.isPressed, label: configuration.label)
    }
    private struct HoverSurface<Content: View>: View {
        let isPressed: Bool
        let label: Content
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduced
        var body: some View {
            label.contentShape(Rectangle())
                .background(
                    Color.primary.opacity(isPressed ? 0.08 : (hovering && enabled ? 0.045 : 0)),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )
                .opacity(enabled ? 1 : 0.5)
                .onHover { hovering = $0 }
                .animation(DotTheme.feedback(reduced: reduced), value: hovering)
        }
    }
}

public struct DotAccountRow: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    let status: String
    let active: Bool
    let action: () -> Void
    public init(
        icon: String, color: Color, title: String, subtitle: String, status: String,
        active: Bool = false, action: @escaping () -> Void
    ) {
        self.icon = icon
        self.color = color
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.active = active
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: DotTheme.gap) {
                DotLabel(icon: icon, color: color, title: title, subtitle: subtitle)
                if !status.isEmpty {
                    DotStatus(text: status, color: active ? DotTheme.active : DotTheme.muted)
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, DotTheme.inset).padding(.vertical, 12).frame(minHeight: 66)
        }.buttonStyle(DotRowStyle())
    }
}
