import AppKit
import SwiftUI

enum Brand {
  static let width: CGFloat = 112
  static let height = width * 160.2 / 1187.75

  static func logo() -> NSImage? {
    #if SCREENSHOTS
      let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(
        "Design/Convallaria.svg")
    #else
      guard let url = Bundle.main.url(forResource: "Convallaria", withExtension: "svg") else {
        return nil
      }
    #endif
    guard let image = NSImage(contentsOf: url) else { return nil }
    image.size = NSSize(width: width, height: height)
    image.isTemplate = true
    image.accessibilityDescription = "Convallaria"
    return image
  }

  @MainActor static func showAbout() {
    guard let logo = logo() else {
      NSApp.orderFrontStandardAboutPanel(nil)
      return
    }
    let attachment = NSTextAttachment()
    attachment.image = NSImage(size: logo.size, flipped: false) { rect in
      logo.draw(in: rect)
      NSColor.labelColor.setFill()
      rect.fill(using: .sourceIn)
      return true
    }
    attachment.bounds = NSRect(x: 0, y: -3, width: width, height: height)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let credits = NSMutableAttributedString(
      string: "Made by  ",
      attributes: [
        .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 12),
      ])
    credits.append(NSAttributedString(attachment: attachment))
    let range = NSRange(location: 0, length: credits.length)
    credits.addAttribute(.paragraphStyle, value: style, range: range)
    NSApp.orderFrontStandardAboutPanel(options: [
      .credits: credits, .init(rawValue: "Copyright"): "",
    ])
  }
}

struct MakerCredit: View {
  private static let artwork = Brand.logo()
  var body: some View {
    HStack(spacing: 7) {
      Text("Made by").font(.callout).foregroundStyle(.secondary)
      if let artwork = Self.artwork {
        Image(nsImage: artwork).renderingMode(.template).resizable()
          .frame(width: Brand.width, height: Brand.height)
          .foregroundStyle(.primary)
      } else {
        Text("Convallaria").font(.callout)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Made by Convallaria")
  }
}

// One wave when a connection comes online. No repeating timer or idle refresh.
@MainActor final class MenuPulse: ObservableObject {
  @Published private(set) var frame = 0
  private var playback: Task<Void, Never>?
  private var lastStart: ContinuousClock.Instant?
  private let reduceMotion: () -> Bool

  init(
    reduceMotion: @escaping () -> Bool = {
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
  ) {
    self.reduceMotion = reduceMotion
  }

  var image: NSImage {
    let name = frame == 0 ? "Menu" : "MenuPulse\(frame)"
    let icon =
      NSImage(named: name) ?? NSImage(named: "Menu")
      ?? NSImage(systemSymbolName: "circle.dotted", accessibilityDescription: "Dot Connect")!
    icon.isTemplate = true
    icon.size = NSSize(width: 18, height: 18)
    return icon
  }

  func play() {
    guard playback == nil, !reduceMotion() else { return }
    if let lastStart, lastStart.duration(to: .now) < .seconds(3) { return }
    lastStart = .now
    playback = Task { [weak self] in
      for index in 1...23 {
        guard !Task.isCancelled, let self else { return }
        if self.reduceMotion() { break }
        self.frame = index
        do { try await Task.sleep(for: .milliseconds(36)) } catch { return }
      }
      self?.stop()
    }
  }

  func stop() {
    playback?.cancel()
    playback = nil
    frame = 0
  }
}
