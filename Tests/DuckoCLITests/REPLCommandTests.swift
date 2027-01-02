import DuckoCore
import Testing
@testable import DuckoCLI

struct REPLCommandTests {
    @Test(arguments: ["quit", "exit", "  exit\t", "\thelp  "])
    func `control words retain whitespace and alias behavior`(input: String) {
        let expected: REPLCommand.Kind = input.contains("help") ? .help : .quit
        #expect(REPLCommand(input).kind == expected)
    }

    @Test(arguments: [
        "", "send", "/send a hi", "Send a hi", "/add", "/reply", "/react", "/remove", "/group", "/group-add", "/group-remove", "/rename", "/approve", "/deny", "/share-status", "/ask-to-see", "/block", "/unblock", "/edit", "/retract", "/search", "/searchall", "/encrypt", "/pin", "/mute", "/omemo-devices", "/omemo-trust", "/omemo-untrust", "/omemo-verify", "/omemo-reset", "/pref", "/directed-presence", "/savefile", "/affiliate",
        "/roster extra", "/who extra", "/profile extra", "/blocklist extra", "/transfers extra", "/calls extra", "/connection-info extra", "/omemo-setup extra", "/pins extra", "/unregister-account extra", "/change-password extra", "help extra", "quit extra", "exit extra",
        "/joiner room", "/join\troom", "send\ta hi", "/pm\nAlice hi", "/unknown"
    ])
    func `unrecognized forms stay unknown`(input: String) {
        #expect(REPLCommand(input).kind == nil)
    }

    @Test(arguments: [
        ("send alice@example.com hello", REPLCommand.Kind.send),
        ("/add alice@example.com", .add), ("/remove alice@example.com", .remove),
        ("/group alice@example.com Close Friends", .group), ("/group alice@example.com", .group),
        ("/group-add alice@example.com Close Friends", .groupAdd), ("/group-remove alice@example.com Close Friends", .groupRemove),
        ("/rename alice@example.com Alice Smith", .rename), ("/rename alice@example.com", .rename),
        ("/reply alice@example.com hi", .reply), ("/react alice@example.com 👍", .react), ("/retract alice@example.com", .retract),
        ("/edit alice@example.com revised", .edit), ("/search alice@example.com query", .search), ("/searchall two words", .searchAll),
        ("/approve alice@example.com", .approve), ("/deny alice@example.com", .deny), ("/share-status alice@example.com", .shareStatus),
        ("/ask-to-see alice@example.com", .askToSee),
        ("/block alice@example.com/laptop", .block), ("/unblock alice@example.com", .unblock), ("/blocklist", .blocklist),
        ("/directed-presence alice@example.com", .directedPresence), ("/affiliate alice@example.com banned", .affiliate), ("/savefile alice@example.com", .savefile),
        ("/encrypt alice@example.com on", .encrypt), ("/pin alice@example.com up", .pin), ("/mute alice@example.com on", .mute), ("/pins", .pins), ("/omemo-devices alice@example.com", .omemoDevices),
        ("/omemo-trust alice@example.com 7", .omemoTrust), ("/omemo-untrust alice@example.com 7", .omemoUntrust), ("/omemo-verify alice@example.com 7 d9f71a68 33945da8", .omemoVerify),
        ("/omemo-reset alice@example.com 7", .omemoReset), ("/pref chatstates off", .pref)
    ])
    func `argument requiring commands retain their grammar`(input: String, expected: REPLCommand.Kind) {
        #expect(REPLCommand(input).kind == expected)
    }

    @Test(arguments: [
        REPLCommand.Kind.status, .history, .checkRegistration, .submitRegistration, .join, .leave, .rejoin, .removeRoom, .members, .topic,
        .nick, .destroy, .invite, .voice, .kick, .pm, .affiliations, .config, .moderate, .sendfile, .senddirect, .accept, .decline,
        .cancel, .retry, .declineCall, .rooms, .avatar
    ])
    func `optional arguments and operation usage errors remain recognized`(kind: REPLCommand.Kind) {
        #expect(REPLCommand(kind.rawValue).kind == kind)
        #expect(REPLCommand(kind.rawValue + " arbitrary argument").kind == kind)
    }

