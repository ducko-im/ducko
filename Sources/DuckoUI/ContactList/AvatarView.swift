import AppKit
import DuckoCore
import SwiftUI

struct AvatarView: View {
    static let defaultSize: CGFloat = 32

    private let imageData: Data?
    private let name: String
    private let size: CGFloat
    @State private var nsImage: NSImage?

    init(contact: Contact, size: CGFloat = defaultSize) {
        self.imageData = contact.avatarData
        self.name = contact.displayName
        self.size = size
    }

    init(imageData: Data?, name: String, size: CGFloat = defaultSize) {
        self.imageData = imageData
        self.name = name
        self.size = size
    }

    var body: some View {
        Group {
            if let nsImage {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(.circle)
            } else {
                initialsView
            }
        }
        .task(id: imageData) {
            let pixelSize = Int((size * 3).rounded())
            nsImage = imageData.flatMap { AvatarImageDecoder.decode($0, maxPixelSize: pixelSize) }
        }
    }

    private var initialsView: some View {
        Text(Self.initials(for: name))
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [.blue, .blue.opacity(0.7)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: .circle
            )
    }

    /// The first letter or digit of each of the first two words, or the first two of a single word. Punctuation around
    /// them is skipped, so a word without a letter or digit, such as "&", gives none. A name without any shows its
    /// first two characters.
    static func initials(for name: String) -> String {
        let givesInitial: (Character) -> Bool = { $0.isLetter || $0.isNumber }
        let words = name.split(whereSeparator: \.isWhitespace)
            .map { $0.drop { !givesInitial($0) } }
            .filter { !$0.isEmpty }
        if words.count >= 2 {
            return String(words.prefix(2).compactMap(\.first)).uppercased()
        }
        guard let word = words.first else { return String(name.prefix(2)).uppercased() }
        return String(word.prefix(2)).uppercased()
    }
}
