import Foundation
import Observation
import OpenStreamCore
import SwiftUI

enum AppTab: Hashable { case home, tonight, library, search }

/// Every page that can be pushed. A title carries the id of the artwork it was opened from, so
/// the page can grow out of that poster and shrink back into it.
enum Place: Hashable {
    case title(TitleSummary, source: String)
    case person(id: Int, name: String)
    case list(TitleList, name: String)
    case service(StreamingService)
    case genre(Genre, MediaKind)
    case userList(UUID)
    case watchlist, history, upcoming, sources, settings
}

/// Where the viewer is: the tab, each tab's own trail, and what other parts of iOS asked to open.
@Observable
final class Stage {
    var tab: AppTab = .home
    var paths: [AppTab: [Place]] = [:]
    /// The minutes Tonight should start from, when a shortcut said how long there is.
    var tonightMinutes: Int?
    var message: String?

    func path(_ tab: AppTab) -> Binding<[Place]> {
        Binding { self.paths[tab] ?? [] } set: { self.paths[tab] = $0 }
    }

    func push(_ place: Place) {
        paths[tab, default: []].append(place)
    }

    func openTonight(minutes: Int?) {
        tab = .tonight
        paths[.tonight] = []
        if let minutes { tonightMinutes = minutes }
        Main.screening.collapse()
    }

    /// openstream://title/movie/27205, openstream://tonight?minutes=90, openstream://continue
    func open(url: URL, app: AppModel) {
        guard url.scheme == "openstream" else { return }
        switch url.host() {
        case "title":
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count == 2 { open(key: "\(parts[0]):\(parts[1])", app: app) }
        case "tonight":
            let minutes = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "minutes" }?.value.flatMap(Int.init)
            openTonight(minutes: minutes)
        case "continue":
            if let item = app.library.continueWatching.first { app.playback.resume(item) }
        default:
            break
        }
    }

    /// "movie:27205", from Spotlight, a widget or a shortcut.
    func open(key: String, app: AppModel) {
        let parts = key.split(separator: ":")
        guard parts.count == 2, let kind = MediaKind(rawValue: String(parts[0])), let id = Int(parts[1]) else { return }
        Main.screening.collapse()
        Task {
            do {
                let details = try await app.tmdb.details(TitleRef(kind: kind, id: id))
                push(.title(details.summary, source: "link-\(key)"))
            } catch {
                message = error.friendlyMessage
            }
        }
    }
}

extension EnvironmentValues {
    /// The namespace posters and pages share within one navigation stack.
    @Entry var zoomSpace: Namespace.ID?
}

extension View {
    @ViewBuilder func zoomSource(_ id: String, in space: Namespace.ID?, radius: CGFloat = Metrics.radius) -> some View {
        if let space {
            matchedTransitionSource(id: id, in: space) { $0.clipShape(.rect(cornerRadius: radius)) }
        } else {
            self
        }
    }
}

enum Metrics {
    static let margin: CGFloat = 20
    static let radius: CGFloat = 16
}

/// One tab's stack and every page that can appear on it.
struct PlaceStack<Root: View>: View {
    let tab: AppTab
    @ViewBuilder let root: Root
    @Environment(Stage.self) private var stage
    @Namespace private var space

    var body: some View {
        NavigationStack(path: stage.path(tab)) {
            root
                .navigationDestination(for: Place.self) { place in
                    destination(place)
                        .environment(\.zoomSpace, space)
                }
        }
        .environment(\.zoomSpace, space)
    }

    @ViewBuilder private func destination(_ place: Place) -> some View {
        switch place {
        case .title(let title, let source):
            TitlePage(title: title)
                .navigationTransition(.zoom(sourceID: source, in: space))
        case .person(let id, let name): PersonPage(id: id, name: name)
        case .list(let list, let name): TitleGridPage(name: name, lists: [list])
        case .service(let service):
            let region = StreamingService.region()
            TitleGridPage(name: service.name, lists: [service.list(.movie, region: region), service.list(.tv, region: region)])
        case .genre(let genre, let kind):
            TitleGridPage(name: genre.name, lists: [.discover(kind, ["with_genres": String(genre.id), "sort_by": "popularity.desc",
                                                                     "vote_count.gte": "50"])])
        case .userList(let id): UserListPage(id: id)
        case .watchlist: WatchlistPage()
        case .history: HistoryPage()
        case .upcoming: UpcomingPage()
        case .sources: SourcesPage()
        case .settings: SettingsPage()
        }
    }
}
