import SwiftUI

/// The reactions on a message as a row of chips. Those beyond the first few, or beyond what the width holds, are behind
/// "+N", which has the `AllReactionsPopover` around the chips list all of them.
struct ReactionChips: View {
    enum Place {
        /// Over the lower edge of a bubble, or of an image drawn without one.
        case bubbleEdge
        /// On an image that shares its bubble with others.
        case image

        var limit: Int {
            switch self {
            case .bubbleEdge: 5
            case .image: 2
            }
        }

        /// Whether a lone reaction too wide for its line goes behind "+1", so that it stays on the line of the time.
        var hidesLone: Bool {
            switch self {
            case .bubbleEdge: false
            case .image: true
            }
        }

        /// How far in from the leading edge the chips start.
        var inset: CGFloat {
            switch self {
            case .bubbleEdge: 8
            case .image: 4
            }
        }

        /// How far the chips stand above the lower edge of what they are laid out in.
        var bottomMargin: CGFloat {
            switch self {
            case .bubbleEdge: 0
            case .image: 4
            }
        }

        /// How far the chips reach below the bubble or the image.
        var overhang: CGFloat {
            switch self {
            case .bubbleEdge: 16
            case .image: 0
            }
        }
    }

    let reactions: [TranscriptRow.Reaction]
    /// Nil where the user cannot change them.
    let actions: ReactionActions?
    let place: Place
    /// Lists all reactions, pointing at this frame in the coordinate space of `AllReactionsPopover`.
    let listAll: (CGRect) -> Void
    /// Where "+N" is.
    @State private var moreFrame = CGRect.zero
    /// The reaction VoiceOver is at, or `moreButtonFocus`.
    @AccessibilityFocusState private var focusedReaction: String?

    static let spacing: CGFloat = 4
    private static let moreButtonFocus = "+N"

    private var hasRing: Bool {
        place == .bubbleEdge
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(ReactionSelection.candidates(for: reactions, limit: place.limit, hidesLone: place.hidesLone), id: \.shown.count) { selection in
                HStack(spacing: Self.spacing) {
                    ForEach(selection.shown) { reaction in
                        ReactionChip(
                            reaction: reaction, toggle: actions?.toggle(reaction), goesUnencrypted: actions?.goUnencrypted == true, hasRing: hasRing
                        )
                        .accessibilityFocused($focusedReaction, equals: reaction.id)
                    }
                    if !selection.hidden.isEmpty {
                        moreButton(selection.hidden)
                            .accessibilityFocused($focusedReaction, equals: Self.moreButtonFocus)
                    }
                }
            }
        }
        .onChange(of: focusedReaction) {
            if focusedReaction != nil {
                actions?.refreshEncryption()
            }
        }
    }

    private func moreButton(_ hidden: ArraySlice<TranscriptRow.Reaction>) -> some View {
        let hidesOwn = hidden.contains(where: \.isOwn)
        return Button {
            listAll(moreFrame)
        } label: {
            Text(verbatim: "+\(hidden.count)")
                .modifier(ReactionChipChrome(isOwn: hidesOwn, hasRing: hasRing, isButton: true))
        }
        .buttonStyle(.plain)
        .tooltip("Show all reactions")
        .accessibilityLabel("\(hidden.count) more \(hidden.count == 1 ? "reaction" : "reactions")\(hidesOwn ? ", including yours" : "")")
        .accessibilityInputLabels(["+\(hidden.count)", "More reactions"])
        .accessibilityIdentifier("message-reactions-more")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .reactions) } action: { moreFrame = $0 }
    }
}

