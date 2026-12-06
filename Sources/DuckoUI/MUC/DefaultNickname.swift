/// The nickname a room sheet fills in from the chosen account's local part. Choosing another account refills the
/// field only until the user changes it. From then on the nickname is theirs, even when they type back what the sheet
/// filled in. Clearing the field hands it back to the sheet.
struct DefaultNickname {
    private var filled: String?
    private var isEdited = false

    init() {}

    /// Starts with a nickname given to the sheet as the user's own, so choosing an account keeps it.
    init(keeping nickname: String?) {
        self.isEdited = nickname?.isEmpty == false
    }

    /// Marks the nickname as the user's once it differs from what the sheet filled in. Call it on every change to the
    /// field; the changes `follow` makes leave it unmarked.
    mutating func noteChange(_ nickname: String) {
        if nickname != filled { isEdited = true }
    }

    /// Fills `nickname` for the newly chosen account. An account without a local part leaves the field as it is.
    mutating func follow(localPart: String?, nickname: inout String) {
        guard let localPart, nickname.isEmpty || !isEdited else { return }
        nickname = localPart
        filled = localPart
        isEdited = false
    }
}
