import Foundation

/// The services Home has a row for, "Popular on Netflix" and the like, as OpenStream for Android
/// shows them. TMDB knows where a title streams through JustWatch, by country.
public enum StreamingService: String, CaseIterable, Sendable, Hashable, Identifiable {
    case netflix, primeVideo, disneyPlus, appleTV, hboMax, crunchyroll

    public var id: Self { self }

    public var name: String {
        switch self {
        case .netflix: "Netflix"
        case .primeVideo: "Prime Video"
        case .disneyPlus: "Disney+"
        case .appleTV: "Apple TV"
        case .hboMax: "HBO Max"
        case .crunchyroll: "Crunchyroll"
        }
    }

    /// TMDB's watch-provider ids. Prime Video and HBO Max each go by two, depending on the country
    /// and on whether the title is in the plain service or a channel of it.
    public var providerIDs: [Int] {
        switch self {
        case .netflix: [8]
        case .primeVideo: [9, 119]
        case .disneyPlus: [337]
        case .appleTV: [350]
        case .hboMax: [1899, 384]
        case .crunchyroll: [283]
        }
    }

    /// What's popular in the service's subscription in a country (ISO 3166, "US"). Films need more
    /// votes than series to keep obscure ones out, as on Android.
    public func list(_ kind: MediaKind, region: String) -> TitleList {
        .discover(kind, [
            "sort_by": "popularity.desc",
            "watch_region": region,
            "with_watch_providers": providerIDs.map(String.init).joined(separator: "|"),
            "with_watch_monetization_types": "flatrate",
            "vote_count.gte": kind == .movie ? "50" : "30",
        ])
    }

    /// The country to ask about: the Mac's region, else the US, where TMDB's data is fullest.
    public static func region(_ locale: Locale = .current) -> String {
        guard let code = locale.region?.identifier, code.count == 2, code.allSatisfy(\.isLetter) else { return "US" }
        return code.uppercased()
    }

    /// One row from a film list and a series list, each already in order of popularity: taken in
    /// turns, so neither kind crowds the other out, each title once.
    public static func merge(_ movies: [TitleSummary], _ shows: [TitleSummary]) -> [TitleSummary] {
        var merged: [TitleSummary] = []
        var seen = Set<TitleRef>()
        for index in 0..<max(movies.count, shows.count) {
            for list in [movies, shows] where index < list.count {
                if seen.insert(list[index].ref).inserted { merged.append(list[index]) }
            }
        }
        return merged
    }
}
