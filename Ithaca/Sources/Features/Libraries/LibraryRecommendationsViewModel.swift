import Foundation
import OSLog
import SwiftUI

private let libraryRecommendationsLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Ithaca",
    category: "LibraryRecommendations"
)

/// One channel row plus the library it belongs to, so "Show All" opens that
/// library's collection rather than whichever library happened to be first.
struct LibraryChannelRow: Identifiable, Sendable {
    let library: PlexLibrary
    let shelf: LibraryVideoChannelShelf

    var id: String { "\(library.id)|\(shelf.id)" }
}

private struct LibraryHubsUnavailableError: LocalizedError {
    var errorDescription: String? { "Couldn't load recommendations from your server." }
}

/// The recommendations screen for one library **or for every library of one
/// type**, across servers.
///
/// A type tab (Movies, TV Shows, Videos) lands here with all of that type's
/// libraries: their hub rows are merged the same way Home merges `/hubs`, so
/// "Recently Added" is one row spanning both servers instead of two rows the
/// user has to compare. With a single library nothing is merged and the screen
/// behaves exactly as it did before.
@MainActor
@Observable
final class LibraryRecommendationsViewModel {
    private var maxRecentlyAddedItems = 10

    /// Every library this screen covers, in the account's order. Never empty.
    private(set) var libraries: [PlexLibrary]

    /// The library that stands in for the screen: its type drives the layout
    /// and it is what a single-library screen browses into.
    var library: PlexLibrary { libraries[0] }

    var isMultiLibrary: Bool { libraries.count > 1 }

    private(set) var hubs: [PlexHub] = []
    private(set) var personalizedShelves: [LibraryPersonalizedShelf] = []
    private(set) var channelShelves: [LibraryChannelRow] = []
    private(set) var rediscoverItems: [PlexItem] = []
    /// Movie libraries: the newest titles with a 4K file, across libraries.
    private(set) var fourKItems: [PlexItem] = []
    /// The library the 4K row's "Show All" opens: only when every title in it
    /// came from one library.
    private(set) var fourKShowAllLibrary: PlexLibrary?
    /// Continue Watching as the servers last sent it.
    private var loadedContinueWatching: [PlexItem] = []
    /// Without what was removed this session, here or on another screen
    /// (`PlexService.isRemovedFromContinueWatching`).
    var continueWatching: [PlexItem] {
        loadedContinueWatching.filter { !plexService.isRemovedFromContinueWatching($0) }
    }
    private(set) var continueWatchingTitle = "Continue Watching"
    private(set) var isLoading = false
    private(set) var hasLoadedOnce = false
    private(set) var error: String?
    /// A failed action (Mark Watched and the like). Shown as an alert, because
    /// `error` only shows while the screen has no content.
    var actionError: String?

    private let plexService: PlexService

    /// Bumped by every load. A load that is overtaken — a second server
    /// connects, or the user marks something watched mid-load — must not
    /// publish its older result over the newer one.
    private var loadGeneration = 0

    /// The running load, owned here rather than by whichever view asked for it.
    /// See `load(maxRecentlyAddedItems:)`.
    private var loadTask: Task<Void, Never>?

    convenience init(library: PlexLibrary, plexService: PlexService) {
        self.init(libraries: [library], plexService: plexService)
    }

    init(libraries: [PlexLibrary], plexService: PlexService) {
        precondition(!libraries.isEmpty, "A recommendations screen needs at least one library")
        self.libraries = libraries
        self.plexService = plexService
    }

    /// Set when a library left the screen: its rows must not survive the next
    /// load, even one that comes back empty or fails.
    private var dropsContentOnNextLoad = false

    /// Swaps the covered libraries when a server's libraries arrive or leave,
    /// keeping what is on screen until the next `load` replaces it.
    func update(libraries newLibraries: [PlexLibrary]) {
        guard !newLibraries.isEmpty, newLibraries.map(\.id) != libraries.map(\.id) else { return }
        if !Set(libraries.map(\.id)).isSubset(of: newLibraries.map(\.id)) {
            dropsContentOnNextLoad = true
        }
        libraries = newLibraries
    }

    var isVideoLibrary: Bool {
        library.libraryType == .video
    }

