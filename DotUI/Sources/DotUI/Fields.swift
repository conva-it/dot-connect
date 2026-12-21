import SwiftUI

/// The calling form owns the binding and clears it on dismissal.
public struct DotSecretField: View {
    private let title: String
    private let prompt: Text?
    @Binding private var text: String
    public init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
        self.title = title
        self._text = text
        self.prompt = prompt
    }
    public var body: some View {
        SecureField(title, text: $text, prompt: prompt)
            .autocorrectionDisabled().privacySensitive()
    }
}