/// Shows `content`, whose `ReactionChips` get an action that lists all reactions on the message in a popover. It stays open,
/// also when the last reaction goes, until the user closes it, `isClosed` holds or the row goes. It goes around something
/// whose frame stays the same while clicks in the list change the reactions, so the popover stays where it opened. A chat's
/// row does so with `keepsReactionRoom`. History's does not need to, since nothing can be changed there.
struct AllReactionsPopover<Content: View>: View {
    let reactions: [TranscriptRow.Reaction]
    let actions: ReactionActions?
    /// Whether the message shows no reactions, as while it is edited or once it is retracted.
    var isClosed = false
    @Binding var isPresented: Bool
    @ContentBuilder let content: (_ listAll: @escaping (CGRect) -> Void) -> Content
    /// Where "+N" was when it was clicked.
    @State private var anchor = CGRect.zero
    @Environment(\.isMeasuredRow) private var isMeasured

    var body: some View {
        // `isPresented` belongs to the row on screen. The copy that is only measured disappears whenever the next row is
        // measured, and would then close the list on screen.
        if isMeasured {
            content { _ in }
        } else {
            content { frame in
                anchor = frame
                isPresented = true
            }
            .coordinateSpace(.reactions)
            .popover(isPresented: $isPresented, attachmentAnchor: .rect(.rect(anchor)), arrowEdge: .top) {
                AllReactions(reactions: reactions, actions: actions)
            }
            .onChange(of: isPresented) {
                if isPresented {
                    actions?.refreshEncryption()
                }
            }
            .onChange(of: isClosed) {
                if isClosed {
                    isPresented = false
                }
            }
            // A row that comes back into view does not open its list again.
            .onDisappear { isPresented = false }
        }
    }
}

private extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
    /// What an `AllReactionsPopover` is around.
    static var reactions: NamedCoordinateSpace {
        .named("reactions")
    }
}

/// All reactions on a message, a few to a line. A click on one adds or removes the user's own, which shows right there,
/// since the chip can be one that the message itself hides behind "+N".
struct AllReactions: View {
    let reactions: [TranscriptRow.Reaction]
    let actions: ReactionActions?
    @State private var listed: ListedReactions

    init(reactions: [TranscriptRow.Reaction], actions: ReactionActions?) {
        self.reactions = reactions
        self.actions = actions
        self._listed = State(initialValue: ListedReactions(reactions))
    }

    private static let chipsPerLine = 5
    /// Room for an emoji and a count of two digits, so a chip keeps its width when its count appears or grows, and the ones
    /// after it stay under the pointer.
    static let chipWidth: CGFloat = 52
    private static let linesBeforeScrolling = 8
    private static let padding: CGFloat = 8
    /// The room a scroll bar that always shows takes.
    private static let scrollBarWidth: CGFloat = 20

    private static var scrollingWidth: CGFloat {
        CGFloat(chipsPerLine) * (chipWidth + ReactionChips.spacing) - ReactionChips.spacing + 2 * padding + scrollBarWidth
    }

    private var lines: [ArraySlice<TranscriptRow.Reaction>] {
        let reactions = listed.reactions
        return stride(from: 0, to: reactions.count, by: Self.chipsPerLine).map { reactions[$0...].prefix(Self.chipsPerLine) }
    }

    var body: some View {
        Group {
            if lines.count <= Self.linesBeforeScrolling {
                VStack(alignment: .leading, spacing: ReactionChips.spacing) { chips }
                    .padding(Self.padding)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ReactionChips.spacing) { chips }
                        .padding(Self.padding)
                }
                .frame(width: Self.scrollingWidth, height: CGFloat(Self.linesBeforeScrolling) * (ReactionChip.height + ReactionChips.spacing))
            }
        }
        .onChange(of: reactions) {
            listed.update(with: reactions)
        }
    }

    private var chips: some View {
        ForEach(lines, id: \.startIndex) { line in
            HStack(spacing: ReactionChips.spacing) {
                ForEach(line) { reaction in
                    ReactionChip(
                        reaction: reaction, toggle: actions?.toggle(reaction), goesUnencrypted: actions?.goUnencrypted == true, hasRing: false,
                        minWidth: Self.chipWidth
                    )
                    .opacity(reaction.people.isEmpty ? 0.45 : 1)
                }
            }
        }
    }
}
