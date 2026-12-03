import Foundation
import OSLog

private let watchedFanOutLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Ithaca",
    category: "WatchedFanOut"
)

extension PlexService {
    /// Marks an item watched or unwatched on every connected server that is
    /// known to hold the same content.
    ///
    /// Playback reporting stays on the one server the session streams from — a
    /// timeline is about a file. An explicit "Mark as Watched" is not: the user
    /// is saying they have seen the content, and leaving the other copies
    /// behind is what makes the item reappear in a merged Continue Watching row
    /// or an Up Next shelf fed by another server.
    ///
    /// The requested instance decides the outcome: its failure is thrown so the
    /// caller can surface it. The other copies are best effort — a server that
    /// refuses must not make the action look like it failed.
    func setWatchedAcrossServers(_ watched: Bool, id: PlexItemID) async throws {
        try await setWatched(watched, ratingKey: id.ratingKey, serverID: id.serverID)
        // What the viewer has seen is taste too (`TasteRecommender`). Bumped
        // once every copy is written.
        defer { tasteRevision += 1 }

        for instance in alternates.instances(of: id) {
            guard let serverID = instance.serverID,
                  // Never twice on one server: a same-server "alternate" is a
                  // different item that only shares a weak content key.
                  serverID != id.serverID,
                  pool.connection(for: serverID) != nil else {
                continue
            }

            do {
                try await setWatched(watched, ratingKey: instance.ratingKey, serverID: serverID)
            } catch {
                watchedFanOutLogger.notice(
                    "Could not mark \(instance.storageKey, privacy: .public) as \(watched ? "watched" : "unwatched", privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// Removes an item from Continue Watching on every connected server that
    /// holds a copy. The row shows one copy of a title that may be in progress
    /// on several servers; dismissing it is about the content, so a copy left
    /// behind would bring it back from another server on the next load. Every
    /// copy is tried, and the first failure is thrown afterwards.
    ///
    /// Plex takes an episode's whole show off Continue Watching, but its
    /// `/hubs` keep listing it for a few seconds (about 6 s measured), so a
    /// reload right after would put it back. Once removed, the show or movie
    /// stays off every Continue Watching row here until it is played again
    /// (`isRemovedFromContinueWatching`).
    func removeFromContinueWatchingAcrossServers(_ item: PlexItem) async throws {
        var failure: (any Error)?
        for target in alternates.instances(of: item.id) where pool.connection(for: target.serverID) != nil {
            do {
                try await removeFromContinueWatching(ratingKey: target.ratingKey, serverID: target.serverID)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        if continueWatchingRemovals.profileID != activeProfileID {
            continueWatchingRemovals = (activeProfileID, [])
        }
        continueWatchingRemovals.keys.insert(ContinueWatchingRemoval(item: item))
    }

    /// Whether the item's show or movie was removed from Continue Watching
    /// this session and not played since.
    func isRemovedFromContinueWatching(_ item: PlexItem) -> Bool {
        continueWatchingRemovals.profileID == activeProfileID
            && continueWatchingRemovals.keys.contains(ContinueWatchingRemoval(item: item))
    }

    /// Playing a removed show or movie again puts it back, as Plex does.
    func restoreToContinueWatching(_ details: PlexMediaDetails) {
        let key = ContinueWatchingRemoval(type: details.type, showTitle: details.grandparentTitle, contentKey: details.contentKey)
        if continueWatchingRemovals.keys.contains(key) {
            continueWatchingRemovals.keys.remove(key)
        }
    }
}

/// What a Continue Watching removal covers: an episode's whole show (by its
/// title, which every server's copy shares), or one movie or video.
enum ContinueWatchingRemoval: Hashable {
    case show(String)
    case title(PlexContentKey)

    init(type: PlexMediaType, showTitle: String?, contentKey: PlexContentKey) {
        if type == .episode, let showTitle = showTitle?.nilIfEmpty {
            self = .show(showTitle.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
        } else {
            self = .title(contentKey)
        }
    }

    init(item: PlexItem) {
        self.init(type: item.type, showTitle: item.grandparentTitle, contentKey: item.contentKey)
    }
}
