import Foundation

/// One day's entry in Upcoming: an episode of a series, or a film's release.
public struct UpcomingEntry: Hashable, Sendable, Identifiable {
    public var title: TitleSummary
    /// The start of the air or release day. TMDB gives days, never times.
    public var day: Date
    public var episode: Episode?

    public var id: String {
        if let episode { return "\(title.ref):\(episode.season):\(episode.number)" }
        return title.ref.description
    }
}

/// Builds the Upcoming schedule from what the viewer follows, as Android's UpcomingRepository does:
/// the Watchlist, series in progress, and the seasons of each one's next and last episode.
public enum Upcoming {
    /// Series in Continue Watching, everything on the Watchlist, then series from History while
    /// there's room, each once. History comes last so a long one never pushes out what the viewer
    /// chose to follow. Films only count from the Watchlist: a finished film has nothing to come.
    public static func candidates(watchlist: [TitleSummary], continueWatching: [ContinueItem],
                                  history: [HistoryItem], limit: Int = 60) -> [TitleSummary] {
        var seen = Set<TitleRef>()
        var titles: [TitleSummary] = []
        for title in continueWatching.map(\.title) where title.kind == .tv && seen.insert(title.ref).inserted {
            titles.append(title)
        }
        for title in watchlist where seen.insert(title.ref).inserted {
            titles.append(title)
        }
        for title in history.map(\.title) where title.kind == .tv && seen.insert(title.ref).inserted {
            titles.append(title)
        }
        return Array(titles.prefix(limit))
    }

    /// The seasons worth reading for a series: those of its next and its last episode.
    public static func seasonsToRead(_ details: TitleDetails) -> [Int] {
        var numbers: [Int] = []
        for episode in [details.nextEpisode, details.lastEpisode].compactMap({ $0 })
            where episode.season > 0 && !numbers.contains(episode.season) {
            numbers.append(episode.season)
        }
        return numbers
    }

    /// The series' episodes airing inside `window`. The next and last episode stand in when their
    /// season couldn't be read.
    public static func entries(title: TitleSummary, details: TitleDetails, seasons: [Season],
                               window: DateInterval, calendar: Calendar = .current) -> [UpcomingEntry] {
        var episodes = seasons.flatMap(\.episodes)
        for episode in [details.nextEpisode, details.lastEpisode].compactMap({ $0 })
            where !episodes.contains(where: { $0.season == episode.season && $0.number == episode.number }) {
            episodes.append(episode)
        }
        return episodes.compactMap { episode in
            guard episode.season > 0, let date = TMDBDate.parse(episode.airDate) else { return nil }
            let day = calendar.startOfDay(for: date)
            guard window.contains(day) else { return nil }
            return UpcomingEntry(title: details.summary.name.isEmpty ? title : details.summary, day: day, episode: episode)
        }
    }

    /// A film from the Watchlist whose release falls inside `window`.
    public static func film(_ title: TitleSummary, window: DateInterval, calendar: Calendar = .current) -> UpcomingEntry? {
        guard title.kind == .movie, let date = TMDBDate.parse(title.date) else { return nil }
        let day = calendar.startOfDay(for: date)
        return window.contains(day) ? UpcomingEntry(title: title, day: day, episode: nil) : nil
    }

    /// From a week back (so a new episode from the weekend still shows) to three months ahead.
    public static func window(from now: Date = .now, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 90, to: today) ?? today
        return DateInterval(start: start, end: end)
    }

    /// Soonest first; on one day, by title then episode.
    public static func sorted(_ entries: [UpcomingEntry]) -> [UpcomingEntry] {
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }.sorted {
            if $0.day != $1.day { return $0.day < $1.day }
            if $0.title.name != $1.title.name { return $0.title.name < $1.title.name }
            return ($0.episode?.number ?? 0) < ($1.episode?.number ?? 0)
        }
    }
}