    var hasAnyContent: Bool {
        !hubs.isEmpty ||
        !personalizedShelves.isEmpty ||
        !channelShelves.isEmpty ||
        !rediscoverItems.isEmpty ||
        !fourKItems.isEmpty ||
        !continueWatching.isEmpty
    }

    /// The one way this screen loads: first appearance and pull-to-refresh both
    /// land here.
    ///
    /// The work runs in an unstructured task owned by the view model and this
    /// method only awaits its value, so cancelling the caller never cancels the
    /// load. `.refreshable` hands its action a task SwiftUI is free to cancel,
    /// and every fetch below swallows its error (`try?`) — a cancelled load
    /// would therefore look exactly like "every library answered with nothing"
    /// and publish a blank screen over good content.
    func load(maxRecentlyAddedItems: Int? = nil) async {
        if let maxRecentlyAddedItems {
            self.maxRecentlyAddedItems = maxRecentlyAddedItems
        }

        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await performLoad(generation: generation)
        }
        loadTask = task
        await task.value
    }

    private func performLoad(generation: Int) async {
        // After a library left, this load replaces the screen like a first load.
        let dropsContent = dropsContentOnNextLoad
        let isInitialLoad = !hasAnyContent || dropsContent

        if isInitialLoad {
            isLoading = true
            error = nil
        }

        do {
            if isVideoLibrary {
                try await loadVideoLibraryContent(isInitialLoad: isInitialLoad, generation: generation)
            } else {
                try await loadStandardLibraryContent(isInitialLoad: isInitialLoad, generation: generation)
            }

            guard !Task.isCancelled, generation == loadGeneration else { return }
            if dropsContent { dropsContentOnNextLoad = false }
            error = nil
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            if dropsContent {
                dropsContentOnNextLoad = false
                hubs = []
                personalizedShelves = []
                channelShelves = []
                rediscoverItems = []
                fourKItems = []
                fourKShowAllLibrary = nil
                loadedContinueWatching = []
            }
            if isInitialLoad {
                self.error = error.localizedDescription
            }
        }

        hasLoadedOnce = true
        isLoading = false
    }

    /// Movie/show libraries: Plex hubs plus genre-engine personalized shelves.
    private func loadStandardLibraryContent(isInitialLoad: Bool, generation: Int) async throws {
        async let fetchedHubsTask = fetchLibraryHubs()
        async let personalizedShelvesTask = loadPersonalizedShelves()
        async let fourKTask = loadFourKShelf()

        let fetched = await fetchedHubsTask
        let processedHubs = await processHubs(fetched.hubs)
        let recommendationResult = await personalizedShelvesTask
        let filteredPersonalizedShelves = filterPersonalizedShelves(
            recommendationResult.shelves,
            excluding: processedHubs.continueWatching
        )
        let fourK = await fourKTask

        if filteredPersonalizedShelves.isEmpty {
            libraryRecommendationsLogger.debug("\(recommendationResult.diagnostics.summary, privacy: .public)")
        }

        guard !Task.isCancelled, generation == loadGeneration else { return }

        if isInitialLoad, fetched.allFailed,
           processedHubs.hubs.isEmpty, filteredPersonalizedShelves.isEmpty, fourK.items.isEmpty {
            throw LibraryHubsUnavailableError()
        }

        // A refresh that came back with nothing is a failed refresh, not an
        // emptied library: keep what is on screen rather than blanking it.
        guard isInitialLoad
            || !processedHubs.hubs.isEmpty
            || !processedHubs.continueWatching.isEmpty
            || !filteredPersonalizedShelves.isEmpty
            || !fourK.items.isEmpty else {
            return
        }

        apply(isInitialLoad: isInitialLoad) {
            self.hubs = processedHubs.hubs
            self.personalizedShelves = filteredPersonalizedShelves
            self.channelShelves = []
            self.rediscoverItems = []
            self.fourKItems = fourK.items
            self.fourKShowAllLibrary = fourK.showAllLibrary
            self.loadedContinueWatching = processedHubs.continueWatching
            self.continueWatchingTitle = processedHubs.continueWatchingTitle
        }
    }

    /// Video libraries skip the genre recommendation engine entirely (its
    /// history/genre scoring is expensive and meaningless for clips) and load
    /// channel rows plus a seeded Rediscover row instead.
    private func loadVideoLibraryContent(isInitialLoad: Bool, generation: Int) async throws {
        async let fetchedHubsTask = fetchLibraryHubs()
        async let videoShelvesTask = loadVideoShelves()

        let fetched = await fetchedHubsTask
        let processedHubs = await processHubs(fetched.hubs)
        let videoShelves = await videoShelvesTask

        guard !Task.isCancelled, generation == loadGeneration else { return }

        if isInitialLoad, fetched.allFailed,
           processedHubs.hubs.isEmpty, videoShelves.channelShelves.isEmpty,
           videoShelves.rediscoverItems.isEmpty {
            throw LibraryHubsUnavailableError()
        }

        // Same rule as above: an empty answer on a refresh keeps the screen.
        guard isInitialLoad
            || !processedHubs.hubs.isEmpty
            || !processedHubs.continueWatching.isEmpty
            || !videoShelves.channelShelves.isEmpty
            || !videoShelves.rediscoverItems.isEmpty else {
            return
        }

        apply(isInitialLoad: isInitialLoad) {
            self.hubs = processedHubs.hubs
            self.personalizedShelves = []
            self.channelShelves = videoShelves.channelShelves
            self.rediscoverItems = videoShelves.rediscoverItems
            self.fourKItems = []
            self.fourKShowAllLibrary = nil
            self.loadedContinueWatching = processedHubs.continueWatching
            self.continueWatchingTitle = processedHubs.continueWatchingTitle
        }
    }

    private var hubFetchCount: Int {
        max(maxRecentlyAddedItems, 12)
    }

    /// `/hubs/sections/{id}` for every library this screen covers, all at once,
    /// each routed to its own server. A library that fails contributes nothing
    /// rather than failing the screen; `allFailed` lets an initial load that got
    /// nothing from any library show Retry instead of an empty state.
    private func fetchLibraryHubs() async -> (hubs: [[PlexHub]], allFailed: Bool) {
        let service = plexService
        let count = hubFetchCount
        let libraries = self.libraries

        return await withTaskGroup(of: (Int, [PlexHub]?).self) { group in
            for (index, library) in libraries.enumerated() {
                group.addTask {
                    let hubs = try? await service.getLibraryHubs(
                        sectionId: library.key,
                        count: count,
                        serverID: library.serverID
                    )
                    return (index, hubs)
                }
            }

            var results: [(Int, [PlexHub]?)] = []
            for await result in group {
                results.append(result)
            }
            let ordered = results.sorted { $0.0 < $1.0 }.map(\.1)
            return (ordered.map { $0 ?? [] }, ordered.allSatisfy { $0 == nil })
        }
    }

    /// The newest titles with a 4K file (Plex's `resolution=4k` filter), from
    /// every movie library this screen covers, merged. A Plex item holding both
    /// a 1080p and a 4K file counts. Show libraries have no such row: Plex
    /// filters a show section by the show, not its episodes' files.
    private func loadFourKShelf() async -> (items: [PlexItem], showAllLibrary: PlexLibrary?) {
        guard library.libraryType == .movie else { return ([], nil) }

        let service = plexService
        let count = maxRecentlyAddedItems
        let libraries = self.libraries
        let filter = LibraryResolutionFilter.fourK

        let lists = await withTaskGroup(of: (Int, [PlexItem]).self) { group in
            for (index, library) in libraries.enumerated() {
                group.addTask {
                    let items = (try? await service.getLibraryItems(
                        sectionId: library.key,
                        size: count,
                        sort: LibrarySortOption.addedAtDescending.plexValue,
                        filters: ["resolution": filter.value],
                        serverID: library.serverID
                    )) ?? []
                    return (index, items)
                }
            }

            var results: [(Int, [PlexItem])] = []
            for await result in group {
                results.append(result)
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }

        let merged = PlexItemMerge.interleave(lists)
        plexService.registerAlternates(merged.alternates)

        let contributing = zip(libraries, lists).filter { !$0.1.isEmpty }.map(\.0)
        return (
            Array(merged.items.prefix(count)),
            contributing.count == 1 ? contributing[0] : nil
        )
    }

    private func loadPersonalizedShelves() async -> LibraryRecommendationLoadResult {
        var results: [LibraryRecommendationLoadResult] = []
        for library in libraries {
            let engine = LibraryRecommendationEngine(library: library, plexService: plexService)
            let result = (try? await engine.loadResult(itemsPerShelf: maxRecentlyAddedItems)) ?? .empty
            results.append(result)
        }
        return LibraryRecommendationLoadResult.merging(results)
    }

    private func loadVideoShelves() async -> (
        channelShelves: [LibraryChannelRow],
        rediscoverItems: [PlexItem]
    ) {
        var channelRows: [LibraryChannelRow] = []
        var rediscoverLists: [[PlexItem]] = []

        for library in libraries {
            let loader = LibraryVideoShelfLoader(library: library, plexService: plexService)
            let result = await loader.load()
            channelRows.append(
                contentsOf: result.channelShelves.map {
                    LibraryChannelRow(library: library, shelf: $0)
                }
            )
            rediscoverLists.append(result.rediscoverItems)
        }

        return (channelRows, PlexItemMerge.interleave(rediscoverLists).items)
    }

    /// Merges each library's rows into one set, then expands the Recently Added
    /// rows and splits Continue Watching out of them.
    private func processHubs(
        _ fetchedHubs: [[PlexHub]]
    ) async -> (hubs: [PlexHub], continueWatching: [PlexItem], continueWatchingTitle: String) {
        let filtered = fetchedHubs.map { $0.filter { !shouldHideHub($0) } }
        // One list per library here, not per server: merging rows of two
        // libraries of the same type is exactly what a type tab is for.
        let merged = HubMerge.merge(filtered, mode: .libraryType)
        plexService.registerAlternates(merged.alternates)

        let expandedHubs = await expandedRecentlyAddedHubs(from: merged.hubs)

        let continueWatchingHub = expandedHubs.first(where: isContinueWatchingHub)
        let recommendationHubs = expandedHubs.filter { !isContinueWatchingHub($0) }
        let continueWatchingItems = continueWatchingHub.map(visibleItems(in:)) ?? []
        let continueWatchingTitle = continueWatchingHub.map(normalizedContinueWatchingTitle(for:)) ?? "Continue Watching"

        return (recommendationHubs, continueWatchingItems, continueWatchingTitle)
    }

    private func apply(isInitialLoad: Bool, _ updates: () -> Void) {
        if isInitialLoad {
            updates()
        } else {
            withAnimation(.easeInOut(duration: 0.3), updates)
        }
    }

    func setWatched(_ watched: Bool, for item: PlexItem) async {
        do {
            try await plexService.setWatchedAcrossServers(watched, id: item.id)
            await load()
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Drops the show or movie from the row at once, then reloads, which also
    /// puts it back if a server refused.
    func removeFromContinueWatching(_ item: PlexItem) async {
        let removal = ContinueWatchingRemoval(item: item)
        withAnimation(.easeInOut(duration: 0.3)) {
            loadedContinueWatching.removeAll { ContinueWatchingRemoval(item: $0) == removal }
        }
        do {
            try await plexService.removeFromContinueWatchingAcrossServers(item)
        } catch {
            actionError = error.localizedDescription
        }
        await load()
    }

    func posterURL(for item: PlexItem, width: Int, height: Int) -> URL? {
        item.posterImageURL(plexService: plexService, width: width, height: height)
    }

    func landscapeImageURL(for item: PlexItem, width: Int, height: Int) -> URL? {
        item.landscapeImageURL(plexService: plexService, width: width, height: height)
    }

    func progress(for item: PlexItem) -> Double? {
        item.posterProgress
    }

    func displayTitle(for item: PlexItem) -> String {
        item.continueWatchingDisplayTitle
    }

    func displaySubtitle(for item: PlexItem) -> String? {
        item.continueWatchingDisplaySubtitle
    }

    func subtitle(for item: PlexItem) -> String? {
        item.standardPosterSubtitle
    }

    func visibleItems(in hub: PlexHub) -> [PlexItem] {
        hub.items.filter { !shouldHideItem($0) }
    }

    func inlineItems(in hub: PlexHub) -> [PlexItem] {
        let items = visibleItems(in: hub)

        guard isRecentlyAddedHub(hub) else { return items }
        return Array(items.prefix(maxRecentlyAddedItems))
    }

    /// Recently Added, then Recently Released, so new releases sit beside new
    /// additions instead of after the collection rows.
    var prioritizedHubs: [PlexHub] {
        hubs.filter(isRecentlyAddedHub) + hubs.filter(isRecentlyReleasedHub)
    }

    var secondaryHubs: [PlexHub] {
        hubs.filter { !isRecentlyAddedHub($0) && !isRecentlyReleasedHub($0) }
    }

    /// A merged row is pageable when any of its libraries is, and its size is
    /// the sum across them.
    func shouldShowAll(for hub: PlexHub) -> Bool {
        guard hub.isPageable else { return false }

        let visibleCount = visibleItems(in: hub).count
        let totalSize = hub.totalSourceSize

        if isRecentlyAddedHub(hub) {
            return visibleCount > maxRecentlyAddedItems ||
                hub.hasMoreOnAnySource ||
                totalSize > maxRecentlyAddedItems
        }

        return hub.hasMoreOnAnySource || max(totalSize, visibleCount) > visibleCount
    }

    func normalizedTitle(for hub: PlexHub) -> String {
        guard hub.title.lowercased().contains("recently added") else { return hub.title }

        let suffix = hub.title.replacingOccurrences(
            of: "Recently Added",
            with: "",
            options: [.caseInsensitive]
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)

        return suffix.isEmpty ? "Recently added" : "Recently added \(suffix)"
    }

    private func normalizedContinueWatchingTitle(for hub: PlexHub) -> String {
        let title = hub.title.lowercased()

        if title.contains("continue watching") || title.contains("on deck") || title.contains("in progress") || title.contains("inprogress") {
            return "Continue Watching"
        }

        return hub.title
    }

    /// Re-fetches each Recently Added row at the size the screen shows,
    /// following every contributing library's own hub key and re-merging.
    private func expandedRecentlyAddedHubs(from hubs: [PlexHub]) async -> [PlexHub] {
        var expandedHubs: [PlexHub] = []
        expandedHubs.reserveCapacity(hubs.count)

        for hub in hubs {
            guard isRecentlyAddedHub(hub), hub.isPageable else {
                expandedHubs.append(hub)
                continue
            }

            let merged = await plexService.mergedHubItems(
                for: hub,
                size: maxRecentlyAddedItems
            )
            guard !merged.items.isEmpty else {
                expandedHubs.append(hub)
                continue
            }

            plexService.registerAlternates(merged.alternates)
            expandedHubs.append(hub.replacingItems(merged.items))
        }

        return expandedHubs
    }

    private func isContinueWatchingHub(_ hub: PlexHub) -> Bool {
        let fields = [hub.title, hub.key, hub.hubIdentifier]
            .compactMap { $0?.lowercased() }

        return fields.contains { value in
            value.contains("continue watching") ||
            value.contains("continuewatching") ||
            value.contains("on deck") ||
            value.contains("ondeck") ||
            value.contains("inprogress")
        }
    }

    private func isRecentlyAddedHub(_ hub: PlexHub) -> Bool {
        let normalizedTitle = hub.title.lowercased()
        let hasRecentlyAddedID = [hub.hubIdentifier, hub.key]
            .compactMap { $0?.lowercased() }
            .contains { $0.contains("recentlyadded") }

        guard normalizedTitle.contains("recently added") || hasRecentlyAddedID else { return false }

        let itemTypes = Set(visibleItems(in: hub).map(\.type))
        return !itemTypes.isEmpty && itemTypes.isSubset(of: [.movie, .show, .season, .episode, .clip])
    }

    private func isRecentlyReleasedHub(_ hub: PlexHub) -> Bool {
        let identifiers = [hub.hubIdentifier, hub.key].compactMap { $0?.lowercased() }
        return hub.title.lowercased().contains("recently released")
            || identifiers.contains { $0.contains("recentlyreleased") || $0.contains("recentlyaired") }
    }

    private func shouldHideHub(_ hub: PlexHub) -> Bool {
        let fields = [hub.title, hub.key, hub.hubIdentifier]
            .compactMap { $0?.lowercased() }

        return fields.contains { value in
            value.contains("playlist") || value.contains("playlists")
        }
    }

    private func shouldHideItem(_ item: PlexItem) -> Bool {
        let normalizedKey = item.key.lowercased()

        switch item.type {
        case .artist, .album, .track, .unknown:
            return true
        default:
            return normalizedKey.contains("/playlists/")
        }
    }

    /// Drops anything already in Continue Watching. Matching is on
    /// `PlexItemID` (rating keys alias across servers) plus the cross-server
    /// content key, so a film in progress on one server is not recommended
    /// from another.
    private func filterPersonalizedShelves(
        _ shelves: [LibraryPersonalizedShelf],
        excluding continueWatchingItems: [PlexItem]
    ) -> [LibraryPersonalizedShelf] {
        var excludedIDs: Set<PlexItemID> = []
        var excludedContentKeys: Set<PlexContentKey> = []

        for item in continueWatchingItems {
            for ratingKey in [item.ratingKey, item.parentRatingKey, item.grandparentRatingKey]
                .compactMap({ $0 }) {
                excludedIDs.insert(PlexItemID(serverID: item.serverID, ratingKey: ratingKey))
            }
            excludedContentKeys.insert(item.contentKey)
        }

        return shelves.compactMap { shelf in
            let filteredItems = shelf.items.filter {
                !excludedIDs.contains($0.id) && !excludedContentKeys.contains($0.contentKey)
            }

            guard filteredItems.count >= min(2, maxRecentlyAddedItems) else { return nil }

            return LibraryPersonalizedShelf(
                genre: shelf.genre,
                title: shelf.title,
                items: filteredItems,
                showAllLibrary: shelf.showAllLibrary
            )
        }
    }
}

extension LibraryRecommendationLoadResult {
    static let empty = LibraryRecommendationLoadResult(
        shelves: [],
        diagnostics: LibraryRecommendationDiagnostics(
            candidateGenreCount: 0,
            historyCount: 0,
            historyGenreCount: 0,
            fallbackViewedCount: 0,
            fallbackGenreCount: 0,
            shelfCount: 0
        )
    )

    /// Folds several libraries' results into one screen's worth of rows.
    ///
    /// Rows for the same genre collapse into a single row whose items are
    /// interleaved and deduplicated by content key — two libraries both
    /// offering "More Thrillers" is exactly the duplication the type tab exists
    /// to remove. A merged row loses its "Show All" link because there is no
    /// single library list behind it any more.
    static func merging(_ results: [LibraryRecommendationLoadResult]) -> LibraryRecommendationLoadResult {
        guard results.count > 1 else { return results.first ?? .empty }

        var shelvesByGenre: [String: [LibraryPersonalizedShelf]] = [:]
        var order: [String] = []

        for result in results {
            for shelf in result.shelves {
                if shelvesByGenre[shelf.id] == nil {
                    order.append(shelf.id)
                }
                shelvesByGenre[shelf.id, default: []].append(shelf)
            }
        }

        let shelves = order.compactMap { id -> LibraryPersonalizedShelf? in
            guard let group = shelvesByGenre[id], let representative = group.first else { return nil }
            guard group.count > 1 else { return representative }
            return LibraryPersonalizedShelf(
                genre: representative.genre,
                title: representative.title,
                items: PlexItemMerge.interleave(group.map(\.items)).items,
                showAllLibrary: nil
            )
        }

        return LibraryRecommendationLoadResult(
            shelves: shelves,
            diagnostics: LibraryRecommendationDiagnostics(
                candidateGenreCount: results.map(\.diagnostics.candidateGenreCount).reduce(0, +),
                historyCount: results.map(\.diagnostics.historyCount).reduce(0, +),
                historyGenreCount: results.map(\.diagnostics.historyGenreCount).reduce(0, +),
                fallbackViewedCount: results.map(\.diagnostics.fallbackViewedCount).reduce(0, +),
                fallbackGenreCount: results.map(\.diagnostics.fallbackGenreCount).reduce(0, +),
                shelfCount: shelves.count
            )
        )
    }
}
