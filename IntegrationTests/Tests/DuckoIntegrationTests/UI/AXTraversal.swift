/// Synchronous tree walks keep platform handles in their caller's isolation domain. Each walk visits a node once, so an
/// accessibility tree that loops back on itself ends the walk instead of growing its stack without end.
enum AXTraversal {
    static func first<Node: Hashable>(in root: Node, children: (Node) -> [Node]?, matching: (Node) -> Bool) -> Node? {
        var stack = [root]
        var seen: Set<Node> = []
        while let node = stack.popLast() {
            guard seen.insert(node).inserted else { continue }
            if matching(node) { return node }
            if let descendants = children(node) { stack.append(contentsOf: descendants.reversed()) }
        }
        return nil
    }

    static func postorder<Node: Hashable>(in root: Node, children: (Node) -> [Node]?, visit: (Node) -> Void) {
        var stack = [(node: root, expanded: false)]
        var seen: Set<Node> = []
        while let entry = stack.popLast() {
            if entry.expanded {
                visit(entry.node)
            } else if seen.insert(entry.node).inserted {
                stack.append((entry.node, true))
                if let descendants = children(entry.node) {
                    stack.append(contentsOf: descendants.reversed().map { ($0, false) })
                }
            }
        }
    }
}
