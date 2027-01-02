import Foundation

struct HandlerScriptCase {
    let script: String
    let arguments: [String]
    let appleScriptArguments: [String]
    var response = "ok"
    var invocations = ["osascript"]
    /// Arguments of the osascript calls before the last, for scripts that call it more than once.
    var earlierCallArguments: [[String]] = []
    var environment: [String: String] = [:]
    var vmPresent = false
}

let scriptSpecialArgument = "quote\" and ' newline\n dollar$ backtick` backslash\\ $(not-a-command)"

/// The same characters on one line, for a script that types its argument and refuses a line break.
let scriptSpecialLine = "quote\" and ' dollar$ backtick` backslash\\ $(not-a-command)"

let handlerScriptCases: [HandlerScriptCase] = [
    HandlerScriptCase(script: "ducko-account-detail.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], response: "REPORT:Connection: Not connected\nServer contact: not shown", invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-account-setting.sh", arguments: [scriptSpecialArgument, "display-name", scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "account-display-name-field", "text", scriptSpecialArgument, "", "no"], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-account-setting.sh", arguments: [scriptSpecialArgument, "endpoint", "example.com:5223"], appleScriptArguments: ["-", scriptSpecialArgument, "account-host-field", "text", "example.com", "5223", "yes"], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-account-setting.sh", arguments: ["", "require-tls", "off"], appleScriptArguments: ["-", "", "requireTLSToggle", "toggle", "0", "", "yes"], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-account-status.sh", arguments: [scriptSpecialArgument, "xa"], appleScriptArguments: ["-", scriptSpecialArgument, "Extended Away"]),
    HandlerScriptCase(script: "ducko-add-bookmark.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument, "off"], invocations: ["ducko-bookmarks.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-add-bookmark.sh", arguments: ["--autojoin", scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", "", "on"], invocations: ["ducko-bookmarks.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-add-contact.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, "", ""]),
    HandlerScriptCase(script: "ducko-add-contact.sh", arguments: ["--group", scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", scriptSpecialArgument, ""]),
    HandlerScriptCase(script: "ducko-add-contact.sh", arguments: ["--new-group", scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", "", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-attach.sh", arguments: ["/etc/hosts"], appleScriptArguments: ["-", "hosts", "0"], invocations: ["osascript", "swift", "osascript"], earlierCallArguments: [[]], environment: ["DUCKO_PID": "4242"]),
    HandlerScriptCase(script: "ducko-avatar.sh", arguments: [scriptSpecialArgument, "/etc/hosts"], appleScriptArguments: ["-", scriptSpecialArgument], invocations: ["ducko-profile.sh", "osascript", "swift"], environment: ["DUCKO_PID": "4242"]),
    HandlerScriptCase(script: "ducko-avatar-remove.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], invocations: ["ducko-profile.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-bookmarks.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(script: "ducko-block-contact.sh", arguments: ["block", scriptSpecialArgument], appleScriptArguments: ["-", "block", scriptSpecialArgument], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-block-contact.sh", arguments: ["unblock", scriptSpecialArgument], appleScriptArguments: ["-", "unblock", scriptSpecialArgument], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-blocked-contacts.sh", arguments: ["open"], appleScriptArguments: ["-", "open", "", ""], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-blocked-contacts.sh", arguments: ["open", scriptSpecialArgument], appleScriptArguments: ["-", "open", scriptSpecialArgument, ""], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-blocked-contacts.sh", arguments: ["add", scriptSpecialArgument], appleScriptArguments: ["-", "add", "", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-blocked-contacts.sh", arguments: ["remove", scriptSpecialArgument], appleScriptArguments: ["-", "remove", "", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-call.sh", arguments: [], appleScriptArguments: ["-", ""]),
    HandlerScriptCase(script: "ducko-call.sh", arguments: ["--direct"], appleScriptArguments: ["-", "direct"]),
    HandlerScriptCase(script: "ducko-call-answer.sh", arguments: ["accept", "--direct"], appleScriptArguments: ["-", "accept", "direct"]),
    HandlerScriptCase(script: "ducko-call-answer.sh", arguments: ["decline"], appleScriptArguments: ["-", "decline", ""]),
    HandlerScriptCase(script: "ducko-call-camera.sh", arguments: ["on"], appleScriptArguments: ["-", "on", ""]),
    HandlerScriptCase(script: "ducko-call-camera.sh", arguments: ["choose", scriptSpecialArgument], appleScriptArguments: ["-", "choose", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-call-share.sh", arguments: ["on"], appleScriptArguments: ["-", "on", ""]),
    HandlerScriptCase(script: "ducko-call-share.sh", arguments: ["on", "--replace-camera"], appleScriptArguments: ["-", "on", "replace"]),
    HandlerScriptCase(script: "ducko-channel-search.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], response: "REPORT:0 results\n"),
    HandlerScriptCase(script: "ducko-chat-header.sh", arguments: ["history"], appleScriptArguments: ["-", "history-button"]),
    HandlerScriptCase(script: "ducko-chat-tabs.sh", arguments: ["close-all"], appleScriptArguments: ["-", "close-all", ""]),
    HandlerScriptCase(script: "ducko-chat-tabs.sh", arguments: ["select", scriptSpecialArgument], appleScriptArguments: ["-", "select", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-chat-tabs.sh", arguments: ["move-left"], appleScriptArguments: ["-", "move-left", ""], response: "MOVED:alice@example.com\n"),
    HandlerScriptCase(script: "ducko-chat-tabs.sh", arguments: ["move-right", scriptSpecialArgument], appleScriptArguments: ["-", "move-right", scriptSpecialArgument], response: "MOVED:alice@example.com\n"),
    HandlerScriptCase(script: "ducko-change-nickname.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-change-password.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, ""], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-change-password.sh", arguments: ["pw", scriptSpecialArgument], appleScriptArguments: ["-", "pw", scriptSpecialArgument], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", "__none__", "", "", "", ""], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "block"], appleScriptArguments: ["-", scriptSpecialArgument, "", "block", "contact-info-block", "", "", ""], invocations: ["pgrep", "osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "remove"], appleScriptArguments: ["-", scriptSpecialArgument, "", "remove", "contact-info-remove", "", "", ""], invocations: ["pgrep", "osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "share-status"], appleScriptArguments: ["-", scriptSpecialArgument, "", "share-status", "contact-info-share-status", "", "", ""], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: ["--account", scriptSpecialArgument, scriptSpecialArgument, "ask-to-see"], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, "ask-to-see", "contact-info-ask-to-see", "", "", ""], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, scriptSpecialArgument]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "edit", scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "", "edit", "contact-info-edit", scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument.replacingOccurrences(of: "\n ", with: " ")], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-contact-info.sh", arguments: [scriptSpecialArgument, "edit", ""], appleScriptArguments: ["-", scriptSpecialArgument, "", "edit", "contact-info-edit", "", "", ""], invocations: ["osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument, ""]]),
    HandlerScriptCase(script: "ducko-move-to-group.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "group", scriptSpecialArgument, "", "false", ""], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-move-to-group.sh", arguments: [scriptSpecialArgument, "--new", scriptSpecialArgument, "--from", scriptSpecialArgument, "--add", "--account", scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "new", scriptSpecialArgument, scriptSpecialArgument, "true", scriptSpecialArgument], invocations: ["pgrep", "osascript"]),
    // The trimmed name is typed and expected, as the New Group window saves it.
    HandlerScriptCase(script: "ducko-move-to-group.sh", arguments: [scriptSpecialArgument, "--new", "  Close Friends  "], appleScriptArguments: ["-", scriptSpecialArgument, "new", "Close Friends", "", "false", ""], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-move-to-group.sh", arguments: [scriptSpecialArgument, "--none"], appleScriptArguments: ["-", scriptSpecialArgument, "none", "", "", "false", ""], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-contact-menu.sh", arguments: [scriptSpecialArgument, "history"], appleScriptArguments: ["-", scriptSpecialArgument, "history", "History"]),
    HandlerScriptCase(script: "ducko-contact-menu.sh", arguments: [scriptSpecialArgument, "remove"], appleScriptArguments: ["-", scriptSpecialArgument, "remove", "Remove Contact…"], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-contact-search.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], response: "REPORT:Matches: 0\n"),
    HandlerScriptCase(script: "ducko-destroy-room.sh", arguments: [scriptSpecialArgument, "delete"], appleScriptArguments: ["-", scriptSpecialArgument], invocations: ["pgrep", "ducko-room-settings.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-device-approval.sh", arguments: ["trust", scriptSpecialArgument, "123"], appleScriptArguments: ["-", "trust-device-\(scriptSpecialArgument)-123", "device-problem-\(scriptSpecialArgument)-123"]),
    HandlerScriptCase(script: "ducko-device-approval.sh", arguments: ["refuse", "bob@example.com", "123"], appleScriptArguments: ["-", "refuse-device-bob@example.com-123", "device-problem-bob@example.com-123"]),
    HandlerScriptCase(script: "ducko-device-approval.sh", arguments: ["trust-all"], appleScriptArguments: ["-", "trust-all-devices-button", ""]),
    HandlerScriptCase(script: "ducko-device-trust.sh", arguments: [scriptSpecialArgument, "Not Trusted"], appleScriptArguments: ["-", scriptSpecialArgument, "Not Trusted"]),
    HandlerScriptCase(script: "ducko-drag-tab.sh", arguments: [scriptSpecialArgument, "before", scriptSpecialArgument], appleScriptArguments: [], invocations: ["osascript", "swift"], environment: ["DUCKO_PID": "4242"]),
    HandlerScriptCase(script: "ducko-drag-tab.sh", arguments: [scriptSpecialArgument, "hold-end", "0.5"], appleScriptArguments: [], invocations: ["osascript", "swift"], environment: ["DUCKO_PID": "4242"]),
    HandlerScriptCase(
        script: "ducko-edit-profile.sh",
        arguments: [scriptSpecialArgument, "--fullname", scriptSpecialArgument, "--nickname", "", "--email", scriptSpecialArgument, "--org", scriptSpecialArgument, "--add-email", "--save"],
        appleScriptArguments: ["-", scriptSpecialArgument],
        invocations: ["ducko-profile.sh", "osascript", "swift", "osascript", "swift", "osascript"],
        earlierCallArguments: [
            ["-", scriptSpecialArgument],
            [
                "-", scriptSpecialArgument,
                "profile-fullname-field", scriptSpecialArgument, "profile-nickname-field", "", "profile-email-field-0", scriptSpecialArgument, "profile-org-field", scriptSpecialArgument
            ]
        ],
        environment: ["DUCKO_PID": "4242"]
    ),
    HandlerScriptCase(
        script: "ducko-edit-profile.sh",
        arguments: [scriptSpecialArgument],
        appleScriptArguments: ["-", scriptSpecialArgument],
        invocations: ["ducko-profile.sh", "osascript", "osascript"],
        earlierCallArguments: [["-", scriptSpecialArgument]]
    ),
    HandlerScriptCase(script: "ducko-edit-save.sh", arguments: [" \tfixed  "], appleScriptArguments: ["-", "fixed", "return"]),
    HandlerScriptCase(script: "ducko-encrypt.sh", arguments: ["fingerprints"], appleScriptArguments: ["-", "fingerprints"], response: "ok"),
    HandlerScriptCase(script: "ducko-focus-contacts.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(script: "ducko-history-search.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-import.sh", arguments: [], appleScriptArguments: ["-", "welcome"], response: "DONE:Import Complete"),
    HandlerScriptCase(script: "ducko-import.sh", arguments: ["--window", "menu"], appleScriptArguments: ["-", "import-adium"], response: "DONE:Import Complete"),
    HandlerScriptCase(script: "ducko-import-account.sh", arguments: ["fill", "1", scriptSpecialArgument], appleScriptArguments: ["-", "fill", "1", scriptSpecialArgument], vmPresent: true),
    HandlerScriptCase(script: "ducko-import-account.sh", arguments: ["--window", "menu", "untick", "2"], appleScriptArguments: ["-", "untick", "2", ""], vmPresent: true),
    HandlerScriptCase(script: "ducko-import-account.sh", arguments: ["history", "off"], appleScriptArguments: ["-", "history", "off", ""], vmPresent: true),
    HandlerScriptCase(script: "ducko-import-account.sh", arguments: ["--window", "menu", "list"], appleScriptArguments: ["-", "list", "", ""], response: "LIST:1 ticked\nhistory on\n", vmPresent: true),
    HandlerScriptCase(script: "ducko-import-from-menu.sh", arguments: [], appleScriptArguments: [], vmPresent: true),
    HandlerScriptCase(script: "ducko-invite-user.sh", arguments: ["room@example.com", scriptSpecialArgument], appleScriptArguments: ["-", "room@example.com", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-join-room.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument.replacingOccurrences(of: " ", with: "-"), scriptSpecialArgument, "room-row-\(scriptSpecialArgument.replacingOccurrences(of: " ", with: "-"))@", "false", scriptSpecialArgument], response: "JOINED:room@example.com"),
    HandlerScriptCase(script: "ducko-join-room.sh", arguments: ["  My  Room  ", ""], appleScriptArguments: ["-", "My--Room", "", "room-row-My--Room@", "false", ""], response: "JOINED:my--room@muc.example.com"),
    HandlerScriptCase(script: "ducko-join-room.sh", arguments: ["  room@muc.example.com "], appleScriptArguments: ["-", "room@muc.example.com", "", "room-row-room@muc.example.com", "true", ""], response: "JOINED:room@muc.example.com"),
    HandlerScriptCase(script: "ducko-join-room.sh", arguments: ["Room@muc.example.com"], appleScriptArguments: ["-", "Room@muc.example.com", "", "room-row-Room@muc.example.com", "true", ""], response: "JOINED:Room@muc.example.com"),
    HandlerScriptCase(script: "ducko-leave-room.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-link-handler.sh", arguments: [], appleScriptArguments: ["-", "show"], response: "REPORT:Default XMPP app: Other App", invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "osascript"], vmPresent: true),
    HandlerScriptCase(script: "ducko-link-handler.sh", arguments: ["use"], appleScriptArguments: ["-", "use"], response: "REPORT:Default XMPP app: DuckoUITest", invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "osascript"], vmPresent: true),
    HandlerScriptCase(script: "ducko-login.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-message-list.sh", arguments: ["jump"], appleScriptArguments: ["-", "jump-to-newest"]),
    HandlerScriptCase(
        script: "ducko-move-account.sh", arguments: [scriptSpecialArgument, "down"], appleScriptArguments: ["-", scriptSpecialArgument, "1"],
        response: "LIST:alice@example.com\n", invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]
    ),
    HandlerScriptCase(
        script: "ducko-move-account.sh", arguments: [scriptSpecialArgument, "up"], appleScriptArguments: ["-", scriptSpecialArgument, "-1"],
        response: "LIST:alice@example.com\n", invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]
    ),
    HandlerScriptCase(script: "ducko-new-chat.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-omemo-reset.sh", arguments: ["all"], appleScriptArguments: ["-", "all", ""], invocations: ["ducko-encrypt.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-omemo-reset.sh", arguments: ["device", scriptSpecialArgument], appleScriptArguments: ["-", "device", scriptSpecialArgument], response: "REPORT:Reset the session"),
    HandlerScriptCase(script: "ducko-open-encrypted-file.sh", arguments: [], appleScriptArguments: ["-", "encrypted-file-open-button"]),
    HandlerScriptCase(script: "ducko-register.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument, scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-register-fields.sh", arguments: ["fill", "nick", scriptSpecialArgument], appleScriptArguments: ["-", "fill", "nick", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-remove-contact.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-"], invocations: ["pgrep", "osascript", "osascript"], earlierCallArguments: [["-", scriptSpecialArgument]]),
    HandlerScriptCase(script: "ducko-remove-bookmark.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, ""], invocations: ["ducko-bookmarks.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-remove-bookmark.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument], invocations: ["ducko-bookmarks.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-preferences.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(script: "ducko-preferences-tab.sh", arguments: ["Accounts"], appleScriptArguments: ["-", "Accounts"]),
    HandlerScriptCase(script: "ducko-profile.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, ""]),
    HandlerScriptCase(script: "ducko-profile.sh", arguments: [scriptSpecialArgument, "retry"], appleScriptArguments: ["-", scriptSpecialArgument, "retry"]),
    HandlerScriptCase(script: "ducko-room-banner-join.sh", arguments: [], appleScriptArguments: [], response: "Join Room sheet open, room: room@example.com, nickname: alice, room fixed: yes, room list: no"),
    HandlerScriptCase(script: "ducko-room-banner-rejoin.sh", arguments: [], appleScriptArguments: [], response: "Join Room sheet open, room: room@example.com, nickname: alice, room fixed: yes, room list: no"),
    HandlerScriptCase(script: "ducko-room-config-save.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "save"], invocations: ["ducko-room-settings.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-room-config-save.sh", arguments: [scriptSpecialArgument, "--cancel"], appleScriptArguments: ["-", scriptSpecialArgument, "cancel"], invocations: ["ducko-room-settings.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-room-setting.sh", arguments: [scriptSpecialArgument, "password", scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument, "password", scriptSpecialArgument], invocations: ["ducko-room-settings-tab.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-room-setting.sh", arguments: [scriptSpecialArgument, "who-can-join", "members-only"], appleScriptArguments: ["-", scriptSpecialArgument, "who-can-join", "Members only"], invocations: ["ducko-room-settings-tab.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-room-settings.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-room-settings-tab.sh", arguments: [scriptSpecialArgument, "Members"], appleScriptArguments: ["-", scriptSpecialArgument, "Members", ""], invocations: ["ducko-room-settings.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-room-settings-tab.sh", arguments: [scriptSpecialArgument, "Access", "--more-options"], appleScriptArguments: ["-", scriptSpecialArgument, "Access", "--more-options"], invocations: ["ducko-room-settings.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-room-topic.sh", arguments: [scriptSpecialLine], appleScriptArguments: ["-", scriptSpecialLine, scriptSpecialLine]),
    HandlerScriptCase(script: "ducko-room-topic.sh", arguments: [], appleScriptArguments: ["-"], response: "TOPIC:No topic set"),
    HandlerScriptCase(script: "ducko-room-topic.sh", arguments: [" \t topic  "], appleScriptArguments: ["-", "topic", "topic"]),
    HandlerScriptCase(script: "ducko-room-topic.sh", arguments: ["  "], appleScriptArguments: ["-", "", "No topic set"]),
    HandlerScriptCase(script: "ducko-search.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], response: "MATCHES:0"),
    HandlerScriptCase(script: "ducko-server-info.sh", arguments: ["show"], appleScriptArguments: ["-", "show", ""], response: "REPORT:absent", invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript", "swift"], environment: ["DUCKO_PID": "4242", "CAPTURE_SWIFT_STDOUT": "None listed"]),
    HandlerScriptCase(script: "ducko-server-info.sh", arguments: ["details", scriptSpecialArgument], appleScriptArguments: ["-", "details", scriptSpecialArgument], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "sleep", "osascript"]),
    HandlerScriptCase(script: "ducko-select-mode.sh", arguments: ["Register"], appleScriptArguments: ["-", "Register"]),
    HandlerScriptCase(script: "ducko-send.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-send.sh", arguments: [" hi  "], appleScriptArguments: ["-", "hi"]),
    HandlerScriptCase(script: "ducko-send-unencrypted.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(
        script: "ducko-set-affiliation.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, "banned"], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, "Banned"],
        invocations: ["ducko-room-settings-tab.sh", "osascript"]
    ),
    HandlerScriptCase(
        script: "ducko-set-affiliation.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, "remove", "--save"], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, "Remove"],
        invocations: ["ducko-room-settings-tab.sh", "osascript", "ducko-room-config-save.sh"]
    ),
    HandlerScriptCase(
        script: "ducko-set-affiliation.sh", arguments: [scriptSpecialArgument, scriptSpecialArgument, "none"], appleScriptArguments: ["-", scriptSpecialArgument, scriptSpecialArgument, "Remove"],
        invocations: ["ducko-room-settings-tab.sh", "osascript"]
    ),
    HandlerScriptCase(script: "ducko-sign-in-security.sh", arguments: ["dont-allow"], appleScriptArguments: ["-", "dont-allow"]),
    HandlerScriptCase(script: "ducko-sign-in-security.sh", arguments: ["allow"], appleScriptArguments: ["-", "allow"], invocations: ["pgrep", "osascript"]),
    HandlerScriptCase(script: "ducko-status.sh", arguments: ["away", scriptSpecialArgument], appleScriptArguments: ["-", "Away", scriptSpecialArgument, scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-status.sh", arguments: ["dnd", "  busy \n"], appleScriptArguments: ["-", "Do Not Disturb", "busy", "busy"]),
    HandlerScriptCase(script: "ducko-status.sh", arguments: ["xa", "   "], appleScriptArguments: ["-", "Extended Away", "", "Extended Away"]),
    HandlerScriptCase(script: "ducko-status.sh", arguments: ["offline", "gone"], appleScriptArguments: ["-", "Offline", "gone", "Offline"]),
    HandlerScriptCase(script: "ducko-sort.sh", arguments: ["byStatus"], appleScriptArguments: ["-", "byStatus"]),
    HandlerScriptCase(script: "ducko-toggle-preference.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-toggle-sidebar.sh", arguments: [], appleScriptArguments: []),
    HandlerScriptCase(script: "ducko-reply.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-react.sh", arguments: ["👍", scriptSpecialArgument], appleScriptArguments: ["-", "👍", scriptSpecialArgument], response: "ADDED"),
    HandlerScriptCase(script: "ducko-retract.sh", arguments: [scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument]),
    HandlerScriptCase(script: "ducko-hover-action.sh", arguments: ["react", scriptSpecialArgument], appleScriptArguments: [], invocations: ["osascript", "swift"], environment: ["DUCKO_PID": "4242"]),
    HandlerScriptCase(script: "ducko-connection-info.sh", arguments: [], appleScriptArguments: ["-", ""], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "osascript"]),
    HandlerScriptCase(script: "ducko-connection-info.sh", arguments: ["open", scriptSpecialArgument], appleScriptArguments: ["-", scriptSpecialArgument], invocations: ["ducko-preferences.sh", "ducko-preferences-tab.sh", "osascript"])
]
