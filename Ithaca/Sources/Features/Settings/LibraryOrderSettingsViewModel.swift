import Foundation
// `move(fromOffsets:toOffset:)` on RangeReplaceableCollection ships in SwiftUI,
// not Foundation.
import SwiftUI

/// Editing state for the library order screen.
///
/// The list is the user's working copy: every move or hide mutates it
/// immediately so the UI stays responsive, and the write to Plex is debounced so
/// walking a library through six slots is one account write, not six. The order
/// and the hidden flags live on the Plex account (`PlexService.reorderLibraries`),
/// so they are shared with every other Plex client signed in as the same user.
@MainActor
@Observable
final class LibraryOrderSettingsViewModel {
    /// Shown when the sections or the account order could not be read at all.
    static let loadErrorMessage = "Couldn't load your library order from Plex."
    /// Shown when a debounced write failed; the list reverts to the stored order.
    static let saveErrorMessage = "Couldn't save your libraries to your Plex account. They keep their current order."

    /// How long an edit sits before it is pushed to the Plex account.
    private static let writeDebounce: Duration = .seconds(1)

    private let plexService: PlexService

    /// Working order. Every section of the connected servers, unfiltered: music
    /// and photo libraries are not browsable in Ithaca but they occupy a slot in
    /// the account's sidebar order, so leaving them out would silently move them.
    /// The shown libraries come first, in order, then the hidden ones.
    private(set) var libraries: [PlexLibrary] = []
    /// `PlexLibrary.id` of the libraries hidden from Home and the library list.
    private(set) var hiddenIDs: Set<String> = []
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var error: String?
    private(set) var saveError: String?

    /// Server names, keyed by library id, for the libraries whose title and
    /// type are not unique. The server name is a disambiguator, never
    /// decoration: a single-server account never sees one.
    private(set) var serverLabels: [String: String] = [:]

    /// The Plex Home profile `libraries` was read under. Every write carries
    /// it, so one that runs after a profile switch is dropped.
    @ObservationIgnored private var listProfileID: String?
    /// The edit waiting for the debounce to elapse, if any.
    @ObservationIgnored private var pendingEdit: PendingEdit?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    /// Chained so two flushes cannot overlap on the wire.
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var writesInFlight = 0

    init(plexService: PlexService) {
        self.plexService = plexService
    }

    func load() async {
        guard !isLoading else { return }

        isLoading = true
        error = nil
        do {
            // `force` because the settings screen is the one place that must show
            // the account's current order rather than whatever was cached at launch.
            _ = try await plexService.ensureLibraryOrderLoaded(force: true)
            if pendingEdit == nil, writesInFlight == 0 {
                showStoredOrder()
            }
        } catch {
            self.error = Self.loadErrorMessage
        }
        isLoading = false
    }

    /// Rebuilds the list when a server connected or dropped out, the profile
    /// changed, or the account order became readable, after the list was read.
    /// Skipped while an edit is waiting or being written; that write's own
    /// settle picks the change up.
    func refreshIfServersChanged() {
        guard !isLoading, pendingEdit == nil, writesInFlight == 0 else { return }
        let listedServerIDs = Set(libraries.compactMap(\.serverID))
        guard listedServerIDs != plexService.libraryOrder.machineIdentifiers
            || listProfileID != plexService.activeProfileID else { return }
        // This account's list was built from its real order and stays safe to
        // edit: a write leaves servers that are not in it alone.
        guard plexService.libraryOrder.isOrderReadable
            || listProfileID != plexService.activeProfileID else { return }
        showStoredOrder()
    }

    /// Shows the load error instead of a list when the account order is not
    /// readable (see `LibraryOrderStore.isOrderReadable`).
    private func showStoredOrder() {
        guard plexService.libraryOrder.isOrderReadable else {
            libraries = []
            hiddenIDs = []
            error = Self.loadErrorMessage
            return
        }
        error = nil
        let hidden = plexService.libraryOrder.hiddenSectionIdentities
        let ordered = plexService.libraryOrder.orderedSections
        libraries = ordered.filter { !hidden.contains($0.id) } + ordered.filter { hidden.contains($0.id) }
        hiddenIDs = hidden
        serverLabels = makeServerLabels(for: libraries)
        listProfileID = plexService.activeProfileID
    }

    var shownLibraries: [PlexLibrary] {
        libraries.filter { !hiddenIDs.contains($0.id) }
    }

    var hiddenLibraries: [PlexLibrary] {
        libraries.filter { hiddenIDs.contains($0.id) }
    }

