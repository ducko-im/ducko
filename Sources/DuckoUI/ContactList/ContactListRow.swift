import DuckoCore
import Foundation

/// A section of the contact list: a roster group, or one of the two sections the list adds. A roster group named like
/// either added section stays a section of its own.
enum ContactListSection: Hashable {
    case group(String)
    case pinned
    case rooms
}

/// Data for one group header row, including the `section` its toggle expands or collapses.
struct ContactListSectionHeader {
    let section: ContactListSection
    let title: String
    let online: Int
    let total: Int
    let showCount: Bool
    let isExpanded: Bool
}

/// One row the AppKit contact list renders, in body order: the Pinned header and pinned rows when anything is pinned,
/// a header per group, that group's contacts when expanded, then the Rooms header and rooms when present and expanded.
enum ContactListRow {
    case header(ContactListSectionHeader)
    /// `conversationID` is the direct chat that holds the pin of a contact in the Pinned section, and nil elsewhere.
    case contact(section: ContactListSection, contact: Contact, conversationID: UUID?)
    case room(section: ContactListSection, room: Conversation)

    /// Section-qualified, account-qualified identity for the ordered row diff
    /// and the resize `LayoutKey`. The section prefix keeps a multi-group
    /// contact's repeated rows distinct; the account suffix keeps a same-JID
    /// peer on two accounts distinct. Independent of the visible
    /// `contact-row-*` accessibility identifier, which only account-qualifies
    /// when the JID is actually duplicated.
    ///
    /// Every kind is tagged (`h`/`c`/`r`) and length-prefixed rather than
    /// delimiter-joined: a roster group name and a JID localpart are both
    /// server-controlled and may contain any delimiter character (`|` is valid
    /// in a JID localpart), so a plain join could let a hostile server forge a
    /// collision — between two contacts, or between a group header and an
    /// encoded contact/room id. The kind tag plus length-prefixing makes every
    /// row id unambiguous across kinds, and the section tag keeps a group named
    /// like an added section apart from it.
    var id: String {
        switch self {
        case let .header(header):
            return Self.qualifiedID("h", Self.sectionComponent(header.section))
        case let .contact(section, contact, _):
            return Self.qualifiedID("c", Self.sectionComponent(section), contact.jid.description, contact.accountID.uuidString)
        case let .room(section, room):
            return Self.qualifiedID("r", Self.sectionComponent(section), room.jid.description, room.accountID?.uuidString ?? "-")
        }
    }

    private static func sectionComponent(_ section: ContactListSection) -> String {
        switch section {
        case let .group(name): "g\(name)"
        case .pinned: "p"
        case .rooms: "r"
        }
    }

    /// Joins identity components length-prefixed (`<utf8-count>:<component>`) so
    /// an embedded delimiter in any single component can't shift the boundary
    /// and collide with a different split of the same characters.
    private static func qualifiedID(_ components: String...) -> String {
        components.map { "\($0.utf8.count):\($0)" }.joined()
    }

    /// The section the row belongs to: the one a header heads, or the one a contact or room row is shown in.
    var section: ContactListSection {
        switch self {
        case let .header(header): header.section
        case let .contact(section, _, _): section
        case let .room(section, _): section
        }
    }

    /// The contact or room a row shows, whatever its section, so a row that changes section can move there. `nil` for
    /// headers.
    var moveIdentity: String? {
        switch self {
        case .header:
            nil
        case let .contact(_, contact, _):
            Self.qualifiedID("c", contact.jid.description, contact.accountID.uuidString)
        case let .room(_, room):
            Self.qualifiedID("r", room.jid.description, room.accountID?.uuidString ?? "-")
        }
    }

    /// Selection/open identity, independent of which section row was clicked so
    /// double-click and Return open the same chat regardless of section. `nil`
    /// for headers, which are non-selectable.
    var selectionKey: ConversationKey? {
        switch self {
        case .header:
            return nil
        case let .contact(_, contact, _):
            return ConversationKey(accountID: contact.accountID, jid: contact.jid.description)
        case let .room(_, room):
            return ConversationKey(accountID: room.accountID, jid: room.jid.description)
        }
    }

    /// The string keyboard type-select matches against — the same text the row
    /// renders, never the account-label suffix, so typing a letter jumps to
    /// what the user sees for a renamed contact. `nil` for headers.
    var typeSelectString: String? {
        switch self {
        case .header:
            return nil
        case let .contact(_, contact, _):
            return contact.displayName
        case let .room(_, room):
            return room.displayTitle
        }
    }

    /// The conversation that holds the pin of a row in the Pinned section, which the row's drag and its Move Up and
    /// Move Down reorder. `nil` for every other row.
    var pinnedConversationID: UUID? {
        switch self {
        case .header, .contact(.group, _, _), .contact(.rooms, _, _), .room(.group, _), .room(.rooms, _):
            nil
        case let .contact(.pinned, _, conversationID):
            conversationID
        case let .room(.pinned, room):
            room.id
        }
    }

    var isSelectable: Bool {
        selectionKey != nil
    }
}

/// One entry of the Pinned section: a contact with the direct chat that holds its pin, or a room.
enum ContactListPinnedItem {
    case contact(Contact, conversationID: UUID)
    case room(Conversation)
}

/// Pure builder for the ordered `[ContactListRow]` the table renders, in the
/// body order `ContactListRow` describes. Row construction and height
/// measurement share this one ordering.
enum ContactListRowBuilder {
    /// `pinned` is already in the order the user gave it.
    static func rows(
        pinned: [ContactListPinnedItem],
        groups: [ContactGroup],
        rooms: [Conversation],
        isExpanded: (ContactListSection) -> Bool,
        counts: (ContactGroup) -> (online: Int, total: Int)
    ) -> [ContactListRow] {
        var rows: [ContactListRow] = []
        if !pinned.isEmpty {
            rows.append(.header(ContactListSectionHeader(
                section: .pinned,
                title: "Pinned",
                online: 0,
                total: 0,
                showCount: false,
                isExpanded: isExpanded(.pinned)
            )))
            if isExpanded(.pinned) {
                rows.append(contentsOf: pinned.map { item in
                    switch item {
                    case let .contact(contact, conversationID): .contact(section: .pinned, contact: contact, conversationID: conversationID)
                    case let .room(room): .room(section: .pinned, room: room)
                    }
                })
            }
        }
        for group in groups {
            let section = ContactListSection.group(group.name)
            let groupCounts = counts(group)
            rows.append(.header(ContactListSectionHeader(
                section: section,
                title: group.name,
                online: groupCounts.online,
                total: groupCounts.total,
                showCount: true,
                isExpanded: isExpanded(section)
            )))
            if isExpanded(section) {
                rows.append(contentsOf: group.contacts.map { .contact(section: section, contact: $0, conversationID: nil) })
            }
        }
        if !rooms.isEmpty {
            rows.append(.header(ContactListSectionHeader(
                section: .rooms,
                title: "Rooms",
                online: 0,
                total: 0,
                showCount: false,
                isExpanded: isExpanded(.rooms)
            )))
            if isExpanded(.rooms) {
                rows.append(contentsOf: rooms.map { .room(section: .rooms, room: $0) })
            }
        }
        return rows
    }
}
