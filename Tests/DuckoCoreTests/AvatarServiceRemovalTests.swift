import DuckoTestSupport
import Foundation
import struct os.OSAllocatedUnfairLock
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

private let photo = AvatarPayloads.validPNGBase64
private let photoHash = sha1Hex(Array(Data(base64Encoded: photo) ?? Data()))

/// Tells from outside the client's actor whether the client still has a connected address.
private final class ConnectedAddressProbe: XMPPModule, Sendable {
    private let context = OSAllocatedUnfairLock<ModuleContext?>(initialState: nil)
    let features: [String] = []

    var isConnected: Bool {
        context.withLock { $0 }?.connectedJID() != nil
    }

    func setUp(_ context: ModuleContext) {
        self.context.withLock { $0 = context }
    }
}

extension AvatarServiceTests {
    @MainActor
    struct Removal {
        /// A signed-in account that advertises its vCard's photo, with only what follows sign-in left in `sentBytes`.
        private static func signedIn(
            accountInfo: AccountInfoAnswer = .pep, server behavior: ScriptedAvatarServer.Behavior = .init(photo: photo)
        ) async throws -> (PresenceModuleFixture, ScriptedAvatarServer) {
            let fixture = try await connectWithPresenceModule(accountInfo: accountInfo)
            let server = ScriptedAvatarServer(behavior)
            await server.serve(on: fixture.transport1)
            await fixture.signIn()
            await fixture.transport1.clearSentBytes()
            return (fixture, server)
        }

        private static func removalError(_ fixture: PresenceModuleFixture) async -> String? {
            do {
                try await fixture.service.removeAvatar(accountID: fixture.accountID)
                return nil
            } catch {
                return error.localizedDescription
            }
        }

        private static func text(_ error: AvatarService.AvatarServiceError) -> String? {
            error.errorDescription
        }

        /// The steps of a removal among `stanzas`, in the order they were sent.
        private static func steps(in stanzas: [String]) -> [String] {
            stanzas.compactMap { stanza in
                if isEmptyMetadataPublish(stanza) { return "announce" }
                if isDelete(of: XMPPNamespaces.avatarData)(stanza) { return "delete data" }
                if isDelete(of: XMPPNamespaces.avatarMetadata)(stanza) { return "delete metadata" }
                if isOwnVCardGet(stanza) { return "read vCard" }
                if isVCardSet(stanza) { return stanza.contains("<PHOTO>") ? "write photo" : "clear photo" }
                if stanza.contains("<presence") { return stanza.contains("<photo/>") ? "advertise none" : "other presence" }
                return stanza
            }
        }

        private static let allSteps = ["announce", "delete data", "delete metadata", "read vCard", "clear photo", "advertise none"]

