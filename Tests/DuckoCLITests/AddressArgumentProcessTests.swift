import Foundation
import Testing
@testable import DuckoXMPP

/// What the built CLI sends for an `xmpp:` link given as the address, and for a typed address beside it.
@MainActor
struct AddressArgumentProcessTests {
    private nonisolated static let room = "room@conference.example.com"
    private nonisolated static let refusedLink = "xmpp:example.org?join;password=secret"
    private nonisolated static let contactLink = "xmpp:bob@example.com?roster;name=Bob%20Smith;group=Friends"

    @Test(arguments: [false, true])
    func `a message goes to the link's address, with the text the command gives`(interactive: Bool) async throws {
        try await withLoopbackServer(responder: ContactRecorder(), profile: "link-send") { server, profile in
            let link = "xmpp:bob@example.com?message;body=Hi"
            let run = if interactive {
                try await profile.run(["interactive", "--output", "plain"], input: "send \(link) Hello\nquit\n")
            } else {
                try await profile.run(["send", link, "Hello", "--output", "plain"])
            }

            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(await server.sentBodies == [["bob@example.com", "chat", "Hello"]])
        }
    }

    @Test(arguments: [false, true])
    func `a join uses the link's address and password, and the room then gets messages`(interactive: Bool) async throws {
        try await withLoopbackServer(responder: ContactRecorder(), profile: "link-join") { server, profile in
            let link = "xmpp:\(Self.room)?join;password=a%20b"
            let run = if interactive {
                try await profile.run(["interactive", "--output", "plain"], input: "/join \(link) visitor\nsend \(link) Hello\nquit\n")
            } else {
                try await profile.run(["room", "join", link, "--nickname", "visitor", "--output", "plain"], input: "send Hello\nquit\n")
            }

            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            let joins = await server.joins
            #expect(joins.map { $0.attribute("to") } == ["\(Self.room)/visitor"])
            #expect(joins.map { $0.child(named: "x", namespace: XMPPNamespaces.muc)?.child(named: "password")?.textContent } == ["a b"])
            #expect(await server.sentBodies == [[Self.room, "groupchat", "Hello"]])
        }
    }

    @Test(arguments: [
        ContactCase(arguments: ["roster", "add", Self.contactLink], name: "Bob Smith", group: "Friends"),
        ContactCase(arguments: ["roster", "add", Self.contactLink, "--name", "Robert", "--group", "Work"], name: "Robert", group: "Work"),
        ContactCase(arguments: ["interactive"], input: "/add \(Self.contactLink)\nquit\n", name: "Bob Smith", group: "Friends"),
        ContactCase(arguments: ["interactive"], input: "/add \(Self.contactLink) Robert\nquit\n", name: "Robert", group: "Friends")
    ])
    func `a contact gets the link's name and group unless the command gives its own`(contact: ContactCase) async throws {
        try await withLoopbackServer(responder: ContactRecorder(), profile: "link-add") { server, profile in
            let run = try await profile.run(contact.arguments + ["--output", "plain"], input: contact.input)

            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(await server.currentResponder.setContacts == [["bob@example.com", contact.name, contact.group]])
        }
    }

    @Test(arguments: [
        (["send", Self.refusedLink, "Hello"], "xmpp:example.org"),
        (["room", "join", Self.refusedLink], "xmpp:example.org"),
        (["roster", "add", Self.refusedLink], "xmpp:example.org"),
        (["room", "join", "\(Self.room)/nick"], "\(Self.room)/nick"),
        (["roster", "add", "bob@example.com/phone"], "bob@example.com/phone")
    ])
    func `a one-shot command refuses an unusable address before it connects`(arguments: [String], shown: String) async throws {
        try await withLoopbackServer(responder: ContactRecorder(), profile: "address-refused") { server, profile in
            let run = try await profile.run(arguments + ["--output", "plain"])

            #expect(run.reason == .exit && run.exitCode == 1, Comment(rawValue: run.output + run.errors))
            #expect(run.errors.contains("Error: Invalid JID: \(shown)\n"), Comment(rawValue: run.errors))
            #expect(await !server.authenticated)
        }
    }

    @Test(arguments: [(Self.refusedLink, "xmpp:example.org"), ("bob@example.com/phone", "bob@example.com/phone")])
    func `the REPL refuses an unusable address and sends nothing for it`(address: String, shown: String) async throws {
        try await withLoopbackServer(responder: ContactRecorder(), profile: "repl-address-refused") { server, profile in
            let run = try await profile.run(["interactive", "--output", "plain"], input: "send \(address) Hello\n/join \(address)\n/add \(address)\nquit\n")

            #expect(run.reason == .exit && run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(run.output.components(separatedBy: "error: Invalid JID: \(shown)\n").count == 4, Comment(rawValue: run.output))
            #expect(await server.sentBodies.isEmpty)
            #expect(await server.joins.isEmpty)
            #expect(await server.currentResponder.setContacts.isEmpty)
        }
    }

    @Test func `a direct file transfer goes to the device a typed address names`() async throws {
        try await withLoopbackServer(responder: ContactRecorder(), profile: "direct-peer") { server, profile in
            let file = profile.directory.appending(path: "note.txt")
            try Data("note".utf8).write(to: file)

            let run = try await profile.run(["send", "bob@example.com/phone", "--file", file.path, "--method", "jingle", "--output", "plain"])

            #expect(run.reason == .exit && run.exitCode == 1, Comment(rawValue: run.output + run.errors))
            #expect(await server.currentResponder.offeredPeers == ["bob@example.com/phone"])
        }
    }
}

/// A command that adds a contact, and the name and group the contact then has.
struct ContactCase {
    let arguments: [String]
    var input = ""
    let name: String
    let group: String
}

private extension LoopbackXMPPServer {
    /// The address, type, and text of each message received that has a text.
    var sentBodies: [[String?]] {
        messages.compactMap { message in
            message.child(named: "body").map { [message.attribute("to"), message.attribute("type"), $0.textContent] }
        }
    }
}

/// Keeps the contacts a client saves, starting with none, and refuses its direct file offers.
private struct ContactRecorder: LoopbackIQResponder {
    private var item = ""
    /// The address, name, and group of each contact change received.
    private(set) var setContacts: [[String?]] = []
    /// The address each direct file offer went to.
    private(set) var offeredPeers: [String?] = []

    mutating func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        if let jingle = element.child(named: "jingle", namespace: XMPPNamespaces.jingle) {
            if jingle.attribute("action") == "session-initiate" { offeredPeers.append(element.attribute("to")) }
            return """
            <iq type='error' id='\(id)' from='\(element.attribute("to") ?? "")'><error type='cancel'>\
            <service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>
            """
        }
        guard let query = element.child(named: "query", namespace: XMPPNamespaces.roster) else { return nil }
        guard XMPPIQ(element: element).type == "set", let contact = query.child(named: "item") else {
            return "<iq type='result' id='\(id)'><query xmlns='jabber:iq:roster' ver='v\(setContacts.count)'>\(item)</query></iq>"
        }
        let (jid, name, group) = (contact.attribute("jid"), contact.attribute("name"), contact.child(named: "group")?.textContent)
        setContacts.append([jid, name, group])
        item = "<item jid='\(jid ?? "")' name='\(name ?? "")' subscription='none'><group>\(group ?? "")</group></item>"
        return "<iq type='result' id='\(id)'/><iq type='set' id='push'><query xmlns='jabber:iq:roster' ver='v\(setContacts.count)'>\(item)</query></iq>"
    }
}
