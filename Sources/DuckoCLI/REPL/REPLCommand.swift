import Foundation

/// Recognizes the command keyword without interpreting its command-specific arguments.
struct REPLCommand {
    enum Kind: String, CaseIterable {
        case send
        case roster = "/roster"
        case status = "/status"
        case who = "/who"
        case add = "/add"
        case remove = "/remove"
        case group = "/group"
        case groupAdd = "/group-add"
        case groupRemove = "/group-remove"
        case rename = "/rename"
        case history = "/history"
        case profile = "/profile"
        case reply = "/reply"
        case react = "/react"
        case retract = "/retract"
        case edit = "/edit"
        case search = "/search"
        case searchAll = "/searchall"
        case approve = "/approve"
        case deny = "/deny"
        case shareStatus = "/share-status"
        case askToSee = "/ask-to-see"
        case block = "/block"
        case unblock = "/unblock"
        case blocklist = "/blocklist"
        case directedPresence = "/directed-presence"
        case unregisterAccount = "/unregister-account"
        case checkRegistration = "/check-registration"
        case submitRegistration = "/submit-registration"
        case changePassword = "/change-password"
        case join = "/join"
        case leave = "/leave"
        case rejoin = "/rejoin"
        case removeRoom = "/remove-room"
        case members = "/members"
        case topic = "/topic"
        case nick = "/nick"
        case destroy = "/destroy"
        case invite = "/invite"
        case voice = "/voice"
        case kick = "/kick"
        case pm = "/pm"
        case affiliations = "/affiliations"
        case affiliate = "/affiliate"
        case config = "/config"
        case moderate = "/moderate"
        case sendfile = "/sendfile"
        case senddirect = "/senddirect"
        case accept = "/accept"
        case decline = "/decline"
        case cancel = "/cancel"
        case retry = "/retry"
        case transfers = "/transfers"
        case savefile = "/savefile"
        case calls = "/calls"
        case declineCall = "/decline-call"
        case rooms = "/rooms"
        case avatar = "/avatar"
        case connectionInfo = "/connection-info"
        case encrypt = "/encrypt"
        case pin = "/pin"
        case mute = "/mute"
        case pins = "/pins"
        case omemoDevices = "/omemo-devices"
        case omemoTrust = "/omemo-trust"
        case omemoUntrust = "/omemo-untrust"
        case omemoVerify = "/omemo-verify"
        case omemoReset = "/omemo-reset"
        case omemoSetup = "/omemo-setup"
        case pref = "/pref"
        case help
        case quit

