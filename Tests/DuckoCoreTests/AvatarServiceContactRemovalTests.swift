import DuckoTestSupport
import Foundation
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let storedHash = String(repeating: "a", count: 40)

/// What the server answers when asked for the contact's picture in one place.
private enum PictureAnswer {
    case picture
    case empty
    case error(String)
}

/// Answers the metadata and vCard requests for `peer@example.com` on `transport`.
private func answerPictureRequests(on transport: MockTransport, metadata: PictureAnswer, vcard: PictureAnswer) async {
    await transport.autoReply { stanza in
        guard stanza.contains("to=\"peer@example.com\""), let id = extractIQID(from: stanza) else { return nil }
        let isVCard = stanza.contains("vcard-temp")
        guard isVCard || stanza.contains(XMPPNamespaces.avatarMetadata) else { return nil }
        let info = "<info id='\(storedHash)' type='image/png'/>"
        func items(_ content: String) -> String {
            """
            <pubsub xmlns='\(XMPPNamespaces.pubsub)'><items node='\(XMPPNamespaces.avatarMetadata)'>\
            <item id='current'><metadata xmlns='\(XMPPNamespaces.avatarMetadata)'>\(content)</metadata></item></items></pubsub>
            """
        }
        let body: String
        switch isVCard ? vcard : metadata {
        case .picture: body = isVCard ? vcardBody(binval: AvatarPayloads.validPNGBase64) : items(info)
        case .empty: body = isVCard ? vcardBody(binval: nil) : items("")
        case let .error(condition):
            return iqError(id: id, condition: condition, from: "peer@example.com")
        }
        return "<iq type='result' from='peer@example.com' id='\(id)'>\(body)</iq>"
    }
}

extension AvatarServiceTests {
    /// A contact's client can announce that they have no picture while it starts, and some servers do so for a picture
    /// that only PEP holds.
    @MainActor
    struct ContactWithoutPhoto {
        private struct Case: CustomTestStringConvertible {
            let testDescription: String
            let metadata: PictureAnswer
            let vcard: PictureAnswer
            let keepsPicture: Bool
        }

        private nonisolated static let cases = [
            Case(testDescription: "the metadata names a picture", metadata: .picture, vcard: .empty, keepsPicture: true),
            Case(testDescription: "the vCard has a picture", metadata: .error("item-not-found"), vcard: .picture, keepsPicture: true),
            Case(testDescription: "neither has one, as empty answers", metadata: .empty, vcard: .empty, keepsPicture: false),
            Case(testDescription: "neither has one, as item-not-found", metadata: .error("item-not-found"), vcard: .error("item-not-found"), keepsPicture: false),
            Case(testDescription: "neither is offered", metadata: .error("service-unavailable"), vcard: .error("service-unavailable"), keepsPicture: false),
            Case(testDescription: "PEP is not implemented", metadata: .error("feature-not-implemented"), vcard: .empty, keepsPicture: false),
            Case(testDescription: "the metadata cannot be read", metadata: .error("internal-server-error"), vcard: .empty, keepsPicture: true),
            Case(testDescription: "the vCard cannot be read", metadata: .empty, vcard: .error("internal-server-error"), keepsPicture: true)
        ]

        private static func connectWithStoredPicture(hash: String = storedHash) async throws -> ConnectedAvatarService {
            let connected = try await connectAvatarService()
            var contact = try await fetchPeerContact(connected)
            contact.avatarHash = hash
            contact.avatarData = Data("stored".utf8)
            try await connected.store.upsertContact(contact)
            return connected
        }

        @Test(arguments: cases)
        private func `an empty photo hash clears the picture only when it is gone everywhere`(_ testCase: Case) async throws {
            let connected = try await Self.connectWithStoredPicture()
            await answerPictureRequests(on: connected.transport, metadata: testCase.metadata, vcard: testCase.vcard)

            await connected.service.handleEvent(.vcardAvatarHashReceived(from: .bare(connected.peerJID), hash: nil), accountID: connected.accountID)

            let contact = try await fetchPeerContact(connected)
            #expect(contact.avatarHash == (testCase.keepsPicture ? storedHash : nil))
            #expect((contact.avatarData != nil) == testCase.keepsPicture)
            // Only a change reloads the contact list, which nothing loaded before.
            #expect(connected.rosterService.groups.isEmpty == testCase.keepsPicture)
            await connected.accountService.disconnect(accountID: connected.accountID)
        }

