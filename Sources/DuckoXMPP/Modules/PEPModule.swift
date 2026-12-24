import Logging
import struct os.OSAllocatedUnfairLock

private let log = Logger(label: "im.ducko.xmpp.pep")

/// A publish-options form's `FORM_TYPE` (XEP-0060 §7.1.5). Prosody and other servers silently drop the whole form without
/// it, leaving the node with default access instead of the requested configuration.
private let publishOptionsFormType = DataFormField(variable: "FORM_TYPE", type: "hidden", values: [XMPPNamespaces.pubsubPublishOptions])
private let nodeConfigFormType = DataFormField(variable: "FORM_TYPE", type: "hidden", values: [XMPPNamespaces.pubsubNodeConfig])

/// Implements XEP-0163 Personal Eventing Protocol — publish, retrieve,
/// retract PEP items and dispatch incoming PEP notifications.
public final class PEPModule: XMPPModule, Sendable {
    // MARK: - State

    private struct State {
        var context: ModuleContext?
        var notifyNodes: Set<String> = []
    }

    private let state: OSAllocatedUnfairLock<State>

    public var features: [String] {
        let nodes = state.withLock { $0.notifyNodes }
        return nodes.map { $0 + "+notify" }.sorted()
    }

    public init() {
        self.state = OSAllocatedUnfairLock(initialState: State())
    }

    public func setUp(_ context: ModuleContext) {
        state.withLock { $0.context = context }
    }

    // MARK: - Notify Interest

    /// Registers interest in PEP notifications for a node namespace.
    /// Call before registering the module with the client so the `+notify`
    /// feature is included in the entity capabilities hash.
    public func registerNotifyInterest(_ namespace: String) {
        _ = state.withLock { $0.notifyNodes.insert(namespace) }
    }

    /// Removes interest in PEP notifications for a node namespace.
    public func unregisterNotifyInterest(_ namespace: String) {
        _ = state.withLock { $0.notifyNodes.remove(namespace) }
    }

    // MARK: - Public API

    /// Publishes an item to a PEP node. `options` are the publish-options fields, without the `FORM_TYPE` the module
    /// adds. When the node's configuration conflicts with them, reconfigures the node to match and publishes once more
    /// (XEP-0060 §8.2).
    public func publishItem(
        node: String,
        itemID: String,
        payload: XMLElement,
        options: [DataFormField]? = nil
    ) async throws {
        assert(options?.contains { $0.variable == "FORM_TYPE" } != true, "PEPModule adds the publish-options FORM_TYPE itself")
        guard let context = state.withLock({ $0.context }) else { return }

        do {
            _ = try await context.sendIQ(makePublishIQ(node: node, itemID: itemID, payload: payload, options: options, context: context))
        } catch let error as XMPPStanzaError {
            guard let options, error.isPublishOptionsConflict else { throw error }
            try await configureNode(node: node, fields: options, context: context)
            log.info("Reconfigured PEP node \(node) to match its publish options")
            _ = try await context.sendIQ(makePublishIQ(node: node, itemID: itemID, payload: payload, options: options, context: context))
        }
    }

    /// Retrieves items from a PEP node.
    public func retrieveItems(
        node: String,
        from jid: BareJID? = nil,
        itemID: String? = nil,
        maxItems: Int? = nil
    ) async throws -> [PEPItem] {
        guard let context = state.withLock({ $0.context }) else { return [] }

        let to: JID? = jid.map { .bare($0) }
        var iq = XMPPIQ(type: .get, to: to, id: context.generateID())
        var pubsub = XMLElement(name: "pubsub", namespace: XMPPNamespaces.pubsub)

        var attrs: [String: String] = ["node": node]
        if let maxItems {
            attrs["max_items"] = "\(maxItems)"
        }
        var items = XMLElement(name: "items", attributes: attrs)
        if let itemID {
            items.addChild(XMLElement(name: "item", attributes: ["id": itemID]))
        }
        pubsub.addChild(items)
        iq.element.addChild(pubsub)

        guard let result = try await context.sendIQ(iq), let itemsElement = result.child(named: "items") else { return [] }
        return parsePublishedItems(itemsElement)
    }

    /// Retracts an item from a PEP node. With `notify`, the server tells the node's subscribers about the retraction.
    public func retractItem(node: String, itemID: String, notify: Bool = false) async throws {
        guard let context = state.withLock({ $0.context }) else { return }

        var iq = XMPPIQ(type: .set, id: context.generateID())
        var pubsub = XMLElement(name: "pubsub", namespace: XMPPNamespaces.pubsub)

        var attrs = ["node": node]
        if notify {
            attrs["notify"] = "true"
        }
        var retract = XMLElement(name: "retract", attributes: attrs)
        let item = XMLElement(name: "item", attributes: ["id": itemID])
        retract.addChild(item)
        pubsub.addChild(retract)
        iq.element.addChild(pubsub)

        _ = try await context.sendIQ(iq)
    }