        var helpLines: [String] {
            switch self {
            case .send: ["  send <jid> <message>     Send a message; <jid> can be an xmpp: link"]
            case .roster: ["  /roster                  Show contacts with presence"]
            case .status: ["  /status [status] [msg]   Get or set presence"]
            case .who: ["  /who                     Show online contacts"]
            case .add: ["  /add <jid> [name]        Add contact to roster; <jid> can be an xmpp: link"]
            case .remove: ["  /remove <jid>            Remove contact from roster"]
            case .group: ["  /group <jid> [group]     Set a contact's group, or clear it"]
            case .groupAdd: ["  /group-add <jid> <group> Add a contact to a group, keeping their others"]
            case .groupRemove: ["  /group-remove <jid> <group>  Take a contact out of a group, keeping their others"]
            case .rename: ["  /rename <jid> [name]     Set a contact's name, or clear it"]
            case .history: ["  /history <jid> [limit]   Show message history"]
            case .profile: ["  /profile                 View own vCard profile"]
            case .reply: ["  /reply <jid> <message>   Reply to last incoming message; room/nick for a PM"]
            case .react: ["  /react <jid> <emoji>     Add or remove a reaction to last message; room/nick for a PM"]
            case .retract: ["  /retract <jid>           Retract last sent message; room/nick for a PM"]
            case .edit: ["  /edit <jid> <new-body>   Edit last sent message; room/nick for a PM"]
            case .search: ["  /search <jid> <query>    Search message history"]
            case .searchAll: ["  /searchall <query>       Search all conversations"]
            case .approve: ["  /approve <jid>           Approve subscription request"]
            case .deny: ["  /deny <jid>              Deny subscription request"]
            case .shareStatus: ["  /share-status <jid>      Share your status with a contact"]
            case .askToSee: ["  /ask-to-see <jid>        Ask to see a contact's status"]
            case .block: ["  /block <jid>             Block a JID; a full JID blocks one device"]
            case .unblock: ["  /unblock <jid>           Unblock a JID as the block list shows it"]
            case .blocklist: ["  /blocklist               Show blocked addresses"]
            case .directedPresence: ["  /directed-presence <jid> Send directed presence to a JID"]
            case .unregisterAccount: ["  /unregister-account      Unregister account from server"]
            case .checkRegistration: ["  /check-registration [jid]  Show server registration form"]
            case .submitRegistration: ["  /submit-registration [jid] Submit registration to server/component"]
            case .changePassword: ["  /change-password         Change the account's password on the server"]
            case .join: ["  /join <room> [nick]      Join a MUC room; <room> can be an xmpp: link"]
            case .leave: ["  /leave [room]            Leave a MUC room"]
            case .rejoin: ["  /rejoin [room]           Rejoin a room you left"]
            case .removeRoom: ["  /remove-room <room> keep-history|delete-history  Remove a room from the list"]
            case .members: ["  /members [room]          Show room occupants"]
            case .topic: ["  /topic [[room] text]     Set room topic, or show the current room"]
            case .nick: ["  /nick <nickname>         Change nickname in current room"]
            case .destroy: ["  /destroy keep-history|delete-history [reason]  Destroy current room"]
            case .invite: ["  /invite <jid> [message]  Invite someone to the current room"]
            case .voice: ["  /voice grant|revoke <n>  Grant/revoke voice"]
            case .kick: ["  /kick <nick> [reason]    Kick occupant; quote names w/ spaces"]
            case .pm: ["  /pm <nick> <message>     PM an occupant; quote names w/ spaces"]
            case .affiliations: ["  /affiliations [member|admin|owner|banned]  List everyone with an affiliation in the room, or one list"]
            case .affiliate: ["  /affiliate <jid> owner|admin|member|banned|none [room]  Set someone's affiliation in a room"]
            case .config: ["  /config [submit-default] Show room config or accept defaults"]
            case .moderate: ["  /moderate [reason]       Moderate last message in room"]
            case .sendfile: ["  /sendfile [jid] <path>   Send a file"]
            case .senddirect: ["  /senddirect <jid> <path> Send a file directly to the contact's device"]
            case .accept: ["  /accept [id]             Accept incoming file transfer into Downloads"]
            case .decline: ["  /decline [id]            Decline incoming file transfer"]
            case .cancel: ["  /cancel [sid]            Cancel a direct file transfer"]
            case .retry: ["  /retry [jid|file]        Send a failed direct file transfer again"]
            case .transfers: ["  /transfers               List active transfers"]
            case .savefile: ["  /savefile <jid>          Save the last encrypted file from a chat to Downloads"]
            case .calls: ["  /calls                   List open calls"]
            case .declineCall: ["  /decline-call [id]       Decline an incoming call"]
            case .rooms: ["  /rooms [service]         Discover available rooms"]
            case .avatar: ["  /avatar [jid|remove]     View avatar info (own or contact's), or remove your own"]
            case .connectionInfo: ["  /connection-info         Show TLS connection info"]
            case .encrypt: ["  /encrypt <jid> on|off    Toggle OMEMO encryption for a conversation"]
            case .pin: ["  /pin <jid> on|off|up|down  Pin or unpin a contact or room, or move a pin one place"]
            case .mute: ["  /mute <jid> on|off       Mute or unmute a contact or room"]
            case .pins: ["  /pins                    List pinned contacts and rooms in order"]
            case .omemoDevices: ["  /omemo-devices <jid>     List a contact's or your own OMEMO devices"]
            case .omemoTrust: ["  /omemo-trust <jid> [id]  Trust an OMEMO device this session showed, or all those a held send listed"]
            case .omemoUntrust: ["  /omemo-untrust <jid> <id>  Untrust a contact's OMEMO device"]
            case .omemoVerify: ["  /omemo-verify <jid> <id> <fingerprint>  Mark a device verified after comparing its fingerprint"]
            case .omemoReset: ["  /omemo-reset <jid> [id]  Reset OMEMO sessions with a contact's or your other devices"]
            case .omemoSetup: ["  /omemo-setup             Retry setting up this device's OMEMO encryption"]
            case .pref: ["  /pref chatstates on|off  Toggle chat state notifications", "  /pref markers on|off      Toggle displayed markers (read receipts)", "  /pref tofu on|off        Toggle Trust On First Use, which sends to new devices without asking"]
            case .help: ["  help                     Show this help"]
            case .quit: ["  quit                     Disconnect and exit"]
            }
        }

