import Foundation

/// TMDB's season and episode numbers, told in IMDb's numbering.
///
/// Stremio add-ons and OpenSubtitles look an episode up by IMDb id, season and episode, and
/// they number a show the way IMDb (through Stremio's Cinemeta catalog) does. TMDB, which the
/// app shows, often numbers the same show differently: anime split into cours or arcs, shows
/// whose specials or two-part openers are counted one way on one site and another on the other,
/// long runs regrouped into seasons. Sending TMDB's "S2, E3" with an IMDb id then asks for a
/// different episode, and the add-on duly returns it. OpenStream for Android leaves Stremio
/// add-ons off, so its web players (which take TMDB's numbers) never meet this.
///
/// The episode is matched by the day it aired: TMDB's air date against Cinemeta's release dates.
/// When they agree on the numbers, or nothing can be matched, TMDB's numbers are kept.
public actor IMDbEpisodes {
    public static let shared = IMDbEpisodes()

    public struct Video: Sendable, Hashable {
        public var season: Int
        public var episode: Int
        /// The day it was released, "2023-10-06"; Cinemeta gives UTC times.
        public var released: String?

        public init(season: Int, episode: Int, released: String?) {
            self.season = season
            self.episode = episode
            self.released = released
        }
    }

    public struct Numbering: Sendable, Hashable {
        public var season: Int
        public var episode: Int

        public init(season: Int, episode: Int) {
            self.season = season
            self.episode = episode
        }
    }

    static let cinemeta = "https://v3-cinemeta.strem.io/meta/series/"
    /// Running shows gain episodes; a list is read again after six hours.
    private static let lifetime: TimeInterval = 6 * 3600

    private var lists: [String: (videos: [Video], at: Date)] = [:]
    private var loading: [String: Task<[Video]?, Never>] = [:]

    /// IMDb's numbers for this episode; TMDB's when they can't be told apart or matched.
    public func numbering(for identity: MediaIdentity) async -> Numbering {
        let tmdb = Numbering(season: identity.season, episode: identity.episode)
        guard identity.ref.kind == .tv, let imdb = identity.imdbID, imdb.hasPrefix("tt"), identity.airDate != nil,
              let videos = await videos(imdb)
        else { return tmdb }
        return Self.match(tmdb, airDate: identity.airDate, in: videos) ?? tmdb
    }

    /// Several sources ask for the same show at once; they share one request.
    private func videos(_ imdb: String) async -> [Video]? {
        if let known = lists[imdb], Date.now.timeIntervalSince(known.at) < Self.lifetime { return known.videos }
        if let running = loading[imdb] { return await running.value }
        let task = Task { await Self.load(imdb) }
        loading[imdb] = task
        let videos = await task.value
        loading[imdb] = nil
        // A failed request isn't an answer: the next play asks again.
        if let videos { lists[imdb] = (videos, .now) }
        return videos
    }

    private static func load(_ imdb: String) async -> [Video]? {
        guard let url = URL(string: "\(cinemeta)\(imdb).json") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await SourceHTTP.session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode
        else { return nil }
        if status == 404 { return [] }
        guard (200..<300).contains(status) else { return nil }
        return parse(data)
    }

    /// Cinemeta's `meta.videos`: season, episode and a release time per episode.
    static func parse(_ data: Data) -> [Video] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = root["meta"] as? [String: Any],
              let videos = meta["videos"] as? [[String: Any]]
        else { return [] }
        return videos.compactMap { video in
            guard let season = number(video["season"]), let episode = number(video["episode"] ?? video["number"]) else { return nil }
            let released = ((video["released"] ?? video["firstAired"]) as? String).flatMap { AirDay.number($0) != nil ? String($0.prefix(10)) : nil }
            return Video(season: season, episode: episode, released: released)
        }
    }

    private static func number(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        if let value = value as? String { return Int(value) }
        return nil
    }

    /// The IMDb episode that is this TMDB episode, or nil to keep TMDB's numbers.
    ///
    /// The same numbers released within a day of TMDB's air date are the same episode. Otherwise
    /// the episode released that very day, then within a day (TMDB gives the local day, Cinemeta
    /// UTC), regular episodes and specials kept apart. When several came out that day (a season
    /// released at once) and none has TMDB's numbers, nothing is guessed.
    static func match(_ tmdb: Numbering, airDate: String?, in videos: [Video]) -> Numbering? {
        guard let day = airDate.flatMap(AirDay.number), !videos.isEmpty else { return nil }
        if let same = videos.first(where: { $0.season == tmdb.season && $0.episode == tmdb.episode }),
           let released = same.released.flatMap(AirDay.number), abs(released - day) <= 1 {
            return tmdb
        }
        let kind = videos.filter { ($0.season == 0) == (tmdb.season == 0) }
        for tolerance in [0, 1] {
            let near = kind.filter { video in
                guard let released = video.released.flatMap(AirDay.number) else { return false }
                return abs(released - day) <= tolerance
            }
            if near.count == 1, let only = near.first { return Numbering(season: only.season, episode: only.episode) }
            if near.count > 1 {
                if let same = near.first(where: { $0.season == tmdb.season && $0.episode == tmdb.episode }) {
                    return Numbering(season: same.season, episode: same.episode)
                }
                return nil
            }
        }
        return nil
    }
}

/// Calendar days from "yyyy-MM-dd", for comparing air dates without formatters or time zones.
enum AirDay {
    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    static func number(_ text: String) -> Int? {
        let parts = text.prefix(10).split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...daysInMonth(month, year: year)).contains(day)
        else { return nil }
        // Days from 1970-01-01 (Howard Hinnant's days_from_civil), the year starting in March.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146097 + dayOfEra - 719468
    }
}
