import SwiftUI

public enum DotTheme {
    public static let unit: CGFloat = 4
    public static let gap: CGFloat = unit * 3
    public static let inset: CGFloat = unit * 4
    public static let sectionGap: CGFloat = unit * 6
    public static let radius: CGFloat = 14
    public static let title = Font.system(size: 26, weight: .semibold)
    public static let label = Font.system(size: 13, weight: .medium)
    public static let detail = Font.system(size: 12)
    public static let dot = adaptive(0x10A677, 0x4BDDA8)
    public static let active = adaptive(0x087654, 0x64E5B6)
    public static let blue = adaptive(0x1767D0, 0x7EB5FF)
    public static let brand = adaptive(0x5752AD, 0xBBB5FF)
    public static let ink = adaptive(0x202129, 0xF5F5FA)
    public static let muted = adaptive(0x60616C, 0xB4B5C0)
    public static let canvas = adaptive(0xF8F9FB, 0x1B1B1F)
    public static let panel = adaptive(0xFFFFFF, 0x25252B)
    public static let edge = Color.primary.opacity(0.105)

    public static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat(hex >> 16 & 255) / 255,
                    green: CGFloat(hex >> 8 & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
            })
    }

    public static func feedback(reduced: Bool) -> Animation? {
        reduced ? nil : .easeOut(duration: 0.16)
    }
}
