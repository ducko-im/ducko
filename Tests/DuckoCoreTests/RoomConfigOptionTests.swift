import Testing
@testable import DuckoCore

struct RoomConfigOptionTests {
    struct LabelCase: Sendable, CustomTestStringConvertible {
        let variable: String
        let label: String

        var testDescription: String {
            variable
        }
    }

    @Test(arguments: [
        LabelCase(variable: "muc#roomconfig_roomname", label: "Name"),
        LabelCase(variable: "muc#roomconfig_roomdesc", label: "Description"),
        LabelCase(variable: "muc#roomconfig_lang", label: "Language"),
        LabelCase(variable: "muc#roomconfig_publicroom", label: "Show in room directory"),
        LabelCase(variable: "muc#roomconfig_persistentroom", label: "Keep room when everyone leaves"),
        LabelCase(variable: "muc#roomconfig_membersonly", label: "Who can join"),
        LabelCase(variable: "muc#roomconfig_passwordprotectedroom", label: "Require a password"),
        LabelCase(variable: "muc#roomconfig_roomsecret", label: "Password"),
        LabelCase(variable: "muc#maxhistoryfetch", label: "New arrivals see"),
        LabelCase(variable: "muc#roomconfig_defaulthistorymessages", label: "New arrivals see"),
        LabelCase(variable: "muc#roomconfig_whois", label: "Who sees members' addresses"),
        LabelCase(variable: "muc#roomconfig_allowpm", label: "Private messages from"),
        LabelCase(variable: "muc#roomconfig_changesubject", label: "Anyone can change the topic"),
        LabelCase(variable: "muc#roomconfig_allowinvites", label: "Anyone can invite others"),
        LabelCase(variable: "muc#roomconfig_moderatedroom", label: "Only people with voice can write"),
        LabelCase(variable: "muc#roomconfig_roomowners", label: "Owners"),
        LabelCase(variable: "muc#roomconfig_roomadmins", label: "Admins")
    ])
    func `each known var maps to its plain label`(_ labelCase: LabelCase) throws {
        let option = try #require(RoomConfigOption(variable: labelCase.variable))
        #expect(option.label == labelCase.label)
    }

    @Test(arguments: [
        "muc#roomconfig_maxhistoryfetch",
        "muc#roomconfig_historylength",
        "{http://prosody.im/protocol/muc}roomconfig_allowmemberinvites",
        "muc#roomconfig_maxusers",
        "roomname",
        "FORM_TYPE"
    ])
    func `an unknown var maps to no option`(_ variable: String) {
        #expect(RoomConfigOption(variable: variable) == nil)
    }

    @Test
    func `a field's option follows its var`() {
        #expect(RoomConfigField(variable: nil, type: "fixed").option == nil)
        #expect(RoomConfigField(variable: "muc#roomconfig_whois").option == .whois)
    }

    @Test
    func `only the owner and admin lists are members lists`() {
        let membersLists = ["muc#roomconfig_roomowners", "muc#roomconfig_roomadmins", "muc#roomconfig_roomname", "muc#roomconfig_roomsecret"]
            .compactMap(RoomConfigOption.init(variable:))
            .filter(\.isMembersList)
        #expect(membersLists == [.roomowners, .roomadmins])
    }

    struct OptionLabelCase: Sendable, CustomTestStringConvertible {
        let option: RoomConfigOption
        let value: String
        let label: String?

        var testDescription: String {
            "\(option) \(value)"
        }
    }

    @Test(arguments: [
        OptionLabelCase(option: .whois, value: "moderators", label: "Moderators"),
        OptionLabelCase(option: .whois, value: "anyone", label: "Everyone"),
        OptionLabelCase(option: .allowpm, value: "anyone", label: "Everyone"),
        OptionLabelCase(option: .allowpm, value: "participants", label: "Participants"),
        OptionLabelCase(option: .allowpm, value: "moderators", label: "Moderators"),
        OptionLabelCase(option: .allowpm, value: "none", label: "No one"),
        // Values outside the standard options, such as Prosody's, keep the server's labels.
        OptionLabelCase(option: .allowpm, value: "visitor", label: nil),
        OptionLabelCase(option: .allowpm, value: "participant", label: nil),
        OptionLabelCase(option: .allowpm, value: "moderator", label: nil),
        OptionLabelCase(option: .allowpm, value: "affiliated", label: nil),
        OptionLabelCase(option: .whois, value: "participants", label: nil),
        OptionLabelCase(option: .maxhistoryfetch, value: "20", label: nil),
        OptionLabelCase(option: .lang, value: "en", label: nil)
    ])
    func `standard option values get plain labels and others fall back to the server's`(_ labelCase: OptionLabelCase) {
        #expect(labelCase.option.optionLabel(for: labelCase.value) == labelCase.label)
    }
}

