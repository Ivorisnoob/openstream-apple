import OpenStreamCore
import SwiftUI

/// Every page that can be pushed onto a section's stack.
enum Route: Hashable {
    case title(TitleSummary)
    case person(id: Int, name: String)
    case list(TitleList, name: String)
    case genre(Genre, kind: MediaKind, anime: Bool)
    /// What's popular on a streaming service, opening on films or series.
    case service(StreamingService, MediaKind)
}

/// The sidebar's places. Each keeps its own trail of pages, as the TV app's sidebar does.
enum SidebarItem: Hashable, Identifiable {
    case search, home, movies, shows, anime, tonight
    case continueWatching, watchlist, upcoming, history
    /// One of the viewer's own lists; its name comes from the library.
    case userList(UUID)
    case sources

    var id: Self { self }

    var name: String {
        switch self {
        case .search: "Search"
        case .home: "Home"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .anime: "Anime"
        case .tonight: "Tonight"
        case .continueWatching: "Continue Watching"
        case .watchlist: "Watchlist"
        case .upcoming: "Upcoming"
        case .history: "History"
        case .userList: "List"
        case .sources: "Sources"
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .home: "house"
        case .movies: "film"
        case .shows: "tv"
        case .anime: "sparkles.tv"
        case .tonight: "moon.stars"
        case .continueWatching: "play.circle"
        case .watchlist: "bookmark"
        case .upcoming: "calendar"
        case .history: "clock"
        case .userList: "list.bullet.rectangle"
        case .sources: "antenna.radiowaves.left.and.right"
        }
    }

    static let browse: [SidebarItem] = [.search, .home, .movies, .shows, .anime, .tonight]
    static let library: [SidebarItem] = [.continueWatching, .watchlist, .upcoming, .history]
}