        @Test
        func `a picture that arrives during the check stays`() async throws {
            let connected = try await Self.connectWithStoredPicture()
            await answerPictureRequests(on: connected.transport, metadata: .empty, vcard: .empty)
            await connected.transport.blockSends { $0.contains("vcard-temp") }
            let check = Task {
                await connected.service.handleEvent(.vcardAvatarHashReceived(from: .bare(connected.peerJID), hash: nil), accountID: connected.accountID)
            }
            await connected.transport.waitForBlockedSend()

            var contact = try await fetchPeerContact(connected)
            contact.avatarHash = "new"
            contact.avatarData = Data("new".utf8)
            try await connected.store.upsertContact(contact)
            await connected.transport.releaseBlockedSends()
            await check.value

            #expect(try await fetchPeerContact(connected).avatarHash == "new")
            await connected.accountService.disconnect(accountID: connected.accountID)
        }

        @Test
        func `empty avatar metadata from the contact clears the picture without a check`() async throws {
            let connected = try await Self.connectWithStoredPicture()
            let sentBefore = await connected.transport.sentBytes.count
            let metadata = DuckoXMPP.XMLElement(name: "metadata", namespace: XMPPNamespaces.avatarMetadata)

            await connected.service.handleEvent(
                .pepItemsPublished(from: connected.peerJID, node: XMPPNamespaces.avatarMetadata, items: [PEPItem(id: "current", payload: metadata)]),
                accountID: connected.accountID
            )

            #expect(try await fetchPeerContact(connected).avatarHash == nil)
            #expect(await connected.transport.sentBytes.count == sentBefore)
            await connected.accountService.disconnect(accountID: connected.accountID)
        }

        /// The stored hash is the contact's metadata id as published, while a presence's hash arrives in lower case.
        @Test
        func `a presence naming the hash that is stored in upper case fetches nothing`() async throws {
            let connected = try await Self.connectWithStoredPicture(hash: storedHash.uppercased())
            let sentBefore = await connected.transport.sentBytes.count
            func announce(_ hash: String) async {
                await connected.service.handleEvent(.vcardAvatarHashReceived(from: .bare(connected.peerJID), hash: hash), accountID: connected.accountID)
            }

            await announce(storedHash)
            #expect(await connected.transport.sentBytes.count == sentBefore)

            await answerPictureRequests(on: connected.transport, metadata: .empty, vcard: .empty)
            await announce(String(repeating: "b", count: 40))
            #expect(await connected.transport.sentBytes.count == sentBefore + 1)
            await connected.accountService.disconnect(accountID: connected.accountID)
        }

        @Test
        func `metadata naming the stored hash in upper case fetches nothing, and a new id is fetched as published`() async throws {
            let connected = try await Self.connectWithStoredPicture()
            func deliver(_ id: String) async {
                await connected.service.handleEvent(
                    .pepItemsPublished(from: connected.peerJID, node: XMPPNamespaces.avatarMetadata, items: [avatarMetadataItem(id: id)]),
                    accountID: connected.accountID
                )
            }
            await deliver(storedHash.uppercased())
            #expect(await !connected.transport.sentBytes.contains { String(decoding: $0, as: UTF8.self).contains(XMPPNamespaces.avatarData) })

            await connected.transport.autoReply { stanza in
                guard stanza.contains(XMPPNamespaces.avatarData), let id = extractIQID(from: stanza) else { return nil }
                return iqError(id: id, condition: "item-not-found", from: "peer@example.com")
            }
            let newID = String(repeating: "B", count: 40)
            await deliver(newID)

            let request = try await sentStanza(on: connected.transport, containing: XMPPNamespaces.avatarData)
            #expect(request.contains("<item id=\"\(newID)\""))
            await connected.accountService.disconnect(accountID: connected.accountID)
        }
    }
}
