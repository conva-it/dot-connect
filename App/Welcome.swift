import DotUI
import SwiftUI

/// Navigation only. Pairing, sharing, and sending stay in their respective settings.
struct Welcome: View {
    let finish: (Page?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Mark(size: 86).padding(.top, 22)
            Text("Welcome to Dot Connect")
                .font(.system(size: 24, weight: .semibold)).tracking(-0.65)
                .foregroundStyle(Paint.ink).padding(.top, 5)
                .accessibilityAddTraits(.isHeader)
            Text("Choose where to start. You can set up the rest later.")
                .font(.system(size: 13)).foregroundStyle(Paint.muted).padding(.top, 6)
            Panel {
                route(
                    .accounts, "Add an email account", "Use iCloud Mail, Gmail or another IMAP account.",
                    "envelope.fill", Paint.blue)
                Divider().padding(.leading, 59)
                route(
                    .whatsapp, "Link WhatsApp",
                    "Review the unofficial integration before scanning a QR code.",
                    "bubble.left.and.bubble.right.fill", Paint.active)
                Divider().padding(.leading, 59)
                route(
                    .setup, "Connect ChatGPT", "Set up a private tunnel and pair one conversation.",
                    "point.3.connected.trianglepath.dotted", Paint.brand)
            }.padding(.horizontal, 24).padding(.top, 22)
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "lock.shield").font(.system(size: 15)).accessibilityHidden(true)
                Text(
                    "You choose what to share with ChatGPT. Sending starts off for every account. Keep this Mac awake and connected for remote access."
                )
                .fixedSize(horizontal: false, vertical: true)
            }.font(.system(size: 12)).foregroundStyle(Paint.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 32).padding(
                    .vertical, 18)
            Divider()
            HStack {
                Text("Reopen from Settings → Quick start").font(Paint.detail).foregroundStyle(Paint.muted)
                Spacer()
                Button("Not now") { finish(nil) }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 24).frame(height: 54)
        }
        .frame(width: 524)
        .background(Paint.canvas)
    }

    private func route(
        _ page: Page, _ label: String, _ detail: String, _ symbol: String, _ tint: Color
    ) -> some View {
        Button {
            finish(page)
        } label: {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(tint).frame(width: 32, height: 32)
                    .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Paint.ink)
                    Text(detail).font(Paint.detail).foregroundStyle(Paint.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Paint.muted).accessibilityHidden(true)
            }.padding(.horizontal, 14).padding(.vertical, 13)
        }.buttonStyle(DotRowStyle())
    }
}