        fileprivate func accepts(hasArguments: Bool) -> Bool {
            switch self {
            case .send, .add, .remove, .group, .groupAdd, .groupRemove, .rename, .reply, .react, .retract, .edit, .search, .searchAll, .approve, .deny, .shareStatus, .askToSee, .block, .unblock, .directedPresence, .affiliate, .savefile, .encrypt, .pin, .mute, .omemoDevices, .omemoTrust, .omemoUntrust, .omemoVerify, .omemoReset, .pref: hasArguments
            case .roster, .who, .profile, .blocklist, .unregisterAccount, .changePassword, .transfers, .calls, .connectionInfo, .pins, .omemoSetup, .help, .quit: !hasArguments
            case .status, .history, .checkRegistration, .submitRegistration, .join, .leave, .rejoin, .removeRoom, .members, .topic, .nick, .destroy, .invite, .voice, .kick, .pm, .affiliations, .config, .moderate, .sendfile, .senddirect, .accept, .decline, .cancel, .retry, .declineCall, .rooms, .avatar: true
            }
        }
    }

    let kind: Kind?
    let input: String
    /// Text after the first literal space, including any remaining whitespace and quotes.
    let arguments: String

    init(_ line: String) {
        let input = line.trimmingCharacters(in: .whitespaces)
        self.input = input
        let separator = input.firstIndex(of: " ")
        let keyword = separator.map { String(input[..<$0]) } ?? input
        self.arguments = separator.map { String(input[input.index(after: $0)...]) } ?? ""
        let candidate = keyword == "exit" ? Kind.quit : Kind(rawValue: keyword)
        self.kind = candidate.flatMap { $0.accepts(hasArguments: separator != nil) ? $0 : nil }
    }

    static var help: String {
        (["Commands:"] + Kind.allCases.flatMap(\.helpLines)).joined(separator: "\n")
    }
}

enum RoomSelectionChange: Equatable {
    case unchanged
    case select(String)
    /// The user left the room, or destroyed it and kept its history. The room stops being the current one.
    case left(String)
    /// The user removed the room from the list, or destroyed it and deleted its history. The room stops being the
    /// current one.
    case removed(String)

    /// The change after `/destroy`. With the history kept, the room counts as left, so a bare `/rejoin` still finds it and
    /// says that it was destroyed. Deleting the history also deletes what tells that.
    static func destroyed(_ room: String, includeHistory: Bool) -> RoomSelectionChange {
        includeHistory ? .removed(room) : .left(room)
    }

    func applying(to currentRoom: String?) -> String? {
        switch self {
        case .unchanged: currentRoom
        case let .select(room): room
        case let .left(room), let .removed(room): currentRoom == room ? nil : currentRoom
        }
    }
}
