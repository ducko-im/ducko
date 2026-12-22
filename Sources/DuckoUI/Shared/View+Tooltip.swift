import SwiftUI

extension View {
    /// Shows `text` as a tooltip that VoiceOver leaves out, for a view whose label already says what matters. `help`
    /// alone also sets the accessibility hint, which VoiceOver would read after the label.
    func tooltip(_ text: Text) -> some View {
        help(text).accessibilityHint(Text(verbatim: ""))
    }

    func tooltip(_ text: String) -> some View {
        tooltip(Text(verbatim: text))
    }
}