struct RoomEditorProjectionTests {
    private static func form(secret: [String] = [], isProtected: Bool? = nil, extra: [RoomConfigField] = []) -> DataFormInfo {
        let protection = isProtected.map {
            RoomConfigField(variable: "muc#roomconfig_passwordprotectedroom", type: "boolean", values: [$0 ? "1" : "0"])
        }
        return DataFormInfo(
            title: "Room configuration",
            instructions: ["Configure the room."],
            fields: [
                RoomConfigField(variable: "FORM_TYPE", type: "hidden", values: ["http://jabber.org/protocol/muc#roomconfig"]),
                RoomConfigField(variable: "muc#roomconfig_roomname", type: "text-single", values: ["Lobby"]),
                RoomConfigField(variable: "muc#roomconfig_roomsecret", type: "text-private", isRequired: true, values: secret),
                RoomConfigField(variable: "muc#roomconfig_roomowners", type: "jid-multi", isRequired: true),
                RoomConfigField(variable: "muc#roomconfig_roomadmins", type: "jid-multi", values: ["bob@example.com"])
            ] + [protection].compactMap(\.self) + extra
        )
    }

    @Test
    func `the submission drops the members lists and an untouched secret and keeps FORM_TYPE and unknown fields`() {
        let unknown = RoomConfigField(variable: "muc#roomconfig_maxusers", type: "list-single", values: ["30"])
        let submission = Self.form(secret: ["s3cret"], isProtected: true, extra: [unknown]).roomEditorSubmission(untouchedSecret: true)

        #expect(submission.fields.compactMap(\.variable) == [
            "FORM_TYPE", "muc#roomconfig_roomname", "muc#roomconfig_passwordprotectedroom", "muc#roomconfig_maxusers"
        ])
        #expect(submission.fields.first { $0.variable == "muc#roomconfig_maxusers" }?.values == ["30"])
        #expect(submission.title == "Room configuration")
        #expect(submission.instructions == ["Configure the room."])
    }

    @Test
    func `the submission keeps a secret the user touched, even an empty one`() {
        let submission = Self.form(secret: []).roomEditorSubmission(untouchedSecret: false)

        #expect(submission.fields.compactMap(\.variable) == ["FORM_TYPE", "muc#roomconfig_roomname", "muc#roomconfig_roomsecret"])
    }

    @Test
    func `validation gates on a required unknown field and not on a required members list`() {
        let required = RoomConfigField(variable: "x-custom#topic", type: "text-single", isRequired: true)
        var form = Self.form(secret: ["s3cret"], extra: [required])
        #expect(!form.roomEditorValidationForm.hasRequiredValues)

        form.fields[form.fields.count - 1].values = ["Hello"]

        #expect(form.roomEditorValidationForm.hasRequiredValues)
        #expect(!form.hasRequiredValues)
    }

    @Test(arguments: [nil, false] as [Bool?])
    func `validation gates on an empty required secret while the room is not password-protected`(isProtected: Bool?) {
        #expect(!Self.form(isProtected: isProtected).roomEditorValidationForm.hasRequiredValues)
    }

    @Test
    func `validation does not gate on an empty required secret the server withholds`() {
        #expect(Self.form(isProtected: true).roomEditorValidationForm.hasRequiredValues)
    }
}

struct RoomSecretEditingTests {
    private static func form(secret: [String] = [], isProtected: Bool? = nil, isSecretRequired: Bool = false) -> DataFormInfo {
        let protection = isProtected.map {
            RoomConfigField(variable: "muc#roomconfig_passwordprotectedroom", type: "boolean", values: [$0 ? "1" : "0"])
        }
        return DataFormInfo(fields: [
            RoomConfigField(variable: "muc#roomconfig_roomsecret", type: "text-private", isRequired: isSecretRequired, values: secret)
        ] + [protection].compactMap(\.self))
    }

    @Test(arguments: [(["1"], true), (["true"], true), (["0"], false), (["false"], false), (["yes"], false), ([], false)])
    func `a boolean field is on only for 1 or true`(values: [String], isOn: Bool) {
        #expect(RoomConfigField(variable: "muc#roomconfig_publicroom", type: "boolean", values: values).isOn == isOn)
    }

