import AppKit
import DuckoCore
import SwiftUI

/// A person's photo, or their initials on the color of their address. A room's occupant gets the color of their nickname.
struct AvatarView: View {
    static let defaultSize: CGFloat = 32

    @Environment(\.colorScheme) private var colorScheme

    private let imageData: Data?
    private let name: String
    private let address: String
    private let size: CGFloat

    init(contact: Contact, size: CGFloat = defaultSize) {
        self.init(imageData: contact.avatarData, name: contact.displayName, address: contact.jid.description, size: size)
    }

    /// A room's occupant, by their nickname, since a room can keep their address hidden.
    init(nickname: String, size: CGFloat = defaultSize) {
        self.init(imageData: nil, name: nickname, address: nickname, size: size)
    }

    /// `address` is a bare address, or the nickname of a room's occupant.
    init(imageData: Data?, name: String, address: String, size: CGFloat = defaultSize) {
        self.imageData = imageData
        self.name = name
        self.address = address
        self.size = size
    }

    private var image: NSImage? {
        imageData.flatMap { AvatarImageCache.shared.image(for: $0, maxPixelSize: Int((size * 3).rounded())) }
    }

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(.circle)
        } else {
            initialsView
        }
    }

    private var initialsView: some View {
        let tones = AvatarColors.of(address).tones(in: colorScheme)
        return Text(Self.initials(for: name))
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(tones.initials)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [tones.top, tones.bottom], startPoint: .top, endPoint: .bottom), in: .circle)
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
