import SwiftUI

/// The simulation proves that the paired chat reached this Mac. Only the user
/// can verify whether ChatGPT actually presented an approval prompt.
struct SendPermissions: View {
    let channel: String
    let isMail: Bool
    let tested: Bool
    let enabled: Bool
    let direct: Bool
    let ready: Bool
    let busy: Bool
    let prompt: String
    let change: (Bool) -> Void
    let changeDirect: (Bool) -> Void

    @State private var copied = false
    @State private var confirm = false
    @State private var risk = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(isMail ? "Send email from ChatGPT" : "Send WhatsApp messages from ChatGPT")
                    .font(.headline)
                Spacer()
                if tested {
                    Toggle(
                        "Allow sending",
                        isOn: Binding(
                            get: { enabled },
                            set: { value in
                                if value { confirm = true } else { change(false) }
                            }
                        )
                    ).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(busy || (!ready && !enabled))
                } else {
                    Button(copied ? "Copied" : "Copy test", action: copyTest)
                        .disabled(busy || !ready)
                        .task(id: copied) {
                            guard copied else { return }
                            try? await Task.sleep(for: .seconds(3))
                            if !Task.isCancelled { copied = false }
                        }
                }
            }
            if !tested {
                step(1, "Copy the test and paste it into your paired ChatGPT conversation.")
                step(2, "Choose Allow once for the simulation. Nothing will be sent.")
                step(3, "Come back here and turn on sending when the test arrives.")
            } else if !enabled {
                Label("Test received", systemImage: "checkmark.circle.fill").foregroundStyle(Paint.active)
                Text(
                    "If ChatGPT asked for approval during the test, turn on sending here. Otherwise, check the app permissions in ChatGPT first."
                )
                .foregroundStyle(.secondary)
            } else if direct {
                Label("Sending without confirmation", systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor).fontWeight(.medium)
                Text("The paired conversation can send immediately. ChatGPT may still ask for approval.")
                    .foregroundStyle(.secondary)
                Text("If the direct tool is missing, refresh Dot Connect in ChatGPT.")
                    .foregroundStyle(.secondary)
                Button("Require confirmation") { changeDirect(false) }.disabled(busy)
            } else {
                Text(
                    "Keep ChatGPT set to ask before each send. This Mac checks the draft but cannot verify your click."
                )
                .foregroundStyle(.secondary)
                Button("Send without confirmation…") { risk = true }
                    .buttonStyle(.link).disabled(busy || !ready)
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .alert("Enable sending for \(channel)?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Enable sending") { change(true) }
        } message: {
            Text(
                "Only continue if ChatGPT asked for approval during the test. Review the recipient and content before approving each send."
            )
        }
        .alert("Allow sending without confirmation for \(channel)?", isPresented: $risk) {
            Button("Cancel", role: .cancel) {}
            Button("Allow without confirmation", role: .destructive) { changeDirect(true) }
        } message: {
            Text(
                "High risk. A misleading message or a mistake could cause the paired chat to send \(isMail ? "email, including CC and permitted attachments," : "a private text to an existing one-to-one chat") without your review. ChatGPT may still ask for approval. You can restore confirmation here."
            )
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "\(n).circle").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text)
        }.accessibilityElement(children: .combine)
    }

    private func copyTest() {
        let paste = NSPasteboard.general
        paste.clearContents()
        copied = paste.setString(prompt, forType: .string)
    }
}
