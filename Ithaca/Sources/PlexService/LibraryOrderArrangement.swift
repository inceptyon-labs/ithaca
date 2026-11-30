import Foundation

/// Pure functions that translate between the Plex account's flat
/// `pinnedSources` list and the connected servers' `/library/sections` order.
///
/// The pinned list is **account-wide**: one flat array spanning every server the
/// account can see plus the cloud providers. Ithaca is connected to several of
/// those servers at once, so the mapping is keyed on
/// (`machineIdentifier`, `directoryID`) throughout — a `directoryID` is a
/// per-server counter and keying on it alone silently aliases two servers'
/// sections onto each other.
///
/// Everything here is deliberately side-effect free so the rules stay testable
/// and readable; `LibraryOrderStore` and `PlexService+LibraryOrder` own all the
/// state and networking.
enum LibraryOrderArrangement {
    /// The order Ithaca shows libraries in, across every connected server.
    ///
    /// Sections pinned by the account come first, in the account's sidebar
    /// order; everything else keeps the order `libraries` was given in (which is
    /// server priority, then each server's own `/library/sections` order).
    ///
    /// Edge cases, all intentional:
    /// - No machine identifiers, or no pinned sources at all (fresh account,
    ///   blob missing/404, plex.tv unreachable or the blob unparseable) -> plain server
    ///   order. The blob must never be able to block the library list.
    /// - A pinned entry whose section no longer exists, or whose server is not
    ///   connected, is skipped. On write it is kept only when its server did not
    ///   participate; a stale pin of a participating server is dropped.
    /// - Duplicate pins for one section: the first one wins.
    /// - `isHidden` entries are *not* pinned to the front. A hidden library
    ///   falls through to the tail block here; `hiddenIdentities` is what
    ///   takes it off every screen but the Library Order editor.
    /// - Cloud provider entries (`machineIdentifier == "myPlex"`) are ignored
    ///   here; they are preserved on write.
    static func effectiveOrder(
        libraries: [PlexLibrary],
        pinnedSources: [PlexPinnedSource],
        machineIdentifiers: Set<String>
    ) -> [PlexLibrary] {
        guard !machineIdentifiers.isEmpty, !pinnedSources.isEmpty else {
            return libraries
        }

        var librariesByIdentity: [String: PlexLibrary] = [:]
        for library in libraries where librariesByIdentity[library.id] == nil {
            librariesByIdentity[library.id] = library
        }

        var placed: [PlexLibrary] = []
        var used: Set<String> = []

        for source in pinnedSources
        where machineIdentifiers.contains(source.machineIdentifier)
            && source.isPMSLibrary
            && !source.isHidden {
            guard let identity = identity(for: source),
                  let library = librariesByIdentity[identity],
                  !used.contains(identity) else { continue }
            placed.append(library)
            used.insert(identity)
        }

        return placed + libraries.filter { !used.contains($0.id) }
    }

    /// `PlexLibrary.id` of every section the account hid (`isHidden` on its
    /// entry). Ithaca leaves these out of Home, the library list and the
    /// recommendation pools, the way Plex's own apps leave hidden libraries
    /// off Home.
    ///
    /// A section is hidden only when it has a hidden entry and no visible one,
    /// so a duplicate visible pin wins, as it does in `effectiveOrder`. A
    /// section with no entry at all is shown: that is a library added since
    /// the account last saved its sidebar, and an account that never
    /// customized anything (or a blob that could not be read) hides nothing.
    static func hiddenIdentities(
        libraries: [PlexLibrary],
        pinnedSources: [PlexPinnedSource],
        machineIdentifiers: Set<String>
    ) -> Set<String> {
        guard !machineIdentifiers.isEmpty, !pinnedSources.isEmpty else { return [] }

        let known = Set(libraries.map(\.id))
        var hidden: Set<String> = []
        var shown: Set<String> = []
        for source in pinnedSources
        where machineIdentifiers.contains(source.machineIdentifier) && source.isPMSLibrary {
            guard let identity = identity(for: source), known.contains(identity) else { continue }
            if source.isHidden {
                hidden.insert(identity)
            } else {
                shown.insert(identity)
            }
        }
        return hidden.subtracting(shown)
    }

