import Foundation
import Observation

/// Holds a Siri request to open Pick Something (with a Describe It
/// description, or without) until the tab shell can show
/// it: a cold launch runs the intent before Home exists. `MainTabView`
/// consumes it.
@MainActor @Observable
final class PickSomethingLauncher {
    static let shared = PickSomethingLauncher()

    struct Request: Equatable {
        let kind: PickSomethingKind
        /// Siri's Describe It: what the viewer is in the mood for.
        var description: String?
        let receivedAt: Date
    }

    /// A request the app could not show within this window (a profile had to
    /// be picked first) is dropped rather than opening the screen later out
    /// of nowhere.
    private static let maxPendingAge: TimeInterval = 60

    private(set) var pending: Request?

    func open(_ kind: PickSomethingKind, describing description: String? = nil) {
        pending = Request(kind: kind, description: description, receivedAt: .now)
    }

    func consume(now: Date = .now) -> Request? {
        defer { pending = nil }
        guard let pending, now.timeIntervalSince(pending.receivedAt) <= Self.maxPendingAge else { return nil }
        return pending
    }
}