        /// A server that converts avatars can still keep the photo in the vCard, as Openfire does.
        @Test(arguments: [AccountInfoAnswer.pep, .pepWithConversion])
        func `a removal announces it, deletes both nodes, clears the vCard photo and then advertises none`(accountInfo: AccountInfoAnswer) async throws {
            let (fixture, _) = try await Self.signedIn(accountInfo: accountInfo)

            try await fixture.service.removeAvatar(accountID: fixture.accountID)

            #expect(await Self.steps(in: fixture.stanzas()) == Self.allSteps)
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == nil)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `a vCard the server already cleared is not written`() async throws {
            let (fixture, _) = try await Self.signedIn(accountInfo: .pepWithConversion, server: .init(photo: photo, clearsPhotoWithMetadata: true))

            try await fixture.service.removeAvatar(accountID: fixture.accountID)

            #expect(await Self.steps(in: fixture.stanzas()) == Self.allSteps.filter { $0 != "clear photo" })
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `without PEP on the account a removal clears only the vCard photo`() async throws {
            let (fixture, _) = try await Self.signedIn(accountInfo: .withoutPEP)

            try await fixture.service.removeAvatar(accountID: fixture.accountID)

            #expect(await Self.steps(in: fixture.stanzas()) == ["read vCard", "clear photo", "advertise none"])
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// Another device can put such a photo there while My Profile still shows the earlier one.
        @Test(arguments: [ScriptedAvatarServer.Behavior(photo: "@"), .init(photoURL: "https://example.com/me.png")])
        func `a vCard photo that only links to a picture, or whose data is broken, is cleared too`(behavior: ScriptedAvatarServer.Behavior) async throws {
            let (fixture, _) = try await Self.signedIn(server: behavior)

            try await fixture.service.removeAvatar(accountID: fixture.accountID)

            let vcardSet = try #require(await fixture.stanzas().first(where: isVCardSet))
            #expect(!vcardSet.contains("<PHOTO"))
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test(arguments: [
            ("item-not-found", "item-not-found", false), ("forbidden", "item-not-found", true), ("item-not-found", "forbidden", false)
        ])
        func `only picture data the server refuses to delete is reported, after every other step`(
            dataCondition: String, metadataCondition: String, isReported: Bool
        ) async throws {
            let conditions = [XMPPNamespaces.avatarData: dataCondition, XMPPNamespaces.avatarMetadata: metadataCondition]
            let (fixture, _) = try await Self.signedIn(server: .init(photo: photo, deleteConditions: conditions))

            let error = await Self.removalError(fixture)

            #expect(error == (isReported ? Self.text(.pictureDataKept) : nil))
            #expect(await Self.steps(in: fixture.stanzas()) == Self.allSteps)
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == nil)
            #expect(fixture.profileService.ownProfile(for: fixture.accountID)?.photoData == nil)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `picture data whose deletion gets no answer is reported, after every other step`() async throws {
            let (fixture, _) = try await Self.signedIn()
            await fixture.transport1.blockSends(where: isDelete(of: XMPPNamespaces.avatarData))
            let removal = Task { await Self.removalError(fixture) }
            await fixture.transport1.waitForBlockedSend()
            await fixture.transport1.failBlockedSends(with: XMPPClientError.timeout)

            #expect(await removal.value == Self.text(.pictureDataKept))

            #expect(await Self.steps(in: fixture.stanzas()) == Self.allSteps.filter { $0 != "delete data" })
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test(arguments: [[:], [XMPPNamespaces.avatarData: "forbidden"]])
        func `a photo the vCard kept is reported and stays advertised whatever the deletions did`(deleteConditions: [String: String]) async throws {
            let (fixture, server) = try await Self.signedIn(server: .init(photo: photo, vcardSet: .error, deleteConditions: deleteConditions))

            #expect(await Self.removalError(fixture) == Self.text(.pictureNotRemoved))
            #expect(await !Self.steps(in: fixture.stanzas()).contains("advertise none"))
            await fixture.presenceService.setPresence(.away, message: nil, accountID: fixture.accountID)

            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == photoHash)
            #expect(try await lastBroadcastPresence(on: fixture.transport1).contains("<photo>\(photoHash)</photo>"))
            await expectOtherDevicePicture(on: fixture, server)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        enum LostConnection: CaseIterable {
            /// The deletion's write fails.
            case write
            /// The teardown fails the deletion that waits for its answer.
            case pendingRequest
            /// The connected address is gone by the time the vCard is read, which then throws.
            case vcardRead
        }

        /// A client fails its requests before the account stops counting as connected.
        @Test(arguments: LostConnection.allCases)
        func `a connection lost during a removal is reported as one while the account still counts as connected`(lost: LostConnection) async throws {
            let unanswered: Set<String> = switch lost {
            case .write: []
            case .pendingRequest: [XMPPNamespaces.avatarData]
            case .vcardRead: [XMPPNamespaces.avatarMetadata]
            }
            let (fixture, _) = try await Self.signedIn(server: .init(photo: photo, unansweredDeletes: unanswered))
            let probe = ConnectedAddressProbe()
            await fixture.client1.register(probe)
            // The account then never hears that its client disconnected.
            fixture.accountService.connectionResources[fixture.accountID]?.eventTask?.cancel()
            if lost == .write { await fixture.transport1.blockSends(where: isDelete(of: XMPPNamespaces.avatarData)) }

            let removal = Task { await Self.removalError(fixture) }
            switch lost {
            case .write:
                await fixture.transport1.waitForBlockedSend()
                await fixture.transport1.failBlockedSends(with: XMPPClientError.sendFailed("closed"))
            case .pendingRequest:
                _ = try await sentStanza(on: fixture.transport1, matching: isDelete(of: XMPPNamespaces.avatarData))
                await fixture.transport1.simulateDisconnect()
            case .vcardRead:
                let deletion = try await sentStanza(on: fixture.transport1, matching: isDelete(of: XMPPNamespaces.avatarMetadata))
                let id = try #require(extractIQID(from: deletion))
                Self.holdMainActor(until: { !probe.isConnected }, after: {
                    await fixture.transport1.simulateReceive("<iq type='result' id='\(id)'/>")
                    await fixture.transport1.simulateDisconnect()
                })
                #expect(!probe.isConnected)
            }
            let error = await removal.value

            #expect(error == Self.text(.notConnected(fixture.accountID)))
            #expect(fixture.accountService.connectedClient(for: fixture.accountID) === fixture.client1)
            #expect(fixture.service.ownAvatarHash(for: fixture.accountID) == photoHash)
            #expect(await !Self.steps(in: fixture.stanzas()).contains("read vCard"))
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        /// Runs `work` off the main actor and keeps the main actor from running anything until `condition` holds, for up
        /// to five seconds. The removal's answer is then handled only after the teardown behind it.
        private static func holdMainActor(until condition: () -> Bool, after work: @escaping @Sendable () async -> Void) {
            Task.detached { await work() }
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline {
                usleep(1000)
            }
        }

        @Test
        func `a removal cut off by a drop finishes when it is asked for again`() async throws {
            let (fixture, _) = try await Self.signedIn(server: .init(photo: photo, unansweredDeletes: [XMPPNamespaces.avatarMetadata]))
            let removal = Task { await Self.removalError(fixture) }
            _ = try await sentStanza(on: fixture.transport1, matching: isDelete(of: XMPPNamespaces.avatarMetadata))
            let server = ScriptedAvatarServer(.init(photo: photo, deleteConditions: [XMPPNamespaces.avatarData: "item-not-found"]))
            await server.serve(on: fixture.transport2)
            _ = try await reconnectOnto(
                fixture.accountService, accountID: fixture.accountID, transport2: fixture.transport2, previousClient: fixture.client1
            )
            await fixture.client1.disconnect()
            #expect(await removal.value == Self.text(.notConnected(fixture.accountID)))

            try await fixture.service.removeAvatar(accountID: fixture.accountID)

            let sent = await fixture.transport2.sentBytes.map { String(decoding: $0, as: UTF8.self) }
            #expect(sent.contains(where: isVCardSet))
            #expect(sent.last { $0.contains("<presence") }?.contains("<photo/>") == true)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }
    }

    @MainActor
    struct AccountFeatures {
        enum Action: CaseIterable {
            case publish, remove
        }

        /// The client fails the query before the account stops counting as connected.
        @Test(arguments: Action.allCases)
        func `a connection lost while the features are asked for is reported as one`(action: Action) async throws {
            let fixture = try await connectWithPresenceModule(accountInfo: .refused)
            let picture = try imageData(width: 2, height: 2, type: .png)
            // The account then never hears that its client disconnected.
            fixture.accountService.connectionResources[fixture.accountID]?.eventTask?.cancel()
            await fixture.transport1.blockSends(where: isAccountInfoGet)
            let attempt = Task {
                switch action {
                case .publish: _ = try await fixture.service.publishAvatar(imageData: picture, accountID: fixture.accountID)
                case .remove: try await fixture.service.removeAvatar(accountID: fixture.accountID)
                }
            }
            await fixture.transport1.waitForBlockedSend()

            await fixture.transport1.simulateDisconnect()
            let error = await #expect(throws: AvatarService.AvatarServiceError.self) { try await attempt.value }

            #expect(error?.localizedDescription == AvatarService.AvatarServiceError.notConnected(fixture.accountID).localizedDescription)
            #expect(fixture.accountService.connectedClient(for: fixture.accountID) === fixture.client1)
            await fixture.transport1.releaseBlockedSends()
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `publishing and removing use the features sign-in asked for`() async throws {
            let fixture = try await connectWithPresenceModule()
            let server = ScriptedAvatarServer()
            await server.serve(on: fixture.transport1)

            try await fixture.service.publishAvatar(imageData: imageData(width: 2, height: 2, type: .png), accountID: fixture.accountID)
            try await fixture.service.removeAvatar(accountID: fixture.accountID)

            #expect(await !fixture.stanzas().contains(where: isAccountInfoGet))
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }

        @Test
        func `after a refused query a publish and a removal each ask once more and say that the server gave no answer`() async throws {
            let fixture = try await connectWithPresenceModule(accountInfo: .refused)
            let picture = try imageData(width: 2, height: 2, type: .png)

            let publishError = await #expect(throws: AvatarService.AvatarServiceError.self) {
                try await fixture.service.publishAvatar(imageData: picture, accountID: fixture.accountID)
            }
            #expect(await fixture.stanzas().count(where: isAccountInfoGet) == 1)
            let removalError = await #expect(throws: AvatarService.AvatarServiceError.self) {
                try await fixture.service.removeAvatar(accountID: fixture.accountID)
            }

            #expect(await fixture.stanzas().count(where: isAccountInfoGet) == 2)
            #expect(publishError?.localizedDescription == "The server did not say what it supports. Try again.")
            #expect(removalError?.localizedDescription == publishError?.localizedDescription)
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }
    }

    @MainActor
    struct OwnProfilePhoto {
        @Test
        func `a published and a removed picture reach the own profile, whose other fields stay`() async throws {
            let fixture = try await connectWithPresenceModule()
            let server = ScriptedAvatarServer()
            await server.serve(on: fixture.transport1)
            fixture.profileService.setOwnProfileForTesting(ProfileInfo(fullName: "Alice"), accountID: fixture.accountID)

            let avatar = try await fixture.service.publishAvatar(imageData: imageData(width: 2, height: 2, type: .png), accountID: fixture.accountID)

            #expect(fixture.profileService.ownProfile(for: fixture.accountID)
                == ProfileInfo(fullName: "Alice", photoData: avatar.data, photoType: "image/png"))

            try await fixture.service.removeAvatar(accountID: fixture.accountID)

            #expect(fixture.profileService.ownProfile(for: fixture.accountID) == ProfileInfo(fullName: "Alice"))
            await fixture.accountService.disconnect(accountID: fixture.accountID)
        }
    }
}
