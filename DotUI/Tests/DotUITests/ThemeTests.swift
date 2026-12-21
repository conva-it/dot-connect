import SwiftUI
import XCTest

@testable import DotUI

final class ThemeTests: XCTestCase {
    func testTextContrast() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                func luminance(_ color: Color) -> CGFloat {
                    let rgb = NSColor(color).usingColorSpace(.sRGB)!
                    func linear(_ channel: CGFloat) -> CGFloat {
                        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
                    }
                    return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
                        + 0.0722 * linear(rgb.blueComponent)
                }
                for color in [DotTheme.ink, DotTheme.muted, DotTheme.brand, DotTheme.active, DotTheme.blue] {
                    for surface in [DotTheme.panel, DotTheme.canvas] {
                        let a = luminance(color)
                        let b = luminance(surface)
                        XCTAssertGreaterThanOrEqual(
                            (max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5,
                            "\(name.rawValue) \(color)")
                    }
                }
            }
        }
    }

    func testMotionPreference() {
        XCTAssertNil(DotTheme.feedback(reduced: true))
        XCTAssertNotNil(DotTheme.feedback(reduced: false))
    }
}