    @Test
    func `the field for an option leaves out fields the user can't edit`() {
        let form = DataFormInfo(fields: [
            RoomConfigField(variable: "muc#roomconfig_passwordprotectedroom", type: "hidden", values: ["1"]),
            RoomConfigField(variable: "muc#roomconfig_roomname", type: "text-single", values: ["Lobby"])
        ])

        #expect(form.field(.passwordprotectedroom) == nil)
        #expect(form.field(.roomname)?.values == ["Lobby"])
        #expect(form.field(.roomsecret) == nil)
    }

    @Test
    func `setting a password turns the requirement on`() {
        var form = Self.form(isProtected: false)

        form.setRoomSecret("s3cret")

        #expect(form.field(.roomsecret)?.values == ["s3cret"])
        #expect(form.field(.passwordprotectedroom)?.isOn == true)
    }

    @Test
    func `replacing a password keeps the requirement on`() {
        var form = Self.form(secret: ["old"], isProtected: true)

        form.setRoomSecret("new")

        #expect(form.field(.roomsecret)?.values == ["new"])
        #expect(form.field(.passwordprotectedroom)?.isOn == true)
    }

    @Test
    func `removing a withheld password turns the requirement off and submits the empty password`() {
        var form = Self.form(isProtected: true)

        form.setRoomSecret("")

        #expect(form.field(.roomsecret)?.values == [""])
        #expect(form.field(.passwordprotectedroom)?.values == ["0"])
        #expect(!form.isRoomSecretWithheld)
        #expect(form.roomEditorValidationForm.hasRequiredValues)
        #expect(form.roomEditorSubmission(untouchedSecret: false).field(.roomsecret)?.values == [""])
    }

    @Test
    func `a password without a requirement field is still set`() {
        var form = Self.form()

        form.setRoomSecret("s3cret")

        #expect(form.fields.compactMap(\.option) == [.roomsecret])
        #expect(form.field(.roomsecret)?.values == ["s3cret"])
    }

    @Test(arguments: [
        ([], true as Bool?, true),
        ([""], true, true),
        (["s3cret"], true, false),
        ([], false, false),
        ([], nil, false)
    ])
    func `a password is withheld when the room requires one and the form holds none`(secret: [String], isProtected: Bool?, isWithheld: Bool) {
        #expect(Self.form(secret: secret, isProtected: isProtected).isRoomSecretWithheld == isWithheld)
    }

    @Test
    func `a form without a password field withholds none`() {
        let form = DataFormInfo(fields: [
            RoomConfigField(variable: "muc#roomconfig_passwordprotectedroom", type: "boolean", values: ["1"])
        ])

        #expect(!form.isRoomSecretWithheld)
        #expect(!form.canRemoveRoomSecret)
    }

    @Test(arguments: [false, true])
    func `a withheld password can be removed unless the form requires one`(isSecretRequired: Bool) {
        #expect(Self.form(isProtected: true, isSecretRequired: isSecretRequired).canRemoveRoomSecret == !isSecretRequired)
    }

    @Test
    func `a password the form holds is not removed through the withheld path`() {
        #expect(!Self.form(secret: ["s3cret"], isProtected: true).canRemoveRoomSecret)
    }

    private static func hiddenProtectionForm(isSecretRequired: Bool) -> DataFormInfo {
        DataFormInfo(fields: [
            RoomConfigField(variable: "muc#roomconfig_roomsecret", type: "text-private", isRequired: isSecretRequired),
            RoomConfigField(variable: "muc#roomconfig_passwordprotectedroom", type: "hidden", values: ["1"])
        ])
    }

    @Test
    func `a hidden requirement still withholds the password, so an empty required one doesn't block Save`() {
        let form = Self.hiddenProtectionForm(isSecretRequired: true)

        #expect(form.isRoomSecretWithheld)
        #expect(form.roomEditorValidationForm.hasRequiredValues)
        #expect(!form.roomEditorValidationForm.fields.contains { $0.option == .roomsecret })
    }

    @Test
    func `a withheld password can't be removed when the user can't turn the requirement off`() {
        let form = Self.hiddenProtectionForm(isSecretRequired: false)

        #expect(form.isRoomSecretWithheld)
        #expect(!form.canRemoveRoomSecret)
    }
}
