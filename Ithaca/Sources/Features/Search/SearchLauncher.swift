import Foundation
import Observation

/// Holds Siri's "Search Ithaca for …" until a search screen can show it: a
/// cold launch runs the intent before the tab shell exists. `MainTabView`
/// brings Search on screen and `SearchRootContent` fills in the query, each
/// once per request.
@MainActor @Observable
final class SearchLauncher {
    static let shared = SearchLauncher()

    struct Request: Equatable {
        let id = UUID()
        let query: String
        let receivedAt: Date

        /// A request not shown within a minute (a profile had to be picked
        /// first) is dropped rather than opening Search later out of nowhere.
        func isFresh(now: Date = .now) -> Bool {
            now.timeIntervalSince(receivedAt) <= 60
        }
    }

    private(set) var pending: Request?

    func open(_ query: String) {
        pending = Request(query: query, receivedAt: .now)
    }
}
