import Testing
@testable import ASDCore

@Suite("Hierarchy")
struct HierarchyTests {

    private struct Item: HierarchyItem, Equatable {
        var id: String
        var parentID: String?
    }

    @Test("items with no parent are the roots, in the order given")
    func rootsKeepOrder() {
        let tree = Hierarchy.build([Item(id: "a"), Item(id: "b"), Item(id: "c")])

        #expect(tree.map(\.id) == ["a", "b", "c"])
        #expect(tree.allSatisfy { $0.children.isEmpty })
    }

    @Test("children hang off their parent and carry their depth")
    func nestsChildren() {
        let tree = Hierarchy.build([
            Item(id: "a"),
            Item(id: "a1", parentID: "a"),
            Item(id: "a1x", parentID: "a1"),
        ])

        #expect(tree.map(\.id) == ["a"])
        #expect(tree[0].children.map(\.id) == ["a1"])
        #expect(tree[0].children[0].children.map(\.id) == ["a1x"])
        #expect(tree.flatMap(\.flattened).map(\.depth) == [0, 1, 2])
    }

    // A row that exists but is drawn nowhere is unreachable: the user cannot move it, rename it
    // or delete it. Surfacing it at the root is always better than losing it.
    @Test("an item whose parent is missing surfaces at the root rather than vanishing")
    func orphanSurfacesAtRoot() {
        let tree = Hierarchy.build([Item(id: "a"), Item(id: "lost", parentID: "ghost")])

        #expect(tree.map(\.id) == ["a", "lost"])
    }

    @Test("a parent cycle surfaces at the root instead of hanging the build")
    func cycleSurfacesAtRoot() {
        let tree = Hierarchy.build([
            Item(id: "a", parentID: "b"),
            Item(id: "b", parentID: "a"),
            Item(id: "under-a", parentID: "a"),
        ])

        #expect(Set(tree.map(\.id)) == ["a", "b"])
        let a = try! #require(tree.first { $0.id == "a" })
        #expect(a.children.map(\.id) == ["under-a"])
    }

    @Test("every item reaches the tree exactly once")
    func losesNothingAndDuplicatesNothing() {
        let items = [
            Item(id: "a"),
            Item(id: "a1", parentID: "a"),
            Item(id: "b", parentID: "cycle-2"),
            Item(id: "cycle-1", parentID: "cycle-2"),
            Item(id: "cycle-2", parentID: "cycle-1"),
            Item(id: "orphan", parentID: "ghost"),
        ]

        let flat = Hierarchy.build(items).flatMap(\.flattened).map(\.id)

        #expect(flat.sorted() == items.map(\.id).sorted())
    }

    @Test("descendants are the whole subtree, not just the immediate children")
    func descendantsAreTransitive() {
        let items = [
            Item(id: "a"),
            Item(id: "a1", parentID: "a"),
            Item(id: "a1x", parentID: "a1"),
            Item(id: "b"),
        ]

        #expect(Hierarchy.descendants(of: "a", in: items) == ["a1", "a1x"])
        #expect(Hierarchy.descendants(of: "b", in: items).isEmpty)
    }

    @Test("a note cannot be moved under itself or under its own descendant")
    func reparentRejectsCycles() {
        let items = [
            Item(id: "a"),
            Item(id: "a1", parentID: "a"),
            Item(id: "a1x", parentID: "a1"),
            Item(id: "b"),
        ]

        #expect(!Hierarchy.canReparent("a", under: "a", in: items))
        #expect(!Hierarchy.canReparent("a", under: "a1", in: items))
        #expect(!Hierarchy.canReparent("a", under: "a1x", in: items))
        #expect(Hierarchy.canReparent("a", under: "b", in: items))
        #expect(Hierarchy.canReparent("a", under: nil, in: items))
    }

    @Test("moving under a parent that is not there is refused, not silently rooted")
    func reparentRejectsUnknownParent() {
        #expect(!Hierarchy.canReparent("a", under: "ghost", in: [Item(id: "a")]))
    }

    @Test("a leaf reports no outline children, so it grows no disclosure triangle")
    func leavesHaveNilOutlineChildren() {
        let tree = Hierarchy.build([Item(id: "a"), Item(id: "a1", parentID: "a")])

        #expect(tree[0].outlineChildren?.count == 1)
        #expect(tree[0].children[0].outlineChildren == nil)
    }
}