    @Test
    func `quoted arguments remain intact for the nickname parser`() throws {
        let input = #"/pm   "Alice \"Ace\" Smith" hello  there"#
        let command = REPLCommand(input)
        #expect(command.kind == .pm)
        #expect(command.input == input)
        #expect(command.arguments == #"  "Alice \"Ace\" Smith" hello  there"#)
        let parsed = try parseNicknameArgument(command.arguments)
        #expect(parsed.nickname == #"Alice "Ace" Smith"#)
        #expect(parsed.trailingArgument == "hello  there")
    }

    @Test(arguments: [#"/pm "Alice"trailing hi"#, #"/pm "unterminated"#, #"/kick "bad\escape""#])
    func `argument errors are still the specialized parser's responsibility`(input: String) {
        let command = REPLCommand(input)
        #expect(command.kind != nil)
        #expect(throws: CLIError.self) { _ = try parseNicknameArgument(command.arguments) }
    }

    @Test
    func `help preserves text and order and documents every command`() {
        #expect(REPLCommand.help == expectedREPLHelp)
        for kind in REPLCommand.Kind.allCases {
            #expect(kind.helpLines.allSatisfy { $0.hasPrefix("  " + kind.rawValue + " ") })
        }
    }

    @Test(arguments: [String?.none, "first@rooms.example.com"])
    func `room changes distinguish retaining clearing and selecting`(current: String?) {
        #expect(RoomSelectionChange.unchanged.applying(to: current) == current)
        #expect(RoomSelectionChange.select("second@rooms.example.com").applying(to: current) == "second@rooms.example.com")
        #expect(RoomSelectionChange.left("second@rooms.example.com").applying(to: current) == current)
        #expect(RoomSelectionChange.left("first@rooms.example.com").applying(to: current) == nil)
        #expect(RoomSelectionChange.removed("second@rooms.example.com").applying(to: current) == current)
        #expect(RoomSelectionChange.removed("first@rooms.example.com").applying(to: current) == nil)
    }

    @Test
    func `a bare rejoin targets the current room, else the room the last leave left, never a removed one`() {
        let left = REPLRooms(current: nil, lastLeft: nil).applying(.left("a@rooms.example.com"))
        #expect(left.rejoinTarget("") == "a@rooms.example.com")
        #expect(left.rejoinTarget("c@rooms.example.com") == "c@rooms.example.com")
        #expect(left.applying(.select("b@rooms.example.com")).rejoinTarget("") == "b@rooms.example.com")

        #expect(left.applying(.removed("b@rooms.example.com")).rejoinTarget("") == "a@rooms.example.com")
        #expect(left.applying(.removed("a@rooms.example.com")).rejoinTarget("") == nil)
        #expect(REPLRooms(current: nil, lastLeft: nil).rejoinTarget("") == nil)
    }

    struct RemoveRoomCase: Sendable, CustomTestStringConvertible {
        let arguments: String
        let room: String?
        let includeHistory: Bool?

        var testDescription: String {
            "\"\(arguments)\""
        }
    }

    @Test(arguments: [
        RemoveRoomCase(arguments: "r@rooms.example.com keep-history", room: "r@rooms.example.com", includeHistory: false),
        RemoveRoomCase(arguments: "r@rooms.example.com delete-history", room: "r@rooms.example.com", includeHistory: true),
        RemoveRoomCase(arguments: "r@rooms.example.com", room: nil, includeHistory: nil),
        RemoveRoomCase(arguments: "r@rooms.example.com forget", room: nil, includeHistory: nil),
        RemoveRoomCase(arguments: "keep-history", room: nil, includeHistory: nil),
        RemoveRoomCase(arguments: "", room: nil, includeHistory: nil)
    ])
    func `removing a room needs the room and a history choice`(removeCase: RemoveRoomCase) {
        let parsed = parseRemoveRoomArguments(removeCase.arguments)
        #expect(parsed?.room == removeCase.room)
        #expect(parsed?.includeHistory == removeCase.includeHistory)
    }

    struct DestroyRoomCase: Sendable, CustomTestStringConvertible {
        let arguments: String
        let includeHistory: Bool?
        let reason: String?

        var testDescription: String {
            "\"\(arguments)\""
        }
    }

    @Test(arguments: [
        DestroyRoomCase(arguments: "keep-history", includeHistory: false, reason: nil),
        DestroyRoomCase(arguments: "delete-history", includeHistory: true, reason: nil),
        DestroyRoomCase(arguments: "keep-history   We moved  to the other room ", includeHistory: false, reason: "We moved  to the other room"),
        DestroyRoomCase(arguments: "delete-history keep-history", includeHistory: true, reason: "keep-history"),
        DestroyRoomCase(arguments: "We moved", includeHistory: nil, reason: nil),
        DestroyRoomCase(arguments: "", includeHistory: nil, reason: nil)
    ])
    func `destroying a room needs a history choice first, and the rest is the reason`(destroyCase: DestroyRoomCase) {
        let parsed = parseDestroyRoomArguments(destroyCase.arguments)
        #expect(parsed?.includeHistory == destroyCase.includeHistory)
        #expect(parsed?.reason == destroyCase.reason)
    }

    struct AffiliateCase: Sendable, CustomTestStringConvertible {
        let arguments: String
        let jid: String?
        let affiliation: RoomAffiliation?
        let room: String?

        var testDescription: String {
            "\"\(arguments)\""
        }
    }

    @Test(arguments: [
        AffiliateCase(arguments: "bob@example.com member", jid: "bob@example.com", affiliation: .member, room: nil),
        AffiliateCase(arguments: "bob@example.com banned", jid: "bob@example.com", affiliation: .outcast, room: nil),
        AffiliateCase(arguments: "bob@example.com outcast", jid: "bob@example.com", affiliation: .outcast, room: nil),
        AffiliateCase(arguments: "bob@example.com none r@rooms.example.com", jid: "bob@example.com", affiliation: RoomAffiliation.none, room: "r@rooms.example.com"),
        AffiliateCase(arguments: "bob@example.com remove", jid: "bob@example.com", affiliation: RoomAffiliation.none, room: nil),
        AffiliateCase(arguments: "Bob@Example.COM owner", jid: "bob@example.com", affiliation: .owner, room: nil),
        AffiliateCase(arguments: "bob@example.com", jid: nil, affiliation: nil, room: nil),
        AffiliateCase(arguments: "bob@example.com moderator", jid: nil, affiliation: nil, room: nil),
        AffiliateCase(arguments: "bob@example.com member r@rooms.example.com extra", jid: nil, affiliation: nil, room: nil)
    ])
    func `setting an affiliation needs an address and a known affiliation, banned means outcast and remove means none`(affiliateCase: AffiliateCase) throws {
        let parsed = try parseAffiliateArguments(affiliateCase.arguments)
        #expect(parsed?.jid == affiliateCase.jid)
        #expect(parsed?.affiliation == affiliateCase.affiliation)
        #expect(parsed?.room == affiliateCase.room)
    }

    @Test func `setting an affiliation for an address that is not a bare JID is an error`() {
        let error = #expect(throws: CLIError.self) { _ = try parseAffiliateArguments("bob@example.com/laptop member") }
        guard case let .invalidJID(jid) = error else {
            Issue.record("Expected invalidJID, got \(String(describing: error))")
            return
        }
        #expect(jid == "bob@example.com/laptop")
    }

    struct InviteCase: Sendable, CustomTestStringConvertible {
        let arguments: String
        let invitee: String?
        let message: String?

        var testDescription: String {
            "\"\(arguments)\""
        }
    }

    @Test(arguments: [
        InviteCase(arguments: "bob@example.com", invitee: "bob@example.com", message: nil),
        InviteCase(arguments: "Bob@Example.COM   Join us  at noon ", invitee: "bob@example.com", message: "Join us  at noon"),
        InviteCase(arguments: "bob@example.com  ", invitee: "bob@example.com", message: nil),
        InviteCase(arguments: "", invitee: nil, message: nil)
    ])
    func `inviting takes an address and the rest as the message`(inviteCase: InviteCase) throws {
        let parsed = try parseInviteArguments(inviteCase.arguments)
        #expect(parsed?.invitee.description == inviteCase.invitee)
        #expect(parsed?.message == inviteCase.message)
    }

    @Test(arguments: ["bob@example.com/laptop", "example.com", "@example.com"])
    func `inviting an address that is not a user's bare JID is an error`(address: String) {
        let error = #expect(throws: CLIError.self) { _ = try parseInviteArguments("\(address) Join us") }
        guard case let .invalidJID(jid) = error else {
            Issue.record("Expected invalidJID, got \(String(describing: error))")
            return
        }
        #expect(jid == address)
    }
}

private let expectedREPLHelp = """
Commands:
  send <jid> <message>     Send a message; <jid> can be an xmpp: link
  /roster                  Show contacts with presence
  /status [status] [msg]   Get or set presence
  /who                     Show online contacts
  /add <jid> [name]        Add contact to roster; <jid> can be an xmpp: link
  /remove <jid>            Remove contact from roster
  /group <jid> [group]     Set a contact's group, or clear it
  /group-add <jid> <group> Add a contact to a group, keeping their others
  /group-remove <jid> <group>  Take a contact out of a group, keeping their others
  /rename <jid> [name]     Set a contact's name, or clear it
  /history <jid> [limit]   Show message history
  /profile                 View own vCard profile
  /reply <jid> <message>   Reply to last incoming message; room/nick for a PM
  /react <jid> <emoji>     Add or remove a reaction to last message; room/nick for a PM
  /retract <jid>           Retract last sent message; room/nick for a PM
  /edit <jid> <new-body>   Edit last sent message; room/nick for a PM
  /search <jid> <query>    Search message history
  /searchall <query>       Search all conversations
  /approve <jid>           Approve subscription request
  /deny <jid>              Deny subscription request
  /share-status <jid>      Share your status with a contact
  /ask-to-see <jid>        Ask to see a contact's status
  /block <jid>             Block a JID; a full JID blocks one device
  /unblock <jid>           Unblock a JID as the block list shows it
  /blocklist               Show blocked addresses
  /directed-presence <jid> Send directed presence to a JID
  /unregister-account      Unregister account from server
  /check-registration [jid]  Show server registration form
  /submit-registration [jid] Submit registration to server/component
  /change-password         Change the account's password on the server
  /join <room> [nick]      Join a MUC room; <room> can be an xmpp: link
  /leave [room]            Leave a MUC room
  /rejoin [room]           Rejoin a room you left
  /remove-room <room> keep-history|delete-history  Remove a room from the list
  /members [room]          Show room occupants
  /topic [[room] text]     Set room topic, or show the current room
  /nick <nickname>         Change nickname in current room
  /destroy keep-history|delete-history [reason]  Destroy current room
  /invite <jid> [message]  Invite someone to the current room
  /voice grant|revoke <n>  Grant/revoke voice
  /kick <nick> [reason]    Kick occupant; quote names w/ spaces
  /pm <nick> <message>     PM an occupant; quote names w/ spaces
  /affiliations [member|admin|owner|banned]  List everyone with an affiliation in the room, or one list
  /affiliate <jid> owner|admin|member|banned|none [room]  Set someone's affiliation in a room
  /config [submit-default] Show room config or accept defaults
  /moderate [reason]       Moderate last message in room
  /sendfile [jid] <path>   Send a file
  /senddirect <jid> <path> Send a file directly to the contact's device
  /accept [id]             Accept incoming file transfer into Downloads
  /decline [id]            Decline incoming file transfer
  /cancel [sid]            Cancel a direct file transfer
  /retry [jid|file]        Send a failed direct file transfer again
  /transfers               List active transfers
  /savefile <jid>          Save the last encrypted file from a chat to Downloads
  /calls                   List open calls
  /decline-call [id]       Decline an incoming call
  /rooms [service]         Discover available rooms
  /avatar [jid|remove]     View avatar info (own or contact's), or remove your own
  /connection-info         Show TLS connection info
  /encrypt <jid> on|off    Toggle OMEMO encryption for a conversation
  /pin <jid> on|off|up|down  Pin or unpin a contact or room, or move a pin one place
  /mute <jid> on|off       Mute or unmute a contact or room
  /pins                    List pinned contacts and rooms in order
  /omemo-devices <jid>     List a contact's or your own OMEMO devices
  /omemo-trust <jid> [id]  Trust an OMEMO device this session showed, or all those a held send listed
  /omemo-untrust <jid> <id>  Untrust a contact's OMEMO device
  /omemo-verify <jid> <id> <fingerprint>  Mark a device verified after comparing its fingerprint
  /omemo-reset <jid> [id]  Reset OMEMO sessions with a contact's or your other devices
  /omemo-setup             Retry setting up this device's OMEMO encryption
  /pref chatstates on|off  Toggle chat state notifications
  /pref markers on|off      Toggle displayed markers (read receipts)
  /pref tofu on|off        Toggle Trust On First Use, which sends to new devices without asking
  help                     Show this help
  quit                     Disconnect and exit
"""
