import Observation
import OpenStreamCore
import SwiftUI

/// Tonight: say how long you have by turning a dial, and be dealt a hand of things that fit. The
/// iPhone's page is `TonightScreen`, the Mac's `TonightView`.
///
/// Choosing by time is the question people really ask ("it's half past ten, what can we finish?")
/// and a poster wall can't answer it.
@Observable
final class TonightModel {
    enum Kind: String, CaseIterable, Identifiable {
        case films = "Films", episodes = "Episodes", unfinished = "Unfinished"
        var id: Self { self }
    }

    private static let handSize = 11

    private(set) var hand: [TitleSummary] = []
    /// The card in front on the Mac: the middle one when dealt, with cards to either side.
    var front: TitleRef?
    /// What the hand holds, which trails the picker until the new one is dealt.
    private(set) var kind = Kind.films
    /// Minutes: what's left of an unfinished title, the whole length of any other.
    private(set) var runtimes: [TitleRef: Int] = [:]
    private(set) var isDealt = false
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var dealt = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var last: (minutes: Int, kind: Kind, animated: Bool)?

    func deal(minutes: Int, kind: Kind, app: AppModel, shuffled: Bool = false, animated: Bool) {
        last = (minutes, kind, animated)
        task?.cancel()
        task = Task {
            // The dial passes many values on its way; only the one it rests on is looked up.
            try? await Task.sleep(for: .milliseconds(shuffled ? 0 : 320))
            guard !Task.isCancelled else { return }
            isLoading = true
            error = nil
            do {
                // The old hand stays on the table until there's another to deal.
                let found = try await find(minutes: minutes, kind: kind, app: app, shuffled: shuffled)
                try Task.checkCancellation()
                let next = Array(found.titles.prefix(Self.handSize))
                if isDealt, next == hand {
                    // The same titles still fit: nothing to deal.
                    runtimes = found.runtimes
                    isLoading = false
                    return
                }
                withAnimation(animated ? .spring(duration: 0.35) : nil) { isDealt = false }
                if animated { try? await Task.sleep(for: .milliseconds(260)) }
                // A newer deal takes it from here, with the cards already gathered.
                try Task.checkCancellation()
                hand = next
                front = hand.isEmpty ? nil : hand[min(3, hand.count / 2)].ref
                runtimes = found.runtimes
                self.kind = kind
                isLoading = false
                withAnimation(animated ? .spring(duration: 0.6, bounce: 0.25) : nil) { isDealt = true }
                dealt += 1
            } catch is CancellationError {
            } catch let failure {
                guard !Task.isCancelled else { return }
                hand = []
                isLoading = false
                error = failure.friendlyMessage
            }
        }
    }

    /// Another hand for the same evening, from the Mac's toolbar or ⌘R.
    func dealAgain(app: AppModel) {
        guard let last else { return }
        deal(minutes: last.minutes, kind: last.kind, app: app, shuffled: true, animated: last.animated)
    }

    private func find(minutes: Int, kind: Kind, app: AppModel, shuffled: Bool) async throws -> (titles: [TitleSummary], runtimes: [TitleRef: Int]) {
        let library = app.library
        if kind == .unfinished {
            let items = library.continueWatching.filter { item in
                item.position.duration > 0 && (item.position.duration - item.position.seconds) / 60 <= Double(minutes)
            }
            let left = Dictionary(items.map { ($0.title.ref, Int(($0.position.duration - $0.position.seconds) / 60)) }) { first, _ in first }
            return (shuffled ? items.map(\.title).shuffled() : items.map(\.title), left)
        }
        let media: MediaKind = kind == .films ? .movie : .tv
        // Close to the time there is: a short film in a long evening isn't what was asked for.
        let floor = kind == .films ? max(60, minutes - 30) : max(5, min(minutes, 60) - 25)
        let filters = ["with_runtime.lte": String(max(minutes, floor)), "with_runtime.gte": String(floor), "sort_by": "popularity.desc",
                       "vote_count.gte": kind == .films ? "400" : "150", "vote_average.gte": "6.3"]
        var page = shuffled ? Int.random(in: 1...5) : 1
        var fitting: [TitleSummary] = [], lengths: [TitleRef: Int] = [:]
        // TMDB's filter lets longer ones through (around 100 minutes, more than half are over), so each
        // is checked against the length on its own page, and another page read while the hand is thin.
        for _ in 0..<4 where fitting.count < Self.handSize {
            let titles = try await app.tmdb.titles(.discover(media, filters), page: page)
            if titles.isEmpty {
                // Shuffled past the end of a short list: on from its start.
                guard shuffled, page > 1 else { break }
                page = 1
                continue
            }
            let new = library.visible(titles).filter { $0.posterPath != nil && !library.isWatched($0.ref) && lengths[$0.ref] == nil }
            lengths.merge(await Self.runtimes(of: new.map(\.ref), tmdb: app.tmdb)) { first, _ in first }
            try Task.checkCancellation()
            // A title whose length isn't known can't be said to fit.
            fitting += new.filter { lengths[$0.ref].map { $0 > 0 && $0 <= minutes } ?? false }
            page += 1
        }
        return (shuffled ? fitting.shuffled() : fitting, lengths)
    }

    private nonisolated static func runtimes(of titles: [TitleRef], tmdb: TMDB) async -> [TitleRef: Int] {
        await withTaskGroup(of: (TitleRef, Int?).self) { group in
            for title in titles { group.addTask { (title, try? await tmdb.details(title).runtime) } }
            var found: [TitleRef: Int] = [:]
            for await (title, runtime) in group { found[title] = runtime }
            return found
        }
    }
}