    /// Deletes a PEP node with everything published to it (XEP-0060 §8.4).
    public func deleteNode(_ node: String) async throws {
        guard let context = state.withLock({ $0.context }) else { return }

        var iq = XMPPIQ(type: .set, id: context.generateID())
        var pubsub = XMLElement(name: "pubsub", namespace: XMPPNamespaces.pubsubOwner)
        pubsub.addChild(XMLElement(name: "delete", attributes: ["node": node]))
        iq.element.addChild(pubsub)

        _ = try await context.sendIQ(iq)
    }

    // MARK: - Publishing

    private func makePublishIQ(
        node: String,
        itemID: String,
        payload: XMLElement,
        options: [DataFormField]?,
        context: ModuleContext
    ) -> XMPPIQ {
        var iq = XMPPIQ(type: .set, id: context.generateID())
        var pubsub = XMLElement(name: "pubsub", namespace: XMPPNamespaces.pubsub)

        var publish = XMLElement(name: "publish", attributes: ["node": node])
        var item = XMLElement(name: "item", attributes: ["id": itemID])
        item.addChild(payload)
        publish.addChild(item)
        pubsub.addChild(publish)

        if let options {
            var publishOptions = XMLElement(name: "publish-options")
            publishOptions.addChild(buildSubmitForm([publishOptionsFormType] + options))
            pubsub.addChild(publishOptions)
        }

        iq.element.addChild(pubsub)
        return iq
    }

    /// Submits `fields` as the node's configuration via XEP-0060 §8.2 (`pubsub#owner`). Fields left out keep their
    /// current values.
    private func configureNode(node: String, fields: [DataFormField], context: ModuleContext) async throws {
        var iq = XMPPIQ(type: .set, id: context.generateID())
        var pubsub = XMLElement(name: "pubsub", namespace: XMPPNamespaces.pubsubOwner)

        var configure = XMLElement(name: "configure", attributes: ["node": node])
        configure.addChild(buildSubmitForm([nodeConfigFormType] + fields))
        pubsub.addChild(configure)
        iq.element.addChild(pubsub)

        _ = try await context.sendIQ(iq)
    }

    // MARK: - Message Handling

    public func handleMessage(_ message: XMPPMessage) throws {
        guard let event = message.element.child(named: "event", namespace: XMPPNamespaces.pubsubEvent),
              let itemsElement = event.child(named: "items"),
              let node = itemsElement.attribute("node") else {
            return
        }

        let (registeredNodes, context) = state.withLock { ($0.notifyNodes, $0.context) }
        // A notification comes from the publisher's bare JID (XEP-0163), so any other sender publishes nothing.
        guard registeredNodes.contains(node), let context,
              let from = message.bareSender(orOwn: context.connectedJID()?.bareJID) else { return }

        let (published, retracted) = parseItems(itemsElement)

        if !published.isEmpty {
            context.emitEvent(.pepItemsPublished(from: from, node: node, items: published))
        }
        if !retracted.isEmpty {
            context.emitEvent(.pepItemsRetracted(from: from, node: node, itemIDs: retracted))
        }
    }

    // MARK: - Parsing

    private func parseItems(_ itemsElement: XMLElement) -> (published: [PEPItem], retracted: [String]) {
        let published = parsePublishedItems(itemsElement)

        let retracted = itemsElement.children(named: "retract").compactMap { retractElement in
            retractElement.attribute("id")
        }

        return (published, retracted)
    }

    private func parsePublishedItems(_ itemsElement: XMLElement) -> [PEPItem] {
        itemsElement.children(named: "item").compactMap { itemElement in
            guard let id = itemElement.attribute("id") else { return nil }
            for case let .element(payload) in itemElement.children {
                return PEPItem(id: id, payload: payload)
            }
            return nil
        }
    }
}

public extension ServiceDiscoveryModule.InfoResult {
    /// Whether the account whose disco#info this is can publish to its PEP service (XEP-0163 §6.1).
    var supportsPEPPublishing: Bool {
        identities.contains { $0.category == "pubsub" && $0.type == "pep" }
            && features.contains(XMPPNamespaces.pubsubPublish)
    }

    /// Whether the account whose disco#info this is may keep private data in PEP: XEP-0223 §5 requires the server
    /// to offer PEP and publish-options, which is what keeps the data private.
    var supportsPrivatePEPStorage: Bool {
        identities.contains { $0.category == "pubsub" && $0.type == "pep" }
            && features.contains(XMPPNamespaces.pubsubPublishOptions)
    }
}
