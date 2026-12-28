import DuckoCore
import SwiftUI

/// A file's name on one line, cut in the middle where it is too wide. The extension is a text of its own, since the
/// middle cut alone would reach into a long one.
struct FileNameText: View {
    let name: String

    var body: some View {
        let shownName = name.joiningLines
        let parts = Self.split(shownName)
        LineWithTooltip(fullText: Text(shownName)) {
            HStack(spacing: 0) {
                Text(parts.stem)
                    .truncationMode(.middle)
                if !parts.fileExtension.isEmpty {
                    Text(parts.fileExtension)
                        .layoutPriority(1)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shownName)
            .accessibilityAddTraits(.isStaticText)
        }
    }

    /// A sender may put any number of characters after a name's last dot. More than this many are part of the name, so
    /// that they do not take the whole line.
    private static let maxExtensionLength = 12

    /// The name's extension with its dot, empty for a name without one, and what comes before it.
    static func split(_ name: String) -> (stem: String, fileExtension: String) {
        let pathExtension = URL(filePath: name, directoryHint: .notDirectory).pathExtension
        // A path's extension also stands before a trailing slash, which is no place to cut the name in two.
        guard !pathExtension.isEmpty, pathExtension.count <= maxExtensionLength, name.hasSuffix(".\(pathExtension)") else {
            return (name, "")
        }
        let dot = name.index(name.endIndex, offsetBy: -(pathExtension.count + 1))
        return (String(name[..<dot]), String(name[dot...]))
    }
}
