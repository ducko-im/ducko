import DuckoCore
import Foundation
import SwiftUI

struct ParticipantSidebar: View {
    @Environment(AppEnvironment.self) private var environment
    let roomJIDString: String
    let roomNickname: String?
    let accountID: UUID?
    /// Runs a kick, ban or voice change, and shows its error.
    let perform: @MainActor (@MainActor () async throws -> Void) async -> Void
    /// Called with the error of a nickname change that failed after its sheet was dismissed.
    let onNicknameLateFailure: (any Error) -> Void
    @State private var isChangingNickname = false

    private var groups: [RoomParticipantGroup] {
        guard let accountID else { return [] }
        return environment.chatService.participantGroups(forRoomJIDString: roomJIDString, accountID: accountID)
    }

    private var myParticipant: RoomParticipant? {
        guard let nickname = roomNickname, let accountID else { return nil }
        let participants = environment.chatService.participants(forRoomJIDString: roomJIDString, accountID: accountID)
        return participants.first { $0.nickname == nickname }
    }

    var body: some View {
        let me = myParticipant
        List {
            ForEach(groups) { group in
                Section(group.affiliation.displayName) {
                    ForEach(group.participants) { participant in
                        ParticipantRow(
                            participant: participant,
                            myParticipant: me,
                            roomJIDString: roomJIDString,
                            accountID: accountID,
                            perform: perform
                        ) {
                            isChangingNickname = true
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .frame(width: 200)
        .accessibilityIdentifier("participant-sidebar")
        .sheet(isPresented: $isChangingNickname) {
            ChangeNicknameSheet(
                nickname: roomNickname ?? "", roomJIDString: roomJIDString, accountID: accountID, onLateFailure: onNicknameLateFailure
            )
        }
    }
}
