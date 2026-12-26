import DuckoCore
import SwiftUI

/// What the user can do with a message: the bar that shows while the pointer is on it, its right-click menu, and React and
/// Reply for assistive tech. It stays while the bubble inside is built anew, as when its first reaction arrives, and so
/// does what the bar has open.
struct MessageHoverArea: ViewModifier {
    let row: TranscriptRow.Message
    let windowState: ChatWindowState
    /// Whether the message is an image that shares its bubble with others. The bar then sits on the image.
    var isTile = false
    @State private var isHovering = false
    @State private var offer: ReactionOffer?

    private var message: ChatMessage {
        row.message
    }

    func body(content: Content) -> some View {
        content
            .accessibilityActions {
                // An edited bubble has nowhere to show the picker.
                if row.editText == nil {
                    if windowState.canReact(to: message) {
                        Button("React", action: pickReaction)
                    }
                    if MessageAction.canReply(to: message) {
                        Button("Reply") { windowState.startReply(to: message) }
                    }
                }
            }
            .modifier(MessageHoverBarOverlay(
                row: row, windowState: windowState, isTile: isTile, isHovering: isHovering, offer: $offer, pickReaction: pickReaction
            ))
            .onPointerInRow { isInRow in
                isHovering = isInRow
                refreshEncryption()
            }
            .onChange(of: row.reactions.isEmpty, refreshEncryption)
            // The editor's own menu, with Paste and spelling, takes the right-click of an edited bubble.
            .contextMenu {
                if row.editText == nil {
                    MessageContextMenu(message: message, windowState: windowState, pickReaction: pickReaction)
                }
            }
    }

    /// Finds out how reactions go out before the user can click one here.
    private func refreshEncryption() {
        guard isHovering, !row.reactions.isEmpty else { return }
        Task { await windowState.refreshReactionEncryption(for: message) }
    }

    private func pickReaction() {
        windowState.leavePanel()
        Task {
            let newOffer = await windowState.reactionOffer(for: message)
            // A second click while the first one waited opens nothing more.
            if offer == nil {
                offer = newOffer
            }
        }
    }
}

/// Draws a message's bar beside its bubble or on its tile. The bar takes no part in the row's layout, so the row's height
/// and the bubble's width are the same with and without it.
struct MessageHoverBarOverlay: ViewModifier {
    let row: TranscriptRow.Message
    let windowState: ChatWindowState
    let isTile: Bool
    /// Whether the pointer is on the message, or in the menu that the bar's "…" opened.
    let isHovering: Bool
    /// What the open reaction picker offers, or nil while there is none.
    @Binding var offer: ReactionOffer?
    let pickReaction: () -> Void

    /// The space between the bubble and the bar.
    private static let gap: CGFloat = 6
    /// The space around the bar in a tile's corner.
    private static let tileInset: CGFloat = 4

    private var message: ChatMessage {
        row.message
    }

    /// Whether the user picks a reaction, in the picker or in the emoji panel, which both need the bar's place.
    private var isPickingReaction: Bool {
        offer != nil || windowState.reactions.panelRequest?.messageID == message.id
    }

    /// Not for the emoji panel alone, since macOS does not say when the user closes it without a choice.
    private var showsBar: Bool {
        isHovering || offer != nil
    }

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(MessageHoverAnchors.Key.self) { anchors in
            if isHovering || isPickingReaction {
                GeometryReader { geometry in
                    bar(anchors: anchors, in: geometry)
                }
            }
        }
    }

    @ContentBuilder
    private func bar(anchors: MessageHoverAnchors, in geometry: GeometryProxy) -> some View {
        let place = isTile ? MessageBarContent.Place.onTile(width: geometry.size.width) : .besideBubble(hasMark: anchors.mark != nil)
        if let content = windowState.barContent(for: message, at: place, isPickingReaction: isPickingReaction) {
            let bar = MessageHoverBar(
                message: message, windowState: windowState, content: content, isOnTile: isTile, isPickerOpen: offer != nil,
                pickReaction: pickReaction
            )
            bar.popover(item: $offer, attachmentAnchor: .rect(.rect(bar.frameOfPickerButton)), arrowEdge: .top) { offer in
                ReactionPicker(offer: offer, reactions: row.reactions, encryption: windowState.reactions.encryption) { emoji, acceptsUnencrypted in
                    self.offer = nil
                    Task { await windowState.toggleReaction(emoji, on: message, acceptsUnencrypted: acceptsUnencrypted) }
                } openPanel: { acceptsUnencrypted in
                    self.offer = nil
                    windowState.reactions.panelRequest = EmojiPanelRequest(messageID: message.id, acceptsUnencrypted: acceptsUnencrypted)
                }
            }
            .opacity(showsBar ? 1 : 0)
            .background {
                if let request = windowState.reactions.panelRequest, request.messageID == message.id {
                    EmojiPanelCatcher(
                        onInsert: { text in Task { await windowState.react(with: text, chosenFor: request) } },
                        onEnd: { windowState.endPanelRequest(request) },
                        onTurnToText: { windowState.composerFocusRequest += 1 }
                    )
                    .id(request.id)
                }
            }
            .offset(origin(of: content, anchors: anchors, in: geometry))
        }
    }

    private func origin(of content: MessageBarContent, anchors: MessageHoverAnchors, in geometry: GeometryProxy) -> CGSize {
        guard !isTile else { return CGSize(width: Self.tileInset, height: Self.tileInset) }
        guard let anchor = anchors.bubble else { return .zero }
        let bubble = geometry[anchor]
        let width = MessageHoverBar.width(of: content)
        // The widest bubble leaves the bar a little less than its full gap.
        let x = if message.isOutgoing {
            max(0, (anchors.mark.map { geometry[$0].minX } ?? bubble.minX) - Self.gap - width)
        } else {
            min(geometry.size.width - width, bubble.maxX + Self.gap)
        }
        return CGSize(width: x, height: bubble.midY - MessageHoverBar.buttonSize / 2)
    }
}