    /// Splices the connected servers' freshly reordered entries back into the
    /// account's full pinned list.
    ///
    /// Every participating server's entries collapse into one contiguous block
    /// placed where the *first* of them used to be — the whole point being that
    /// a cross-server order is one list, not one block per server. Entries
    /// belonging to servers that did not participate (disabled, not connected,
    /// or whose sections could not be read) and to cloud providers are copied
    /// verbatim, keep their relative order, and are never dropped or mutated: a
    /// partial write would wipe the user's Plex Web sidebar.
    static func merged(
        existing: [PlexPinnedSource],
        reordered: [PlexPinnedSource],
        machineIdentifiers: Set<String>
    ) -> [PlexPinnedSource] {
        func isParticipating(_ source: PlexPinnedSource) -> Bool {
            machineIdentifiers.contains(source.machineIdentifier) && source.isPMSLibrary
        }

        let others = existing.filter { !isParticipating($0) }

        let insertionIndex: Int
        if let firstIndex = existing.firstIndex(where: isParticipating) {
            insertionIndex = existing[..<firstIndex].filter { !isParticipating($0) }.count
        } else {
            // Nothing pinned for these servers yet: append after everything else.
            insertionIndex = others.count
        }

        return Array(others[..<insertionIndex]) + reordered + Array(others[insertionIndex...])
    }

    /// User order in, write order out.
    ///
    /// Existing entries are reused verbatim (only `title` is refreshed from the
    /// section) so unmodeled Plex fields survive; sections that were never
    /// pinned get a freshly built entry, which needs that section's own server
    /// — hence `servers`, keyed by machine identifier.
    ///
    /// A section whose server is missing from `servers` is skipped rather than
    /// guessed at: writing it under the wrong machine identifier would move a
    /// different server's library in every Plex client.
    ///
    /// Every section in `hidden` is written with `isHidden` set and every other
    /// one with it cleared, so `hidden` must carry the libraries hidden in
    /// another Plex client too (the editor starts from `hiddenIdentities`), or
    /// the write would show them again. Hidden entries are stable-moved to the
    /// end of the block, which keeps the write idempotent with
    /// `effectiveOrder`: hidden libraries sort after the visible ones there.
    static func writeOrder(
        userOrder: [PlexLibrary],
        hidden: Set<String>,
        existing: [PlexPinnedSource],
        servers: [String: PlexServer]
    ) -> [PlexPinnedSource] {
        var existingByIdentity: [String: PlexPinnedSource] = [:]
        for source in existing
        where servers[source.machineIdentifier] != nil && source.isPMSLibrary {
            guard let identity = identity(for: source),
                  existingByIdentity[identity] == nil else { continue }
            existingByIdentity[identity] = source
        }

        var seen: Set<String> = []
        var mapped: [PlexPinnedSource] = []
        for library in userOrder {
            guard let serverID = library.serverID, let server = servers[serverID] else { continue }
            guard seen.insert(library.id).inserted else { continue }
            let source = existingByIdentity[library.id]?.updatingTitle(library.title)
                ?? PlexPinnedSource.make(library: library, server: server)
            mapped.append(source.settingHidden(hidden.contains(library.id)))
        }

        return mapped.filter { !$0.isHidden } + mapped.filter(\.isHidden)
    }

    /// The `(machineIdentifier, directoryID)` pair a pinned entry points at, in
    /// the same shape as `PlexLibrary.id`.
    private static func identity(for source: PlexPinnedSource) -> String? {
        guard let directoryID = source.directoryID else { return nil }
        return "\(source.machineIdentifier)|\(directoryID)"
    }
}
