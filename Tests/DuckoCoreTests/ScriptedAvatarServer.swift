import DuckoTestSupport
import Foundation
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Keeps an account's own vCard photo and answers the requests that publish, remove and read the own avatar.
final class ScriptedAvatarServer: Sendable {
    struct Behavior {
        /// The vCard's photo as base64, or nil for a vCard without one.
        var photo: String?
        /// The web address the vCard's photo links to in place of `photo`, or nil for none.
        var photoURL: String?
        var vcardGet = ScriptedAnswer.result
        var vcardSet = ScriptedAnswer.result
        /// The error condition each avatar node's publish is refused with, by node. Other publishes succeed.
        var publishConditions: [String: String] = [:]
        /// The avatar nodes whose publish gets no answer.
        var unansweredPublishes: Set<String> = []
        /// The error condition each avatar node's deletion is refused with, by node. Other deletions succeed.
        var deleteConditions: [String: String] = [:]
        /// The avatar nodes whose deletion gets no answer.
        var unansweredDeletes: Set<String> = []
        /// Whether empty avatar metadata also clears the vCard's photo, as Prosody does.
        var clearsPhotoWithMetadata = false
    }

    private let behavior: OSAllocatedUnfairLock<Behavior>

    init(_ behavior: Behavior = Behavior()) {
        self.behavior = OSAllocatedUnfairLock(initialState: behavior)
    }

    func change(_ change: @Sendable (inout Behavior) -> Void) {
        behavior.withLock { change(&$0) }
    }

    func serve(on transport: MockTransport) async {
        await transport.autoReply { [self] stanza in
            guard stanza.hasPrefix("<iq "), let id = extractIQID(from: stanza) else { return nil }
            return behavior.withLock { Self.reply(to: stanza, id: id, behavior: &$0) }
        }
    }

    private static func reply(to stanza: String, id: String, behavior: inout Behavior) -> String? {
        if isOwnVCardGet(stanza) {
            let linked = behavior.photoURL.map { "<vCard xmlns='vcard-temp'><PHOTO><EXTVAL>\($0)</EXTVAL></PHOTO></vCard>" }
            return answer(behavior.vcardGet, id: id, body: linked ?? vcardBody(binval: behavior.photo))
        }
        if isVCardSet(stanza) {
            if [.result, .errorAfterApplying].contains(behavior.vcardSet) {
                behavior.photoURL = nil
                behavior.photo = stanza.firstMatch(of: /<BINVAL>(.*)<\/BINVAL>/).map { String($0.1) }
            }
            return answer(behavior.vcardSet, id: id)
        }
        if let node = [XMPPNamespaces.avatarData, XMPPNamespaces.avatarMetadata].first(where: { isDelete(of: $0)(stanza) }) {
            guard !behavior.unansweredDeletes.contains(node) else { return nil }
            return behavior.deleteConditions[node].map { iqError(id: id, condition: $0) } ?? answer(.result, id: id)
        }
        if stanza.contains("<publish ") {
            let isTo = { (node: String) in stanza.contains("<publish node=\"\(node)\"") }
            guard !behavior.unansweredPublishes.contains(where: isTo) else { return nil }
            if let condition = behavior.publishConditions.first(where: { isTo($0.key) })?.value { return iqError(id: id, condition: condition) }
            if behavior.clearsPhotoWithMetadata, isEmptyMetadataPublish(stanza) { behavior.photo = nil }
            return answer(.result, id: id)
        }
        // It keeps no PEP items, neither published avatars nor bookmarks.
        return stanza.contains("<items ") ? iqError(id: id, condition: "item-not-found") : nil
    }

    private static func answer(_ answer: ScriptedAnswer, id: String, body: String = "") -> String? {
        switch answer {
        case .result: "<iq type='result' id='\(id)'>\(body)</iq>"
        case .error, .errorAfterApplying: iqError(id: id, condition: "internal-server-error")
        case .none: nil
        }
    }
}

/// Expects the account to follow a picture another of its devices sets, as it does once no change of its own runs.
@MainActor
func expectOtherDevicePicture(on fixture: PresenceModuleFixture, _ server: ScriptedAvatarServer, sourceLocation: SourceLocation = #_sourceLocation) async {
    let picture = Data("a picture from another device".utf8)
    let hash = sha1Hex(Array(picture))
    server.change { $0.photo = picture.base64EncodedString() }
    guard let account = BareJID.parse(testJIDString) else { return }
    await fixture.deliver(.pepItemsPublished(from: account, node: XMPPNamespaces.avatarMetadata, items: [avatarMetadataItem(id: hash)]))
    #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == hash, sourceLocation: sourceLocation)
}

func isEmptyMetadataPublish(_ stanza: String) -> Bool {
    let node = XMPPNamespaces.avatarMetadata
    return stanza.contains("<publish node=\"\(node)\"><item id=\"current\"><metadata xmlns=\"\(node)\"/></item>")
}
