import Foundation
import Testing
@testable import DuckoXMPP

@MainActor
struct RosterProcessTests {
    @Test(arguments: ["add", "remove", "interactive"])
    func `real CLI reports confirmed partial result and tears down`(operation: String) async throws {
        try await withLoopbackServer(responder: RosterResponder(), profile: "roster-local") { server, profile in
            let interactive = operation == "interactive"
            let run = try await profile.run(
                interactive ? ["interactive", "--output", "plain"] : ["roster", operation, "bob@example.com", "--output", "json"],
                input: interactive ? "/add bob@example.com\nhelp\nquit\n" : ""
            )
            #expect(run.reason == .exit, Comment(rawValue: run.errors))
            #expect(await server.sawStreamClose)
            try assertOutput(operation: operation, text: run.output, errorText: run.errors, exitCode: run.exitCode)
        }
    }

    @Test func `roster group moves a contact in one roster update and keeps their other groups`() async throws {
        try await withLoopbackServer(responder: GroupRosterResponder(), profile: "roster-group") { server, profile in
            let run = try await profile.run(["roster", "group", "bob@example.com", "--remove", "Friends", "--add", "Family", "--output", "json"], input: "")
            #expect(run.reason == .exit, Comment(rawValue: run.errors))
            #expect(run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(await server.currentResponder.setGroups == [["Work", "Family"]])
            // The roster name goes back unchanged, ampersand included.
            #expect(await server.currentResponder.setNames == ["Bob & Co"])
            let objects = try run.output.split(separator: "\n").map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
            let outcomes = objects.filter { $0["type"] as? String == "roster_command" }
            #expect(outcomes.count == 1)
            #expect(outcomes.first?["operation"] as? String == "update")
            #expect(outcomes.first?["result"] as? String == "complete")
        }
    }

    @Test func `the REPL lists the roster as its first command and changes one group at a time`() async throws {
        try await withLoopbackServer(responder: GroupRosterResponder(), profile: "repl-roster-group") { server, profile in
            let input = "/roster\n/group-add bob@example.com Close Friends\n/group-remove bob@example.com Friends\nquit\n"
            let run = try await profile.run(["interactive", "--output", "json"], input: input)
            #expect(run.reason == .exit, Comment(rawValue: run.errors))
            #expect(run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(await server.currentResponder.setGroups == [["Friends", "Work", "Close Friends"], ["Work", "Close Friends"]])
            #expect(await server.currentResponder.setNames == ["Bob & Co", "Bob & Co"])
            let objects = try run.output.split(separator: "\n").map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
            #expect(objects.contains { $0["type"] as? String == "contact" && $0["jid"] as? String == "bob@example.com" }, Comment(rawValue: run.output))
            let outcomes = objects.filter { $0["type"] as? String == "roster_command" }
            #expect(outcomes.map { $0["result"] as? String } == ["complete", "complete"], Comment(rawValue: run.output))
        }
    }

    @Test func `the REPL pins and mutes a contact as a session's first commands`() async throws {
        try await withLoopbackServer(responder: GroupRosterResponder(), profile: "repl-first-pin") { _, profile in
            let input = "/pin bob@example.com on\n/mute bob@example.com on\n/pins\nquit\n"
            let run = try await profile.run(["interactive", "--output", "plain"], input: input)
            #expect(run.reason == .exit, Comment(rawValue: run.errors))
            #expect(run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(run.output.contains("Pinned bob@example.com."), Comment(rawValue: run.output))
            #expect(run.output.contains("Bob & Co (bob@example.com) [both] [pinned] [muted]"), Comment(rawValue: run.output))
        }
    }

    /// The stored contacts of a first sign-in are none, so acting on them would pin a stranger's chat and list nothing.
    @Test func `the REPL's pin commands say so when the roster cannot be synchronized`() async throws {
        try await withLoopbackServer(responder: RefusedRosterResponder(), profile: "repl-pin-no-roster") { _, profile in
            let run = try await profile.run(["interactive", "--output", "plain"], input: "/pin bob@example.com on\n/mute bob@example.com on\n/pins\nquit\n")
            #expect(run.reason == .exit, Comment(rawValue: run.errors))
            #expect(run.exitCode == 0, Comment(rawValue: run.output + run.errors))
            #expect(run.output.components(separatedBy: "Contacts could not be synchronized").count == 4, Comment(rawValue: run.output))
            #expect(!run.output.contains("Pinned") && !run.output.contains("Muted"), Comment(rawValue: run.output))
        }
    }

