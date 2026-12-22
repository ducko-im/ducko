import SwiftUI

extension String {
    /// The string with its line breaks replaced by spaces, as a one-line label shows it.
    var joiningLines: String {
        split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}

extension Text {
    /// Text whose line breaks are replaced by spaces. A one-line label would otherwise end at the first break, with
    /// room left over and nothing that `singleLine()` counts as cut off.
    init(joiningLines string: String) {
        self.init(string.joiningLines)
    }

    /// Limits the text to one line and shows it in full as a tooltip while it is too wide to fit, the way AppKit's
    /// expansion tooltips do for a text field.
    @MainActor
    func singleLine() -> some View {
        LineWithTooltip(fullText: self) { lineLimit(1) }
    }
}

extension EnvironmentValues {
    /// Set where rows are laid out only to read their height. `LineWithTooltip` then leaves out its fit check, which
    /// costs more than the rest of a row and cannot change the height.
    @Entry var measuresHeightOnly = false
}

/// A line that shows its full text as a tooltip while it is too wide to fit.
struct LineWithTooltip<Line: View>: View {
    @Environment(\.measuresHeightOnly) private var measuresHeightOnly
    let fullText: Text
    @ContentBuilder let line: Line

    var body: some View {
        if measuresHeightOnly {
            line
        } else {
            // `ViewThatFits` takes the first view whose ideal width fits, so the tooltip exists only while the line
            // is cut off.
            ViewThatFits(in: .horizontal) {
                line
                line.tooltip(fullText)
            }
        }
    }
}