    /// The row title: the library name, plus its server only when another
    /// library of the same type carries the same name. Shared with the
    /// Libraries tab through `ServerLabeling` so both say the same thing.
    func displayTitle(for library: PlexLibrary) -> String {
        ServerLabeling.displayTitle(for: library, labels: serverLabels)
    }

    private func makeServerLabels(for libraries: [PlexLibrary]) -> [String: String] {
        ServerLabeling.serverLabels(for: libraries, pool: plexService.pool)
    }

    // MARK: - Editing

    /// iOS/iPadOS list editing, within the shown libraries.
    func moveShown(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        var shown = shownLibraries
        shown.move(fromOffsets: offsets, toOffset: destination)
        apply(shown: shown, hidden: hiddenLibraries)
    }

    /// Hides a shown library, or shows a hidden one at the end of the shown
    /// libraries.
    func setHidden(_ library: PlexLibrary, _ hidden: Bool) {
        move(library, to: hidden ? .hidden : .position(shownLibraries.count))
    }

    /// tvOS slot menus: move one library to an absolute position among the
    /// shown libraries, or hide it.
    func move(_ library: PlexLibrary, to slot: LibrarySlot) {
        guard slot != self.slot(of: library) else { return }

        var shown = shownLibraries.filter { $0.id != library.id }
        var hidden = hiddenLibraries.filter { $0.id != library.id }
        switch slot {
        case .position(let index):
            shown.insert(library, at: min(max(index, 0), shown.count))
        case .hidden:
            hidden.append(library)
        }
        apply(shown: shown, hidden: hidden)
    }

    func slot(of library: PlexLibrary) -> LibrarySlot {
        guard !hiddenIDs.contains(library.id) else { return .hidden }
        return .position(shownLibraries.firstIndex(of: library) ?? 0)
    }

    /// Every slot a library can take: each position among the shown libraries
    /// (one more for a hidden library, which would join them), then hidden.
    func slots(for library: PlexLibrary) -> [LibrarySlot] {
        let positions = shownLibraries.count + (hiddenIDs.contains(library.id) ? 1 : 0)
        return (0..<positions).map(LibrarySlot.position) + [.hidden]
    }

    private func apply(shown: [PlexLibrary], hidden: [PlexLibrary]) {
        // Hidden libraries come back from the account in server order (they
        // are not part of the pinned order), so they are kept in it here too
        // and the list does not jump when the write settles.
        var rank: [String: Int] = [:]
        for (index, section) in plexService.libraryOrder.sections.enumerated() where rank[section.id] == nil {
            rank[section.id] = index
        }
        let hidden = hidden.sorted { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }

        libraries = shown + hidden
        hiddenIDs = Set(hidden.map(\.id))
        saveError = nil
        pendingEdit = PendingEdit(order: libraries, hidden: hiddenIDs)

        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.writeDebounce)
            guard !Task.isCancelled else { return }
            self?.startWrite()
        }
    }

    // MARK: - Writing

    /// Called when the screen goes away so a half-elapsed debounce is not lost.
    func flushPendingWrite() async {
        debounceTask?.cancel()
        debounceTask = nil
        startWrite()
        await writeTask?.value
    }

    private func startWrite() {
        debounceTask = nil
        guard let edit = pendingEdit else { return }
        pendingEdit = nil
        // The list cannot be rebuilt while an edit is pending, so this is
        // still the profile the edit was made under.
        let profileID = listProfileID

        let previous = writeTask
        writesInFlight += 1
        writeTask = Task { [weak self] in
            await previous?.value
            await self?.write(edit, profileID: profileID)
        }
    }

    private func write(_ edit: PendingEdit, profileID: String?) async {
        isSaving = true
        defer { writesInFlight -= 1 }
        do {
            try await plexService.reorderLibraries(edit.order, hidden: edit.hidden, profileID: profileID)
            saveError = nil
            // The last write settles the screen on what the account holds.
            if pendingEdit == nil, writesInFlight == 1 {
                showStoredOrder()
            }
        } catch {
            saveError = Self.saveErrorMessage
            // The account still holds the last order Plex accepted; showing the
            // failed edit would lie about what other Plex apps will do. A
            // newer edit still waiting to be written keeps its visible order;
            // its own write settles the screen.
            if pendingEdit == nil, writesInFlight == 1 {
                showStoredOrder()
            }
        }
        isSaving = false
    }
}

extension LibraryOrderSettingsViewModel {
    /// Where a library sits on the Library Order screen.
    enum LibrarySlot: Hashable {
        /// Index among the shown libraries.
        case position(Int)
        case hidden
    }

    /// One debounced write: the whole order plus the hidden set, because the
    /// write replaces both.
    struct PendingEdit {
        let order: [PlexLibrary]
        let hidden: Set<String>
    }
}
