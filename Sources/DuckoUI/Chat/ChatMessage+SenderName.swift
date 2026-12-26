import DuckoCore

extension ChatMessage {
    /// What an incoming message's sender is called: their nickname in a room, else the name `contactName` gives
    /// them in the contact list.
    func incomingSenderName(contactName: String?) -> String {
        if type == "groupchat" {
            return fromJID
        }
        return contactName ?? fromJID
    }

    /// What someone else who reacted to the message is called, after the rule of `incomingSenderName`. A line break in a
    /// nickname would start a line of its own in the tooltip that names everyone.
    func reactorName(_ reactor: Reactor, contactName: String?) -> String {
        let address = reactor.address.joiningLines
        return type == "groupchat" ? address : contactName ?? address
    }
}
