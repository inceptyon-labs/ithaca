import Foundation

/// Regroups the rows of `GET /hubs` client-side so Home follows the account's
/// library order.
///
/// PMS returns hubs grouped by library section in its own order and offers no
/// way to ask for a different one (`pinnedContentDirectoryID` is not honoured by
/// shipping servers), so Ithaca permutes the rows itself.
enum HomeHubArrangement {
    /// Orders `hubs` by `libraryOrder`, a list of `PlexLibrary.id`
    /// (`"<serverID>|<key>"`) in effective order.
    ///
    /// The id, not the bare section key: section keys are per-server counters,
    /// so with two servers connected "3" means a different library on each and
    /// keying on it alone would drop one server's rows into the other's block.
    /// A merged row is placed by its representative source — the highest
    /// priority server that contributed to it.
    ///
    /// Layout: global rows (hubs with no resolvable section, e.g. Continue
    /// Watching) keep their server order and stay first; then one contiguous
    /// block per library in `libraryOrder`, each block keeping the server's
    /// row order inside it; then any hub whose section is not in `libraryOrder`
    /// at all, in server order.
    ///
    /// `libraryOrder` must be the effective order of *every* section, including
    /// music and photo libraries that Ithaca itself never lists — otherwise their
    /// hubs would be shuffled into the unknown tail. Build it from the
    /// unfiltered `/library/sections` result.
    ///
    /// Filter hubs (`HomeHubFilter`) before arranging. The result is a pure
    /// permutation: no hub is added, dropped, or modified, so an empty
    /// `libraryOrder` simply returns the input untouched.
    static func arrange(hubs: [PlexHub], libraryOrder: [String], libraries: [PlexLibrary] = []) -> [PlexHub] {
        guard !libraryOrder.isEmpty else { return hubs }

        var rank: [String: Int] = [:]
        for (index, key) in libraryOrder.enumerated() where rank[key] == nil {
            rank[key] = index
        }

        var global: [PlexHub] = []
        var buckets: [[PlexHub]] = Array(repeating: [], count: libraryOrder.count)
        var unknown: [PlexHub] = []

        for hub in hubs {
            guard let libraryID = libraryID(for: hub, libraries: libraries) else {
                global.append(hub)
                continue
            }
            if let index = rank[libraryID] {
                buckets[index].append(hub)
            } else {
                unknown.append(hub)
            }
        }

        return global + buckets.flatMap { $0 } + unknown
    }

    /// Takes the libraries the account hid off Home, as Plex's own apps do.
    /// `hidden` holds `PlexLibrary.id`s (`LibraryOrderStore.hiddenSectionIdentities`).
    ///
    /// Items from a hidden section leave every row, merged and global rows
    /// included, and a row left with nothing goes. A row whose items carry no
    /// section but which is scoped to a hidden library goes as a whole.
    static func removingHiddenLibraries(
        from hubs: [PlexHub],
        hidden: Set<String>,
        libraries: [PlexLibrary] = []
    ) -> [PlexHub] {
        guard !hidden.isEmpty else { return hubs }

        return hubs.compactMap { hub in
            let items = hub.items.filter { !isInHiddenLibrary($0, hidden: hidden) }
            if items.count < hub.items.count {
                return items.isEmpty ? nil : hub.replacingItems(items)
            }
            if let libraryID = libraryID(for: hub, libraries: libraries), hidden.contains(libraryID) {
                return nil
            }
            return hub
        }
    }

    /// True when `item` comes from a section in `hidden`.
    static func isInHiddenLibrary(_ item: PlexItem, hidden: Set<String>) -> Bool {
        guard !hidden.isEmpty,
              let serverID = item.serverID,
              let sectionID = item.librarySectionID else { return false }
        return hidden.contains("\(serverID)|\(sectionID)")
    }

    /// Prefer Plex's section metadata. For unscoped library rows, inspect only
    /// the representative server's items: merged rows can contain other servers'
    /// section keys. Never guess between several libraries of the same type.
    private static func libraryID(for hub: PlexHub, libraries: [PlexLibrary]) -> String? {
        if let libraryID = hub.representativeLibraryID { return libraryID }
        let identifier = hub.hubIdentifier?.lowercased() ?? ""
        guard !HomeHubFilter.shouldHide(hub: hub), hub.type != "mixed",
              !identifier.hasPrefix("home.continue"),
              !identifier.hasPrefix("home.ondeck") else { return nil }

        let fields = [hub.hubIdentifier, hub.key].compactMap { $0?.lowercased() }
        let isRecentlyAdded = fields.contains { $0.contains("recentlyadded") }
        let isLibraryRow = isRecentlyAdded || hub.librarySectionTitle?.nilIfEmpty != nil ||
            ["movie.", "tv.", "show.", "season.", "episode.", "library."].contains { identifier.hasPrefix($0) }
        guard isLibraryRow else { return nil }

        let items = hub.items.filter { $0.serverID == hub.representativeServerID }
        let sectionIDs = Set(items.compactMap(\.librarySectionID))
        if sectionIDs.count == 1, let sectionID = sectionIDs.first {
            return hub.representativeServerID.map { "\($0)|\(sectionID)" } ?? sectionID
        }
        guard sectionIDs.isEmpty else { return nil }

        // Older PMS also has type-wide Recently Added hubs without section
        // metadata. A unique matching library on that server is unambiguous.
        guard isRecentlyAdded else { return nil }
        let type: PlexLibraryType?
        switch hub.type {
        case "movie": type = items.isAllClips ? .video : .movie
        case "show", "season", "episode": type = .show
        case "clip": type = .video
        default: type = nil
        }
        guard let type else { return nil }
        let candidates = libraries.filter {
            $0.serverID == hub.representativeServerID && $0.libraryType == type
        }
        return candidates.count == 1 ? candidates.first?.id : nil
    }
}
