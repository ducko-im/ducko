import DuckoXMPP
import Foundation

public extension ChatService {
    /// Everyone the room lists as owner, admin, member or outcast, ordered by rank and then address. The four lists are
    /// queried at once, and the first failure is thrown, so no partial list is returned. An address on two lists,
    /// because an owner changed it between the queries, is kept once at its higher rank.
    func getAllAffiliations(inRoomJIDString roomJIDString: String, accountID: UUID) async throws -> [RoomAffiliationItem] {
        try await affiliationListing(inRoomJIDString: roomJIDString, accountID: accountID, skippingForbidden: false).items
    }

    /// Like `getAllAffiliations`, but a list the room refuses as forbidden, as XEP-0045 lets it refuse the lists it
    /// reserves for admins (§9) and owners (§10), is left out and named in `refused`. Any other failure is thrown.
    func getVisibleAffiliations(inRoomJIDString roomJIDString: String, accountID: UUID) async throws -> RoomAffiliationListing {
        try await affiliationListing(inRoomJIDString: roomJIDString, accountID: accountID, skippingForbidden: true)
    }

    private func affiliationListing(
        inRoomJIDString roomJIDString: String, accountID: UUID, skippingForbidden: Bool
    ) async throws -> RoomAffiliationListing {
        try await withThrowingTaskGroup(of: (RoomAffiliation, [RoomAffiliationItem]?).self) { group in
            for affiliation in RoomAffiliationListing.listedAffiliations {
                group.addTask {
                    do {
                        return try await (
                            affiliation,
                            self.getAffiliationList(affiliation: affiliation, inRoomJIDString: roomJIDString, accountID: accountID)
                        )
                    } catch let error as XMPPStanzaError where skippingForbidden && error.condition == .forbidden {
                        return (affiliation, nil)
                    }
                }
            }
            var byJID: [String: RoomAffiliationItem] = [:]
            var refused: [RoomAffiliation] = []
            for try await (affiliation, items) in group {
                guard let items else {
                    refused.append(affiliation)
                    continue
                }
                for item in items {
                    if let kept = byJID[item.jidString], kept.affiliation.sortPriority <= item.affiliation.sortPriority { continue }
                    byJID[item.jidString] = item
                }
            }
            return RoomAffiliationListing(
                items: byJID.values.sorted { ($0.affiliation.sortPriority, $0.jidString) < ($1.affiliation.sortPriority, $1.jidString) },
                refused: refused.sorted { $0.sortPriority < $1.sortPriority }
            )
        }
    }
}
