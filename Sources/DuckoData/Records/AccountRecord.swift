import Foundation
import SwiftData

@Model
final class AccountRecord {
    @Attribute(.unique) var id: UUID
    var jid: String
    var displayName: String?
    var isEnabled: Bool
    var connectOnLaunch: Bool
    var host: String?
    var port: Int?
    var resource: String?
    var requireTLS: Bool = true
    var rosterVersion: String?
    var certificateFingerprint: String?
    var allowsPLAIN = false
    /// The account's `SignInMethod` raw value.
    var signInMethod = "password"
    /// The account's `[String: ChannelSearchLimit]`, JSON-encoded.
    var channelSearchLimits: Data?
    var importedFrom: String?
    /// The account's place in the user's order of accounts, lowest first. Accounts on the same place keep the order
    /// they were added in.
    var position = 0
    @Relationship(deleteRule: .nullify, inverse: \ContactRecord.account)
    var contacts: [ContactRecord]
    @Relationship(deleteRule: .nullify, inverse: \ConversationRecord.account)
    var conversations: [ConversationRecord]
    var createdAt: Date

    init(
        id: UUID,
        jid: String,
        displayName: String? = nil,
        isEnabled: Bool = true,
        connectOnLaunch: Bool = false,
        host: String? = nil,
        port: Int? = nil,
        resource: String? = nil,
        requireTLS: Bool = true,
        rosterVersion: String? = nil,
        certificateFingerprint: String? = nil,
        allowsPLAIN: Bool = false,
        importedFrom: String? = nil,
        contacts: [ContactRecord] = [],
        conversations: [ConversationRecord] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.jid = jid
        self.displayName = displayName
        self.isEnabled = isEnabled
        self.connectOnLaunch = connectOnLaunch
        self.host = host
        self.port = port
        self.resource = resource
        self.requireTLS = requireTLS
        self.rosterVersion = rosterVersion
        self.certificateFingerprint = certificateFingerprint
        self.allowsPLAIN = allowsPLAIN
        self.importedFrom = importedFrom
        self.contacts = contacts
        self.conversations = conversations
        self.createdAt = createdAt
    }
}