    @Test func `roster group exits 1 when the server refuses the change`() async throws {
        try await withLoopbackServer(responder: GroupRosterResponder(rejectsSets: true), profile: "roster-group-refused") { server, profile in
            let run = try await profile.run(["roster", "group", "bob@example.com", "--clear", "--output", "json"], input: "")
            #expect(run.reason == .exit, Comment(rawValue: run.errors))
            #expect(run.exitCode == 1, Comment(rawValue: run.output + run.errors))
            #expect(await server.currentResponder.setGroups == [[]])
            #expect((run.output + run.errors).contains("The server rejected the contact change"), Comment(rawValue: run.output + run.errors))
        }
    }

    @Test func `roster group exits 1 without a change for an address not in the roster`() async throws {
        try await withLoopbackServer(responder: GroupRosterResponder(), profile: "roster-group-unknown") { server, profile in
            let run = try await profile.run(["roster", "group", "carol@example.com", "--clear", "--output", "json"], input: "")
            #expect(run.reason == .exit, Comment(rawValue: run.errors))
            #expect(run.exitCode == 1, Comment(rawValue: run.output + run.errors))
            #expect(await server.currentResponder.setGroups.isEmpty)
            #expect((run.output + run.errors).contains("carol@example.com"), Comment(rawValue: run.output + run.errors))
        }
    }

    private func assertOutput(operation: String, text: String, errorText: String, exitCode: Int32) throws {
        if operation == "interactive" {
            #expect(exitCode == 0, Comment(rawValue: text + errorText))
            #expect(text.contains("sync"), Comment(rawValue: text))
            #expect(text.contains("Commands:"), Comment(rawValue: text))
        } else {
            #expect(exitCode == 3, Comment(rawValue: text + errorText))
            let objects = try text.split(separator: "\n").map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
            let outcomes = objects.filter { $0["type"] as? String == "roster_command" }
            #expect(outcomes.count == 1)
            #expect(outcomes.first?["operation"] as? String == operation)
            #expect(outcomes.first?["remote_status"] as? String == "confirmed")
            #expect(outcomes.first?["local_status"] as? String == "incomplete")
            #expect(outcomes.first?["result"] as? String == "partial")
            #expect(!errorText.contains("Error:"))
        }
    }
}

/// Answers roster requests with an empty roster until a roster set comes in, and from then on with no roster at all,
/// so the CLI's readback after the change stays incomplete.
private struct RosterResponder: LoopbackIQResponder {
    private var mutated = false

    mutating func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        guard element.child(named: "query", namespace: XMPPNamespaces.roster) != nil else { return nil }
        if XMPPIQ(element: element).type == "set" { mutated = true }
        let body = mutated ? "" : "<query xmlns='jabber:iq:roster' ver='initial'/>"
        return "<iq type='result' id='\(id)'>\(body)</iq>"
    }
}

/// Refuses every roster request.
private struct RefusedRosterResponder: LoopbackIQResponder {
    mutating func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        guard element.child(named: "query", namespace: XMPPNamespaces.roster) != nil else { return nil }
        return "<iq type='error' id='\(id)'><error type='cancel'><not-allowed xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
    }
}

/// Serves a roster holding Bob, named "Bob & Co", in Friends and Work. A roster set is recorded, then refused with
/// `rejectsSets`, or else acknowledged, pushed back and kept, so the read-back after it finds the change.
private struct GroupRosterResponder: LoopbackIQResponder {
    var rejectsSets = false
    private(set) var setGroups: [[String]] = []
    private(set) var setNames: [String?] = []
    private var groups = ["Friends", "Work"]

    init(rejectsSets: Bool = false) {
        self.rejectsSets = rejectsSets
    }

    mutating func reply(to element: DuckoXMPP.XMLElement, id: String) -> String? {
        guard let query = element.child(named: "query", namespace: XMPPNamespaces.roster) else { return nil }
        guard XMPPIQ(element: element).type == "set" else {
            return "<iq type='result' id='\(id)'><query xmlns='jabber:iq:roster' ver='v\(setGroups.count)'>\(item)</query></iq>"
        }
        let requested = query.child(named: "item")?.children(named: "group").compactMap(\.textContent) ?? []
        setGroups.append(requested)
        setNames.append(query.child(named: "item")?.attribute("name"))
        if rejectsSets {
            return "<iq type='error' id='\(id)'><error type='cancel'><not-allowed xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
        }
        groups = requested
        return "<iq type='result' id='\(id)'/><iq type='set' id='push\(setGroups.count)'><query xmlns='jabber:iq:roster' ver='v\(setGroups.count)'>\(item)</query></iq>"
    }

    private var item: String {
        "<item jid='bob@example.com' subscription='both' name='Bob &amp; Co'>" + groups.map { "<group>\($0)</group>" }.joined() + "</item>"
    }
}
