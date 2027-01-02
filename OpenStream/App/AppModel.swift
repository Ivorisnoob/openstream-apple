import Foundation
import Observation
import OpenStreamCore
import SwiftUI

/// The app's long-lived objects and where the main window is.
@Observable
final class AppModel {
    let tmdb: TMDB
    let library: Library
    let settings = AppSettings()
    let sources: SourcesStore
    let workingSources: WorkingSources
    let playback: PlaybackModel

    var selection: SidebarItem = .home
    /// Each sidebar place keeps its own trail of pages.
    var paths: [SidebarItem: [Route]] = [:]
    var searchText = ""
    /// Bumped by Edit → Find (⌘F) to put the cursor in the toolbar's search field.
    var focusSearch = 0
    /// The name sheet that's up, for a new list or a rename.
    var listNaming: ListNaming?
    let updates = UpdateChecker()

    #if os(macOS)
    /// Home's and the browse pages' models belong to the window, so switching places never
    /// reloads them.
    @ObservationIgnored private(set) lazy var home = BrowseModel(tmdb: tmdb, style: .home)
    @ObservationIgnored private(set) lazy var movies = BrowseModel(tmdb: tmdb, style: .movies)
    @ObservationIgnored private(set) lazy var shows = BrowseModel(tmdb: tmdb, style: .shows)
    @ObservationIgnored private(set) lazy var anime = BrowseModel(tmdb: tmdb, style: .anime)
    @ObservationIgnored private(set) lazy var upcoming = UpcomingModel(tmdb: tmdb)
    let tonight = TonightModel()
    #endif

    init() {
        // Before anything asks the network.
        EncryptedDNS.use(settings.dns)
        let support = URL.applicationSupportDirectory.appending(path: "OpenStream")
        let caches = URL.cachesDirectory.appending(path: "com.ivor.openstream")
        tmdb = TMDB(apiKey: Secrets.tmdbKey, cacheDirectory: caches.appending(path: "TMDB"))
        library = Library(file: support.appending(path: "library.json"))
        sources = SourcesStore(folder: support)
        workingSources = WorkingSources(file: support.appending(path: "working-sources.json"))
        playback = PlaybackModel(tmdb: tmdb, library: library)
        playback.app = self
        selection = settings.startPage.item
    }

    func path(for item: SidebarItem) -> Binding<[Route]> {
        Binding { self.paths[item] ?? [] } set: { self.paths[item] = $0 }
    }

    /// Pushes a page onto the current place's stack; search results open where search is.
    func open(_ route: Route) {
        paths[selection, default: []].append(route)
    }

    /// Clicking the place you're in returns to its first page, as the Mac's sidebars do.
    func select(_ item: SidebarItem) {
        if selection == item { paths[item] = [] } else { selection = item }
    }

    /// Deleting the list on screen goes back to the Watchlist rather than to an empty page.
    func deleteList(_ id: UUID) {
        if selection == .userList(id) { selection = .watchlist }
        paths[.userList(id)] = nil
        library.deleteList(id)
    }

    func saveState() {
        playback.saveProgress()
        library.flush()
    }
}

/// What the list name sheet is for: a new list (holding the title it was made from, if any) or
/// renaming one.
enum ListNaming: Identifiable {
    case new(TitleSummary?)
    case rename(UserList)

    var id: String {
        switch self {
        case .new(let title): "new-\(title?.ref.description ?? "")"
        case .rename(let list): "rename-\(list.id)"
        }
    }
}

enum Secrets {
    /// Comes from Config/Secrets.xcconfig through Info.plist, never from source.
    static let tmdbKey: String = {
        let value = Bundle.main.object(forInfoDictionaryKey: "TMDBAPIKey") as? String ?? ""
        return value.hasPrefix("$(") ? "" : value
    }()
}
