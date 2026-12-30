import Foundation
import OpenStreamCore

/// One search per film or episode, begun as early as possible: when a title's page opens, and near
/// the end of an episode for the next one. Pressing Play joins the search already running, so
/// there's usually nothing left to wait for.
final class SearchHub {
    private final class Search {
        let started = Date.now
        let holdingFallback: Bool
        let skipping: Set<String>
        var history: [SearchUpdate] = []
        var listeners: [UUID: AsyncStream<SearchUpdate>.Continuation] = [:]
        var isOver = false
        var task: Task<Void, Never>?

        init(holdingFallback: Bool, skipping: Set<String>) {
            self.holdingFallback = holdingFallback
            self.skipping = skipping
        }
    }

    private var searches: [String: Search] = [:]
    /// No source says how long its links last, so a search is trusted only for a short while.
    private static let lifetime: TimeInterval = 600

    /// Everything found so far, then each source as it answers.
    func updates(_ identity: MediaIdentity, finder: StreamFinder, skipping: Set<String> = [], holdingFallback: Bool = false)
        -> AsyncStream<SearchUpdate> {
        let search = begin(identity, finder: finder, skipping: skipping, holdingFallback: holdingFallback)
        return AsyncStream { continuation in
            search.history.forEach { continuation.yield($0) }
            if search.isOver { continuation.finish(); return }
            let id = UUID()
            search.listeners[id] = continuation
            continuation.onTermination = { _ in Task { @MainActor in search.listeners[id] = nil } }
        }
    }

    func isWarm(_ identity: MediaIdentity) -> Bool { live(identity.key) != nil }

    func started(_ identity: MediaIdentity) -> Date? { live(identity.key)?.started }

    func forget(_ identity: MediaIdentity) {
        searches.removeValue(forKey: identity.key)?.task?.cancel()
    }

    /// The sources that would be asked have changed.
    func forgetAll() {
        searches.values.forEach { $0.task?.cancel() }
        searches = [:]
    }

    private func live(_ key: String) -> Search? {
        guard let search = searches[key], Date.now.timeIntervalSince(search.started) < Self.lifetime else { return nil }
        // One that found nothing is never reused.
        return search.isOver && search.history.allSatisfy(\.sources.isEmpty) ? nil : search
    }

    private func begin(_ identity: MediaIdentity, finder: StreamFinder, skipping: Set<String>, holdingFallback: Bool) -> Search {
        var transferred: [UUID: AsyncStream<SearchUpdate>.Continuation] = [:]
        if let existing = live(identity.key) {
            let needsFallback = existing.holdingFallback && !holdingFallback
            let needsMoreSources = existing.holdingFallback && !existing.skipping.isSubset(of: skipping)
            let foundNothingYet = existing.history.allSatisfy(\.sources.isEmpty)
            // Keep warm results if something is already usable, or if this search isn't a warm-only one.
            if (!needsFallback && !needsMoreSources) || !foundNothingYet {
                return existing
            }
            // Move listeners before cancelling so the old task's finish() doesn't close them.
            transferred = existing.listeners
            existing.listeners = [:]
            existing.task?.cancel()
            searches[identity.key] = nil
        }
        searches = searches.filter { live($0.key) != nil }
        let search = Search(holdingFallback: holdingFallback, skipping: skipping)
        search.listeners = transferred
        searches[identity.key] = search
        search.task = Task {
            for await update in finder.search(identity, skipping: skipping, holdingFallback: holdingFallback) {
                search.history.append(update)
                search.listeners.values.forEach { $0.yield(update) }
            }
            search.isOver = true
            search.listeners.values.forEach { $0.finish() }
            search.listeners = [:]
        }
        return search
    }
}
