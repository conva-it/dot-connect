import DotUI
import SwiftUI

struct ConnectionBanner: View {
    @EnvironmentObject private var model: Center
    @EnvironmentObject private var remote: RemoteCenter
    @EnvironmentObject private var wa: WhatsAppController

    private var summary: String {
        if remote.live {
            let count =
                model.accounts.filter { $0.enabled && remote.mailRules[$0.id.uuidString] != nil }.count
                + (wa.online && remote.whatsAppAllowed ? 1 : 0)
            if count == 0 { return "Choose what this conversation can access." }
            return count == 1
                ? "One source shared with your paired chat." : "\(count) sources shared with your paired chat."
        }
        switch remote.state {
        case "starting": return "Opening your private tunnel…"
        case "ready": return "Pair one conversation to share your sources."
        case "failed", "offline": return "Check your network and tunnel settings."
        default:
            return remote.saved
                ? "Start the tunnel to reconnect." : "Connect a chat and choose what it can access."
        }
    }

    var body: some View {
        Button {
            model.page = .setup
        } label: {
            ZStack(alignment: .leading) {
                LinearGradient(
                    colors: [
                        Color(red: 0.095, green: 0.1, blue: 0.16),
                        Color(red: 0.16, green: 0.17, blue: 0.29),
                        Color(red: 0.21, green: 0.21, blue: 0.38),
                    ],
                    startPoint: .leading, endPoint: .trailing)
                SignalArt(connected: remote.live).accessibilityHidden(true)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.41),
                                .init(color: .white, location: 0.68),
                            ],
                            startPoint: .leading, endPoint: .trailing))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Circle().fill(
                            remote.live ? Color(red: 0.39, green: 0.95, blue: 0.75) : .white.opacity(0.7)
                        )
                        .frame(width: 7, height: 7)
                        Text(remote.connectionLabel).font(.system(size: 12, weight: .medium))
                    }.foregroundStyle(.white.opacity(0.94))
                    Text("ChatGPT").font(.system(size: 24, weight: .semibold)).tracking(-0.65)
                        .padding(.top, 10)
                    Text(summary).font(.system(size: 13)).foregroundStyle(.white.opacity(0.83))
                        .padding(.top, 4)
                    HStack(spacing: 5) {
                        Text(
                            remote.live ? "Manage connection" : remote.saved ? "Open connection" : "Get started"
                        )
                        Image(systemName: "arrow.right").font(.caption.weight(.semibold))
                    }.font(.system(size: 12.5, weight: .medium)).padding(.top, 18)
                }.foregroundStyle(.white).padding(.horizontal, 24).padding(.vertical, 20)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain)
            .accessibilityElement(children: .combine)
    }
}

/// A static bundle of signal paths. No display link or timer when the app is idle.
private struct SignalArt: View {
    let connected: Bool

    var body: some View {
        Canvas { context, size in
            let origin = CGPoint(x: size.width * 0.775, y: size.height * 0.5)
            let violet = Color(red: 0.69, green: 0.61, blue: 1)
            let mint = connected ? Color(red: 0.42, green: 1, blue: 0.83) : .white
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .radialGradient(
                    Gradient(colors: [violet.opacity(0.49), .clear]), center: origin,
                    startRadius: 0, endRadius: 192))
            context.blendMode = .plusLighter
            let gradient = Gradient(colors: [violet.opacity(0.4), Color.white.opacity(0.88), mint, violet])
            for i in 0..<62 {
                let t = CGFloat(i) / 61
                let y = size.height
                var wave = Path()
                wave.move(to: CGPoint(x: origin.x - 280, y: y * (0.32 + t * 1.22)))
                wave.addCurve(
                    to: CGPoint(x: origin.x + 3, y: y * (0.42 + 0.16 * t)),
                    control1: CGPoint(x: origin.x - 150, y: y * (0.11 + 0.71 * t)),
                    control2: CGPoint(x: origin.x - 91, y: y * (1.59 - 1.91 * t)))
                wave.addCurve(
                    to: CGPoint(x: size.width + 18, y: y * (-0.04 + t * 0.64)),
                    control1: CGPoint(x: origin.x + 55, y: y * (0.02 + t * 1.09)),
                    control2: CGPoint(x: origin.x + 115, y: y * (1.32 - 1.92 * t)))
                context.opacity = 0.18 + 0.36 * (1 - t)
                context.stroke(
                    wave,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: origin.x - 180, y: y),
                        endPoint: CGPoint(x: size.width, y: 0)), lineWidth: 0.58)
            }
            context.opacity = 1
            context.translateBy(x: origin.x, y: origin.y)
            context.fill(
                Path(ellipseIn: CGRect(x: -48, y: -48, width: 96, height: 96)),
                with: .radialGradient(
                    Gradient(colors: [mint.opacity(0.7), .clear]),
                    center: .zero, startRadius: 1, endRadius: 48))
            for radius: CGFloat in [26, 48, 71, 96, 123] {
                context.stroke(
                    Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)),
                    with: .color(.white.opacity(0.16)), lineWidth: 0.55)
            }
            context.fill(Path(ellipseIn: CGRect(x: -5, y: -5, width: 10, height: 10)), with: .color(.white))
        }
    }
}
