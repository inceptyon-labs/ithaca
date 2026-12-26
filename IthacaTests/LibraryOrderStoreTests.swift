import Testing
@testable import Ithaca

/// The Library Order editor may only list libraries while the account order is
/// readable: its write replaces that order.
@MainActor
@Suite("Library order store")
struct LibraryOrderStoreTests {
    @Test("A failed plex.tv read is not a readable order")
    func failedRead() {
        let store = LibraryOrderStore()
        #expect(!store.isOrderReadable)
        store.finishLoading(experience: nil, identity: "a|1")
        #expect(store.state == .loaded)
        #expect(!store.isOrderReadable)
        store.apply(experience: .neverCustomized, identity: "a|1")
        #expect(store.isOrderReadable)
    }

    @Test("After an invalidation the order is unreadable until the next load ends")
    func invalidation() {
        let store = LibraryOrderStore()
        store.finishLoading(experience: .neverCustomized, identity: "a|1")
        #expect(store.isOrderReadable)
        store.invalidate()
        store.beginLoading(serverOrder: ["a"])
        #expect(!store.isOrderReadable)
        store.finishLoading(experience: .neverCustomized, identity: "a|2")
        #expect(store.isOrderReadable)
    }
}
