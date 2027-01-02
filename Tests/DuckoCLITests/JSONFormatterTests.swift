import DuckoCore
import DuckoXMPP
import Foundation
import Testing
@testable import DuckoCLI

struct JSONFormatterTests {
    let formatter = JSONFormatter()

    @Test func `output is valid JSON`() throws {
        let message = ChatMessage(
            id: UUID(),
            conversationID: UUID(),
            fromJID: "alice@example.com",
            body: "Hello!",
            timestamp: Date(),
            isOutgoing: false,
            isDelivered: false,
            isEdited: false,
            type: "chat"
        )
        let output = formatter.formatMessage(message)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "message")
        #expect(json["from"] == "alice@example.com")
        #expect(json["body"] == "Hello!")
        #expect(json["direction"] == "incoming")
    }

    @Test func `an encrypted message the user sent from another device prints as sent`() throws {
        let message = ChatMessage(
            id: UUID(), conversationID: UUID(), fromJID: "alice@example.com", body: "hi", timestamp: Date(),
            isOutgoing: true, isDelivered: false, isEdited: false, type: "chat", isEncrypted: true
        )
        let accountID = UUID()
        let chat = try Conversation(
            id: message.conversationID, accountID: accountID, jid: #require(BareJID.parse("alice@example.com")), type: .chat,
            isMuted: false, unreadCount: 0, createdAt: Date()
        )
        let data = try #require(formatter.formatEncryptedMessage(message, in: chat, accountID: accountID).data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["direction"] == "outgoing")
        #expect(json["account"] == accountID.uuidString)
        #expect(json["encrypted"] == "true")
    }

    @Test func `undecryptable message is flagged and carries no body`() throws {
        let message = ChatMessage(
            id: UUID(),
            conversationID: UUID(),
            fromJID: "alice@example.com",
            body: "",
            timestamp: Date(),
            isOutgoing: false,
            isDelivered: false,
            isEdited: false,
            type: "chat",
            isEncrypted: true,
            isUndecryptable: true
        )
        let output = formatter.formatMessage(message)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["undecryptable"] == "true")
        #expect(json["body"]?.isEmpty == true)
    }

    @Test func `account output is valid JSON`() throws {
        let jid = try #require(BareJID.parse("alice@example.com"))
        let accountID = UUID()
        let account = Account(
            id: accountID,
            jid: jid,
            isEnabled: true,
            connectOnLaunch: false,
            createdAt: Date()
        )
        let output = formatter.formatAccount(account)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "account")
        #expect(json["jid"] == "alice@example.com")
        #expect(json["id"] == accountID.uuidString)
        #expect(json["is_enabled"] == "true")
        #expect(json["sign_in_method"] == "password")
        #expect(json["allows_plain"] == "false")
        #expect(json["require_tls"] == "true")
    }

    @Test func `a browser account's record names its sign-in method`() throws {
        let jid = try #require(BareJID.parse("alice@example.com"))
        let account = Account(id: UUID(), jid: jid, isEnabled: true, connectOnLaunch: false, signInMethod: .browser, createdAt: Date())
        let output = formatter.formatAccount(account)
        expectSnakeCaseKeys(output)
        let json = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: String])
        #expect(json["sign_in_method"] == "browser")
        #expect(json["require_tls"] == "true")
    }

    // MARK: - formatContactWithPresence

    @Test func `contact with presence is valid JSON`() throws {
        let jid = try #require(BareJID.parse("alice@example.com"))
        let contact = Contact(
            id: UUID(),
            accountID: UUID(),
            jid: jid,
            name: "Alice",
            localAlias: "Ali",
            subscription: .both,
            groups: ["Friends"],
            isBlocked: false,
            createdAt: Date()
        )
        let output = formatter.formatContactWithPresence(contact, presence: .available, idleSince: nil, conversation: nil)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "contact")
        #expect(json["jid"] == "alice@example.com")
        #expect(json["presence"] == "available")
        #expect(json["name"] == "Alice")
        #expect(json["local_alias"] == "Ali")
        #expect(json["groups"] == "Friends")
    }

    @Test func `contact nil presence shows offline`() throws {
        let jid = try #require(BareJID.parse("bob@example.com"))
        let contact = Contact(
            id: UUID(),
            accountID: UUID(),
            jid: jid,
            subscription: .to,
            groups: [],
            isBlocked: false,
            createdAt: Date()
        )
        let output = formatter.formatContactWithPresence(contact, presence: nil, idleSince: nil, conversation: nil)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["presence"] == "offline")
    }

    // MARK: - formatGroupHeader

    @Test func `group header is valid JSON`() throws {
        let group = try ContactGroup(id: "friends", name: "Friends", contacts: [
            Contact(
                id: UUID(),
                accountID: UUID(),
                jid: #require(BareJID.parse("a@example.com")),
                subscription: .both,
                groups: [],
                isBlocked: false,
                createdAt: Date()
            ),
            Contact(
                id: UUID(),
                accountID: UUID(),
                jid: #require(BareJID.parse("b@example.com")),
                subscription: .both,
                groups: [],
                isBlocked: false,
                createdAt: Date()
            ),
            Contact(
                id: UUID(),
                accountID: UUID(),
                jid: #require(BareJID.parse("c@example.com")),
                subscription: .both,
                groups: [],
                isBlocked: false,
                createdAt: Date()
            )
        ])
        let output = formatter.formatGroupHeader(group)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "group_header")
        #expect(json["name"] == "Friends")
        #expect(json["count"] == "3")
    }

    // MARK: - formatServerInfo

    @Test func `server info lists each kind of contact address under its own key`() throws {
        let info = ServerInfo(contactAddresses: ContactAddressType.allCases.map { ContactAddress(type: $0, address: "mailto:\($0.displayName.lowercased())@example.com") }
            + [ContactAddress(type: .admin, address: "xmpp:admin@example.com")])
        let output = formatter.formatServerInfo(info)
        expectSnakeCaseKeys(output)
        let json = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: String])
        #expect(json == [
            "type": "server_info",
            "admin_addresses": "mailto:admin@example.com,xmpp:admin@example.com",
            "abuse_addresses": "mailto:abuse@example.com",
            "feedback_addresses": "mailto:feedback@example.com",
            "support_addresses": "mailto:support@example.com",
            "security_addresses": "mailto:security@example.com",
            "sales_addresses": "mailto:sales@example.com"
        ])
    }

    // MARK: - formatEvent

    @Test func `event connected contains account field`() throws {
        let accountID = UUID()
        let jid = try #require(FullJID.parse("alice@example.com/res"))
        let output = try #require(formatter.formatEvent(.connected(jid), accountID: accountID))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "connected")
        #expect(json["account"] == accountID.uuidString)
    }

    @Test func `jingle transfer failed event keeps the raw reason token`() throws {
        let accountID = UUID()
        let event = XMPPEvent.jingleFileTransferFailed(sid: "sid-789", offerID: "offer", reason: .transportReject)
        let output = try #require(formatter.formatEvent(event, accountID: accountID))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "jingle_transfer_failed")
        #expect(json["offer_id"] == "offer")
        #expect(json["reason"] == "transport-reject")
        #expect(json["account"] == accountID.uuidString)
    }

    @Test func `iq event returns nil`() {
        let iq = XMPPIQ(type: .result)
        let output = formatter.formatEvent(.iqReceived(iq), accountID: UUID())
        #expect(output == nil)
    }

    @Test func `subscription request is valid JSON`() throws {
        let jid = try #require(BareJID.parse("alice@example.com"))
        let output = try #require(formatter.formatEvent(.presenceSubscriptionRequest(from: jid), accountID: UUID()))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "subscription_request")
        #expect(json["from"] == "alice@example.com")
    }

    @Test func `presence event returns nil`() {
        let presence = XMPPPresence()
        let output = formatter.formatEvent(.presenceReceived(presence), accountID: UUID())
        #expect(output == nil)
    }

    // MARK: - Notes

    @Test func `note carries its kind and text`() throws {
        let note = TimelineNote(conversationID: UUID(), timestamp: Date(timeIntervalSince1970: 1_772_280_000), kind: .encryptionEnabledByContact)
        let output = formatter.formatNote(note, contactName: "bob@example.com")
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "note")
        #expect(json["kind"] == "encryption_enabled_by_contact")
        #expect(json["text"] == "Encryption enabled because bob@example.com sent an encrypted message")
        #expect(json["timestamp"] == "2026-02-28T12:00:00Z")
        #expect(json["subject"] == nil)
    }

    @Test func `a plaintext request note carries who asked and why`() throws {
        let note = TimelineNote(
            conversationID: UUID(), timestamp: Date(timeIntervalSince1970: 1_772_280_000), kind: .plaintextRequested,
            subject: "carol", detail: "No OMEMO here"
        )
        let output = formatter.formatNote(note, contactName: "room@conference.example.com")
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["kind"] == "plaintext_requested")
        #expect(json["text"] == "carol asked for unencrypted messages (No OMEMO here)")
        #expect(json["subject"] == "carol")
        #expect(json["detail"] == "No OMEMO here")
    }

    @Test func `a failed incoming file note carries the file name and why`() throws {
        let note = TimelineNote(
            conversationID: UUID(), timestamp: Date(timeIntervalSince1970: 1_772_280_000), kind: .incomingFileFailed,
            fileName: "report.pdf", detail: "The transfer was canceled"
        )
        let output = formatter.formatNote(note, contactName: "bob@example.com")
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["kind"] == "incoming_file_failed")
        #expect(json["text"] == "report.pdf from bob@example.com did not arrive: The transfer was canceled")
        #expect(json["file_name"] == "report.pdf")
        #expect(json["detail"] == "The transfer was canceled")
    }

    @Test(arguments: LiveNoteFixture.allCases)
    func `live note carries its chat and account`(live: LiveNoteFixture) throws {
        let output = formatter.formatLiveNote(live.note, in: live.conversation, accountID: LiveNoteFixture.accountID)
        expectSnakeCaseKeys(output)
        #expect(try jsonRecords(output) == [live.json])
    }

    // MARK: - Search

    @Test func `search day carries the conversation, the day and the count`() throws {
        let jid = try #require(BareJID.parse("bob@example.com"))
        let output = formatter.formatSearchDay(jid: .bare(jid), day: Date(timeIntervalSince1970: 1_772_236_800), matchCount: 2)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json == ["type": "search_day", "jid": "bob@example.com", "day": "2026-02-28", "count": "2"])
    }

    // MARK: - Message Markers

    @Test func `message includes delivered`() throws {
        let message = ChatMessage(
            id: UUID(),
            conversationID: UUID(),
            fromJID: "bob@example.com",
            body: "Hi",
            timestamp: Date(),
            isOutgoing: true,
            isDelivered: true,
            isEdited: false,
            type: "chat"
        )
        let output = formatter.formatMessage(message)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["delivered"] == "true")
        #expect(json["read"] == nil)
    }

    @Test func `message includes read`() throws {
        let message = ChatMessage(
            id: UUID(),
            conversationID: UUID(),
            fromJID: "bob@example.com",
            body: "Hi",
            timestamp: Date(),
            isOutgoing: true,
            isDelivered: true,
            isDisplayed: true,
            isEdited: false,
            type: "chat"
        )
        let output = formatter.formatMessage(message)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["read"] == "true")
    }

    @Test func `message includes edited`() throws {
        let message = ChatMessage(
            id: UUID(),
            conversationID: UUID(),
            fromJID: "alice@example.com",
            body: "corrected",
            timestamp: Date(),
            isOutgoing: false,
            isDelivered: false,
            isEdited: true,
            type: "chat"
        )
        let output = formatter.formatMessage(message)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["edited"] == "true")
    }

    // MARK: - New Event Types

    @Test func `delivery receipt event is valid JSON`() throws {
        let jid = try #require(JID.parse("alice@example.com/res"))
        let output = try #require(formatter.formatEvent(.deliveryReceiptReceived(messageID: "msg-1", from: jid), accountID: UUID()))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "delivery_receipt")
        #expect(json["message_id"] == "msg-1")
        #expect(json["from"] == "alice@example.com")
    }

    @Test func `displayed marker event is a read marker in JSON`() throws {
        let jid = try #require(JID.parse("alice@example.com/res"))
        let output = try #require(formatter.formatEvent(.chatMarkerReceived(messageID: "msg-1", type: .displayed, from: jid), accountID: UUID()))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "read_marker")
        #expect(json["message_id"] == "msg-1")
        #expect(json["from"] == "alice@example.com")
        #expect(formatter.formatEvent(.chatMarkerReceived(messageID: "msg-1", type: .received, from: jid), accountID: UUID()) == nil)
    }

    // MARK: - Attachments

    @Test func `message with attachments includes attachment URLs`() throws {
        let message = ChatMessage(
            id: UUID(),
            conversationID: UUID(),
            fromJID: "alice@example.com",
            body: "Check this out",
            timestamp: Date(),
            isOutgoing: false,
            isDelivered: false,
            isEdited: false,
            type: "chat",
            attachments: [Attachment(id: UUID(), url: "https://example.com/photo.jpg", fileName: "photo.jpg")]
        )
        let output = formatter.formatMessage(message)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["attachments"] == "https://example.com/photo.jpg")
    }

    @Test func `message without attachments omits attachment key`() throws {
        let message = ChatMessage(
            id: UUID(),
            conversationID: UUID(),
            fromJID: "alice@example.com",
            body: "Just text",
            timestamp: Date(),
            isOutgoing: false,
            isDelivered: false,
            isEdited: false,
            type: "chat"
        )
        let output = formatter.formatMessage(message)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["attachments"] == nil)
    }

    // MARK: - Typing Indicator

    @Test func `typing indicator composing`() throws {
        let jid = try #require(BareJID.parse("alice@example.com"))
        let output = try #require(formatter.formatTypingIndicator(from: .bare(jid), state: .composing))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "typing")
        #expect(json["state"] == "composing")
    }

    @Test func `typing indicator paused`() throws {
        let jid = try #require(BareJID.parse("alice@example.com"))
        let output = try #require(formatter.formatTypingIndicator(from: .bare(jid), state: .paused))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["type"] == "typing")
        #expect(json["state"] == "paused")
    }

    @Test func `typing indicator names a room occupant`() throws {
        let occupant = try #require(JID.parse("chat@conference.example.com/alice"))
        let output = try #require(formatter.formatTypingIndicator(from: occupant, state: .composing))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["jid"] == "chat@conference.example.com")
        #expect(json["nickname"] == "alice")
    }

    // MARK: - formatRegistrationForm

    @Test func `format legacy registration form as JSON`() throws {
        let form = RegistrationFormInfo(from: RegistrationModule.RegistrationForm(
            formType: .legacy,
            instructions: "Please register",
            isRegistered: false,
            legacyFields: [
                RegistrationModule.LegacyField(name: "username"),
                RegistrationModule.LegacyField(name: "password", value: "secret"),
                RegistrationModule.LegacyField(name: "nick")
            ],
            redirectURL: "https://example.com/register"
        ))
        let output = formatter.formatRegistrationForm(form)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["type"] as? String == "registration_form")
        #expect(json["form_kind"] as? String == "legacy")
        #expect(json["is_registered"] as? String == "false")
        #expect(json["instructions"] as? String == "Please register")
        #expect(json["redirect_url"] as? String == "https://example.com/register")
        let fields = try #require(json["fields"] as? [[String: String]])
        #expect(fields == [
            ["name": "username", "value": ""],
            ["name": "password", "value": "********"],
            ["name": "nick", "value": ""]
        ])
    }

    @Test func `format data form registration as JSON`() throws {
        let form = RegistrationFormInfo(from: RegistrationModule.RegistrationForm(
            formType: .dataForm,
            instructions: nil,
            isRegistered: true,
            dataForm: DataForm(fields: [
                DataFormField(variable: "nick", type: "text-single", label: "Nickname", values: ["bob"])
            ])
        ))
        let output = formatter.formatRegistrationForm(form)
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["type"] as? String == "registration_form")
        #expect(json["form_kind"] as? String == "data_form")
        #expect(json["is_registered"] as? String == "true")
        let dataForm = try #require(json["form"] as? [String: Any])
        let fields = try #require(dataForm["fields"] as? [[String: Any]])
        #expect(fields.map { $0["var"] as? String } == ["nick"])
        #expect(fields.first?["values"] as? [String] == ["bob"])
    }

    /// Locks the structured envelope shape for `omemoRecipientsPartial` —
    /// it diverges from the file's flat-dict pattern intentionally so JSON
    /// consumers can read `dropped` as an array of `{jid, device_id}` objects.
    /// A regression that flattens the envelope or renames a field would
    /// silently break downstream consumers.
    @Test func `omemo_recipients_partial event emits structured dropped array`() throws {
        let conversation = try #require(BareJID.parse("alice@example.com"))
        let dropped: [DroppedOMEMORecipient] = [
            .init(jid: conversation, deviceID: 1234),
            .init(jid: conversation, deviceID: 5678)
        ]
        let accountID = UUID()
        let event = XMPPEvent.omemoRecipientsPartial(conversation: conversation, droppedDevices: dropped)
        let output = try #require(formatter.formatEvent(event, accountID: accountID))
        expectSnakeCaseKeys(output)
        let data = try #require(output.data(using: .utf8))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["type"] as? String == "omemo_recipients_partial")
        #expect(json["conversation"] as? String == "alice@example.com")
        #expect(json["account"] as? String == accountID.uuidString)
        #expect(json["dropped_count"] as? Int == 2)
        let droppedArray = try #require(json["dropped"] as? [[String: Any]])
        #expect(droppedArray.count == 2)
        #expect(droppedArray[0]["jid"] as? String == "alice@example.com")
        #expect(droppedArray[0]["device_id"] as? String == "1234")
        #expect(droppedArray[1]["device_id"] as? String == "5678")
    }
}
