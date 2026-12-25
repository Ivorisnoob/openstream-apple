import AVFoundation
import CoreSpotlight
import OpenStreamCore
import SwiftUI
import UIKit

/// The app's long-lived objects. Intents, quick actions and the scene delegate reach them from
/// outside SwiftUI, so they live here and not in the App's state.
enum Main {
    static let app = AppModel()
    static let stage = Stage()
    static let screening = Screening(playback: app.playback)
}

@main
struct OpenStreamiOSApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    init() {
        AppHooks.openTonight = { minutes in Main.stage.openTonight(minutes: minutes) }
        AppHooks.extendSleep = { Main.screening.extendSleep() }
        AppHooks.cancelSleep = { Main.app.playback.cancelSleepTimer() }
        SleepActivityController.shared.clearLeftovers()
    }

    var body: some Scene {
        WindowGroup {
            RootScreen()
                .environment(Main.app)
                .environment(Main.stage)
                .environment(Main.screening)
                .preferredColorScheme(Main.app.settings.appearance.colorScheme)
                .tint(Color(.brand))
                .onOpenURL { Main.stage.open(url: $0, app: Main.app) }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
                    Main.stage.open(key: id, app: Main.app)
                }
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .background:
                Main.app.saveState()
                QuickActions.update(Main.app.library)
            case .active:
                Task { await Main.app.sources.refresh() }
            default:
                break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// iPhone pages are portrait; only the player turns. iPad turns everywhere.
    static var allowed: UIInterfaceOrientationMask = UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.allowed
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { QuickActions.perform(item) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    func applicationWillTerminate(_ application: UIApplication) {
        Main.app.saveState()
    }
}

/// Only here for Home Screen quick actions, which SwiftUI has no modifier for.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        QuickActions.perform(item)
        return true
    }
}

/// Touch and hold on the app's icon: the last thing watched, Tonight and Search.
enum QuickActions {
    static func update(_ library: Library) {
        var items: [UIApplicationShortcutItem] = []
        if let item = library.continueWatching.first {
            let line = item.season.flatMap { season in item.episode.map { "S\(season), E\($0)" } }
            items.append(UIApplicationShortcutItem(type: "resume", localizedTitle: item.title.name,
                                                   localizedSubtitle: line ?? "Continue Watching",
                                                   icon: UIApplicationShortcutIcon(systemImageName: "play.fill")))
        }
        items.append(UIApplicationShortcutItem(type: "tonight", localizedTitle: "Tonight",
                                               localizedSubtitle: "Fit a film to your evening",
                                               icon: UIApplicationShortcutIcon(systemImageName: "moon.stars")))
        items.append(UIApplicationShortcutItem(type: "search", localizedTitle: "Search", localizedSubtitle: nil,
                                               icon: UIApplicationShortcutIcon(systemImageName: "magnifyingglass")))
        UIApplication.shared.shortcutItems = items
    }

    static func perform(_ item: UIApplicationShortcutItem) {
        switch item.type {
        case "resume":
            if let item = Main.app.library.continueWatching.first { Main.app.playback.resume(item) }
        case "tonight": Main.stage.openTonight(minutes: nil)
        default: Main.stage.tab = .search
        }
    }
}

/// Watchlist and Continue Watching in the iPhone's own search.
enum Spotlight {
    static func index(_ library: Library) async {
        var seen = Set<TitleRef>()
        let titles = (library.continueWatching.map(\.title) + library.watchlist).filter { seen.insert($0.ref).inserted }
        var items: [CSSearchableItem] = []
        for title in titles.prefix(100) {
            let attributes = CSSearchableItemAttributeSet(contentType: .movie)
            attributes.title = title.name
            attributes.contentDescription = title.overview
            if let url = TMDBImage.url(title.posterPath, kind: .poster, pixels: 185),
               let image = await ImagePipeline.shared.image(url, pixels: 185) {
                attributes.thumbnailData = UIImage(cgImage: image).jpegData(compressionQuality: 0.8)
            }
            items.append(CSSearchableItem(uniqueIdentifier: title.ref.description, domainIdentifier: "library",
                                          attributeSet: attributes))
        }
        let index = CSSearchableIndex.default()
        try? await index.deleteSearchableItems(withDomainIdentifiers: ["library"])
        if !items.isEmpty { try? await index.indexSearchableItems(items) }
    }
}
