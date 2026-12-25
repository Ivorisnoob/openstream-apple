import Foundation
import Observation
import OpenStreamCore

enum HomeSection: String, CaseIterable, Identifiable {
    case forYou = "For You", movies = "Movies", shows = "Shows", anime = "Anime"
    var id: Self { self }
}

struct FeedRow: Identifiable, Hashable {
    enum Look { case poster, wide, ranked }
    /// The same keys as on the Mac, so an order kept in settings means the same on both.
    let key: String
    let title: String
    let lists: [TitleList]
    var look: Look = .poster
    var service: StreamingService?

    var id: String { key }
    var place: Place { service.map(Place.service) ?? .list(lists[0], name: title) }
}

/// One section of Home. Rows load on their own as they come near the screen, so a slow list
/// holds up nothing and rows nobody scrolls to cost nothing.
@Observable
final class HomeFeed {
    let section: HomeSection
    let rows: [FeedRow]
    private(set) var featured: LoadState<[TitleSummary]> = .loading
    private(set) var loaded: [String: [TitleSummary]] = [:]
    private(set) var failed: Set<String> = []
    @ObservationIgnored private let tmdb: TMDB
    @ObservationIgnored private var loadedAt = Date.distantPast
    @ObservationIgnored private var asking: Set<String> = []

    init(_ section: HomeSection, tmdb: TMDB) {
        self.section = section
        self.tmdb = tmdb
        rows = Self.rows(section)
    }

    func loadFeatured(fresh: Bool = false) async {
        guard fresh || featured.value == nil || Date.now.timeIntervalSince(loadedAt) > 3600 else { return }
        let list: TitleList = switch section {
        case .forYou: .trending(nil)
        case .movies: .trending(.movie)
        case .shows: .trending(.tv)
        case .anime: .anime(.tv)
        }
        do {
            let titles = try await tmdb.titles(list, fresh: fresh)
            featured = .loaded(Array(titles.filter { $0.posterPath != nil && $0.backdropPath != nil && !$0.overview.isEmpty }.prefix(8)))
            loadedAt = .now
        } catch is CancellationError {
        } catch {
            if featured.value == nil { featured = .failed(error.friendlyMessage) }
        }
    }

    func load(_ row: FeedRow, fresh: Bool = false) async {
        guard fresh || loaded[row.key] == nil, asking.insert(row.key).inserted else { return }
        defer { asking.remove(row.key) }
        var titles: [TitleSummary] = []
        var answered = false
        for list in row.lists {
            guard let found = try? await tmdb.titles(list, fresh: fresh) else { continue }
            answered = true
            titles = titles.isEmpty ? found : StreamingService.merge(titles, found)
        }
        if answered {
            loaded[row.key] = Array(titles.filter { $0.posterPath != nil }.prefix(row.look == .ranked ? 10 : 24))
            failed.remove(row.key)
        } else if !Task.isCancelled {
            failed.insert(row.key)
        }
    }

    func refresh() async {
        await loadFeatured(fresh: true)
        for row in rows where loaded[row.key] != nil { await load(row, fresh: true) }
    }

    func arranged(_ settings: AppSettings) -> [FeedRow] {
        guard section == .forYou else { return rows }
        let byKey = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0) })
        return HomeRows.ordered(settings.homeRows, defaults: rows.map(\.key))
            .filter { !settings.hiddenHomeRows.contains($0) }.compactMap { byKey[$0] }
    }

    static func rows(_ section: HomeSection) -> [FeedRow] {
        func genre(_ kind: MediaKind, _ id: String, _ name: String) -> FeedRow {
            FeedRow(key: "\(kind.rawValue)-\(id)", title: name,
                    lists: [.discover(kind, ["with_genres": id, "sort_by": "popularity.desc", "vote_count.gte": "100"])])
        }
        switch section {
        case .forYou:
            let region = StreamingService.region()
            return [
                FeedRow(key: "top10", title: "Top 10 This Week", lists: [.trending(nil)], look: .ranked),
                FeedRow(key: "trendingMovies", title: "Trending Movies", lists: [.trending(.movie, daily: true)]),
                FeedRow(key: "trendingShows", title: "Trending Shows", lists: [.trending(.tv, daily: true)]),
                FeedRow(key: "newEpisodes", title: "New Episodes This Week", lists: [.onTheAir], look: .wide),
            ] + StreamingService.allCases.map {
                FeedRow(key: "service-\($0.rawValue)", title: "Popular on \($0.name)",
                        lists: [$0.list(.movie, region: region), $0.list(.tv, region: region)], service: $0)
            } + [
                FeedRow(key: "anime", title: "Popular Anime", lists: [.anime(.tv)]),
                FeedRow(key: "topRatedMovies", title: "Top Rated Movies", lists: [.topRated(.movie)]),
            ]
        case .movies:
            return [
                FeedRow(key: "theaters", title: "In Theaters", lists: [.nowPlaying]),
                FeedRow(key: "popular", title: "Popular", lists: [.popular(.movie)]),
                FeedRow(key: "soon", title: "Coming Soon", lists: [.upcoming], look: .wide),
                FeedRow(key: "rated", title: "Top Rated", lists: [.topRated(.movie)]),
                genre(.movie, "28", "Action"), genre(.movie, "35", "Comedy"), genre(.movie, "878", "Science Fiction"),
                genre(.movie, "27", "Horror"), genre(.movie, "10751", "Family"), genre(.movie, "99", "Documentaries"),
            ]
        case .shows:
            return [
                FeedRow(key: "today", title: "Airing Today", lists: [.airingToday], look: .wide),
                FeedRow(key: "popular", title: "Popular", lists: [.popular(.tv)]),
                FeedRow(key: "rated", title: "Top Rated", lists: [.topRated(.tv)]),
                genre(.tv, "18", "Drama"), genre(.tv, "35", "Comedy"), genre(.tv, "80", "Crime"),
                genre(.tv, "10765", "Sci-Fi & Fantasy"), genre(.tv, "99", "Documentary Series"),
            ]
        case .anime:
            return [
                FeedRow(key: "airing", title: "Airing Now", lists: [.anime(.tv, extra: ["with_status": "0"])], look: .wide),
                FeedRow(key: "rated", title: "Top Rated Series", lists: [.anime(.tv, sortedBy: "vote_average.desc", extra: ["vote_count.gte": "300"])]),
                FeedRow(key: "films", title: "Anime Films", lists: [.anime(.movie)]),
                FeedRow(key: "action", title: "Action & Adventure", lists: [.anime(.tv, extra: ["with_genres": "16,10759"])]),
                FeedRow(key: "fantasy", title: "Fantasy", lists: [.anime(.tv, extra: ["with_genres": "16,10765"])]),
            ]
        }
    }
}
