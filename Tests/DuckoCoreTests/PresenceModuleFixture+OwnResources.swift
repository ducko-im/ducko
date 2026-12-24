import DuckoTestSupport
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// What another of the account's resources says in its presence about the avatar.
enum AnnouncedAvatar {
    case hash(String?)
    /// No avatar update element, as a client without vCard avatars sends it.
    case unsupported
    case offline
}

extension PresenceModuleFixture {
    /// Delivers a fresh session's start, whose first read `ScriptedAvatarServer` or the test answers.
    func signIn() async {
        guard let session = FullJID.parse("\(testJIDString)/ducko") else { return }
        await deliver(.connected(session))
    }

    /// Hands the presence module a presence of the account's `resource`, and the service each event the module raises
    /// for it, in that order. Does not wait for the read that may follow.
    func announce(_ avatar: AnnouncedAvatar, from resource: String = "phone") throws {
        let from = try JID.full(ownResource(resource))
        let type: XMPPPresence.PresenceType? = if case .offline = avatar { .unavailable } else { nil }
        var presence = XMPPPresence(type: type)
        presence.from = from
        if case let .hash(hash) = avatar {
            var photo = XMLElement(name: "photo")
            if let hash { photo.addText(hash) }
            var update = XMLElement(name: "x", namespace: XMPPNamespaces.vcardAvatarUpdate)
            update.addChild(photo)
            presence.element.addChild(update)
        }
        try #require(accountService.presenceModule(for: accountID)).handlePresence(presence)
        if case let .hash(hash) = avatar {
            service.receiveAvatarEvent(.vcardAvatarHashReceived(from: from, hash: hash), accountID: accountID)
        }
        service.receiveAvatarEvent(.presenceUpdated(from: from, presence: presence), accountID: accountID)
    }

    func stanzas() async -> [String] {
        await transport1.sentBytes.map { String(decoding: $0, as: UTF8.self) }
    }

    func ownVCardReads() async -> Int {
        await stanzas().count(where: isOwnVCardGet)
    }

    /// The presences sent to contacts, which name no recipient.
    func broadcasts() async -> [String] {
        await stanzas().filter { $0.contains("<presence") && !$0.contains(" to=") }
    }

    /// Answers the `number`th own-vCard get, counted from 1, with a vCard whose photo is `photo`, or with an error.
    func answerRead(_ number: Int, photo: String?, fails: Bool = false) async throws {
        try await eventually { await ownVCardReads() >= number }
        let get = await stanzas().filter(isOwnVCardGet)[number - 1]
        let id = try #require(extractIQID(from: get))
        await transport1.simulateReceive(fails
            ? iqError(id: id, condition: "internal-server-error", type: "wait")
            : "<iq type='result' id='\(id)'>\(vcardBody(binval: photo))</iq>")
    }
}
