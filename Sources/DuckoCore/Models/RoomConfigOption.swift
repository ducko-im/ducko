/// A room configuration field Ducko shows under its own label (XEP-0045 §16.5.3), keyed by the field's `var`.
public enum RoomConfigOption: Sendable, Hashable {
    case roomname
    case roomdesc
    case lang
    case publicroom
    case persistentroom
    case membersonly
    case passwordprotectedroom
    case roomsecret
    case maxhistoryfetch
    /// Prosody's history count for new arrivals, which it sends in place of `maxhistoryfetch`.
    case defaulthistorymessages
    case whois
    case allowpm
    case changesubject
    case allowinvites
    case moderatedroom
    case roomowners
    case roomadmins

    public init?(variable: String) {
        switch variable {
        case "muc#roomconfig_roomname": self = .roomname
        case "muc#roomconfig_roomdesc": self = .roomdesc
        case "muc#roomconfig_lang": self = .lang
        case "muc#roomconfig_publicroom": self = .publicroom
        case "muc#roomconfig_persistentroom": self = .persistentroom
        case "muc#roomconfig_membersonly": self = .membersonly
        case "muc#roomconfig_passwordprotectedroom": self = .passwordprotectedroom
        case "muc#roomconfig_roomsecret": self = .roomsecret
        case "muc#maxhistoryfetch": self = .maxhistoryfetch
        case "muc#roomconfig_defaulthistorymessages": self = .defaulthistorymessages
        case "muc#roomconfig_whois": self = .whois
        case "muc#roomconfig_allowpm": self = .allowpm
        case "muc#roomconfig_changesubject": self = .changesubject
        case "muc#roomconfig_allowinvites": self = .allowinvites
        case "muc#roomconfig_moderatedroom": self = .moderatedroom
        case "muc#roomconfig_roomowners": self = .roomowners
        case "muc#roomconfig_roomadmins": self = .roomadmins
        default: return nil
        }
    }

    public var label: String {
        switch self {
        case .roomname: "Name"
        case .roomdesc: "Description"
        case .lang: "Language"
        case .publicroom: "Show in room directory"
        case .persistentroom: "Keep room when everyone leaves"
        case .membersonly: "Who can join"
        case .passwordprotectedroom: "Require a password"
        case .roomsecret: "Password"
        case .maxhistoryfetch, .defaulthistorymessages: "New arrivals see"
        case .whois: "Who sees members' addresses"
        case .allowpm: "Private messages from"
        case .changesubject: "Anyone can change the topic"
        case .allowinvites: "Anyone can invite others"
        case .moderatedroom: "Only people with voice can write"
        case .roomowners: "Owners"
        case .roomadmins: "Admins"
        }
    }

    /// Whether the field lists the room's owners or admins, which the editor manages as roles instead.
    public var isMembersList: Bool {
        switch self {
        case .roomowners, .roomadmins:
            true
        case .roomname, .roomdesc, .lang, .publicroom, .persistentroom, .membersonly, .passwordprotectedroom, .roomsecret,
             .maxhistoryfetch, .defaulthistorymessages, .whois, .allowpm, .changesubject, .allowinvites, .moderatedroom:
            false
        }
    }

    /// The plain label for one of the field's standard option values, or nil to show the server's own label.
    public func optionLabel(for value: String) -> String? {
        switch self {
        case .whois:
            switch value {
            case "moderators": "Moderators"
            case "anyone": "Everyone"
            default: nil
            }
        case .allowpm:
            switch value {
            case "anyone": "Everyone"
            case "participants": "Participants"
            case "moderators": "Moderators"
            case "none": "No one"
            default: nil
            }
        case .roomname, .roomdesc, .lang, .publicroom, .persistentroom, .membersonly, .passwordprotectedroom, .roomsecret,
             .maxhistoryfetch, .defaulthistorymessages, .changesubject, .allowinvites, .moderatedroom, .roomowners, .roomadmins:
            nil
        }
    }
}

public extension RoomConfigField {
    var option: RoomConfigOption? {
        variable.flatMap(RoomConfigOption.init(variable:))
    }

    /// Whether a boolean field is on: its value is "1" or "true", and anything else, no value included, is off
    /// (XEP-0004 §3.3).
    var isOn: Bool {
        values.first.map { $0 == "1" || $0 == "true" } ?? false
    }
}

public extension DataFormInfo {
    /// The form whose required fields gate the room editor's Save. It leaves out the owner and admin lists, which the
    /// editor never shows, and the password whenever the room already requires one, since the server may withhold it.
    var roomEditorValidationForm: DataFormInfo {
        roomEditorForm(droppingSecret: isPasswordProtected)
    }

    /// The form the room editor submits. It leaves out the owner and admin lists, and the password when the user left
    /// it untouched, so a secret the server withholds is never sent back empty.
    func roomEditorSubmission(untouchedSecret: Bool) -> DataFormInfo {
        roomEditorForm(droppingSecret: untouchedSecret)
    }

    /// The field the user can edit for `option`, leaving out hidden and fixed fields.
    func field(_ option: RoomConfigOption) -> RoomConfigField? {
        fields.first { $0.option == option && $0.isUserEditable }
    }

    /// Whether the room requires a password the server did not send back, so the password field holds none.
    var isRoomSecretWithheld: Bool {
        isPasswordProtected && field(.roomsecret).map { $0.values.allSatisfy(\.isEmpty) } == true
    }

    /// Whether the user can remove a password the server withheld. A password the form requires can't be left empty,
    /// and without an editable requirement field the room would still ask for one.
    var canRemoveRoomSecret: Bool {
        isRoomSecretWithheld && field(.roomsecret)?.isRequired == false && field(.passwordprotectedroom) != nil
    }

    /// Sets the room's password, and turns the password requirement on for a password and off for none, so
    /// `setRoomSecret("")` removes the password.
    mutating func setRoomSecret(_ secret: String) {
        setValue(secret, of: .roomsecret)
        setValue(secret.isEmpty ? "0" : "1", of: .passwordprotectedroom)
    }

    /// Whether the room requires a password, read from the requirement field even when the user can't edit it, since a
    /// hidden requirement still means the server withheld an existing password.
    private var isPasswordProtected: Bool {
        fields.first { $0.option == .passwordprotectedroom }?.isOn ?? false
    }

    private mutating func setValue(_ value: String, of option: RoomConfigOption) {
        if let index = fields.firstIndex(where: { $0.option == option && $0.isUserEditable }) {
            fields[index].values = [value]
        }
    }

    private func roomEditorForm(droppingSecret: Bool) -> DataFormInfo {
        DataFormInfo(
            title: title,
            instructions: instructions,
            fields: fields.filter { $0.option?.isMembersList != true && !(droppingSecret && $0.option == .roomsecret) }
        )
    }
}
