import Foundation
import Observation
import OpenStreamCore
import SwiftUI

/// The viewer's preferences, kept in UserDefaults under `openstream.*`. Each one is read where it
/// matters (the player, the browse pages, the subtitle overlay), so changing it takes effect at once.
@Observable
final class AppSettings {
    // MARK: General

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: Self { self }
        var name: String { rawValue.capitalized }
        var colorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light: .light
            case .dark: .dark
            }
        }
    }

    var appearance: Appearance { didSet { save(appearance.rawValue, Keys.appearance) } }
    /// Where a new window opens.
    var startPage: StartPage { didSet { save(startPage.rawValue, Keys.startPage) } }
    /// The featured carousel moves on by itself (it never does with Reduce Motion on).
    var heroAdvances: Bool { didSet { save(heroAdvances, Keys.heroAdvances) } }
    /// Titles stand behind the people in their pictures, which shift with the pointer.
    var showsDepth: Bool { didSet { save(showsDepth, Keys.depth) } }
    /// Pages and the player's black bars glow in the film's own colours.
    var showsFilmLight: Bool { didSet { save(showsFilmLight, Keys.filmLight) } }
    var showsContinueOnHome: Bool { didSet { save(showsContinueOnHome, Keys.continueOnHome) } }
    /// Home's rows in the viewer's order, by `BrowseModel.ShelfSpec.key`; empty is the default order.
    var homeRows: [String] { didSet { save(homeRows, Keys.homeRows) } }
    var hiddenHomeRows: [String] { didSet { save(hiddenHomeRows, Keys.hiddenHomeRows) } }
    /// Nothing watched is remembered: no positions, Continue Watching or history.
    var pausesHistory: Bool { didSet { save(pausesHistory, Keys.pausesHistory) } }
    var checksForUpdates: Bool { didSet { save(checksForUpdates, Keys.checksForUpdates) } }
    /// Where host names are looked up; new requests follow a change at once.
    var dns: DNSChoice {
        didSet {
            save(dns.rawValue, Keys.dns)
            if dns != oldValue { EncryptedDNS.use(dns) }
        }
    }

    enum StartPage: String, CaseIterable, Identifiable {
        case home, movies, shows, anime, watchlist
        var id: Self { self }
        var item: SidebarItem {
            switch self {
            case .home: .home
            case .movies: .movies
            case .shows: .shows
            case .anime: .anime
            case .watchlist: .watchlist
            }
        }
        var name: String { item.name }
    }

    // MARK: Playback

    /// The player picks the first good stream itself; off, it waits for the viewer to choose.
    var startsAutomatically: Bool { didSet { save(startsAutomatically, Keys.autoStart) } }
    /// Pick up where the viewer left off; off, everything starts from the beginning.
    var resumesPlayback: Bool { didSet { save(resumesPlayback, Keys.resume) } }
    /// The next episode starts by itself when one ends.
    var autoplaysNextEpisode: Bool { didSet { save(autoplaysNextEpisode, Keys.autoplay) } }
    var nextEpisodeCountdown: Int { didSet { save(nextEpisodeCountdown, Keys.countdown) } }
    /// Intros and recaps are skipped without asking (anime with known times).
    var skipsIntros: Bool { didSet { save(skipsIntros, Keys.skipIntros) } }
    /// 0 = as good as the stream and connection allow.
    var maxQuality: Int { didSet { save(maxQuality, Keys.maxQuality) } }
    /// The spoken language last picked in the player ("hi"), tried first next time; nil = the stream's own. English
    /// to begin with, as on Windows.
    var audioLanguage: String? { didSet { save(audioLanguage ?? "", Keys.audioLanguage) } }

    /// The same for anime, where many people want the original even though they watch everything
    /// else in their own language; nil follows the choice above.
    var animeAudioLanguage: String? { didSet { save(animeAudioLanguage, Keys.animeAudioLanguage) } }

    func audioLanguage(isAnime: Bool) -> String? { (isAnime ? animeAudioLanguage : nil) ?? audioLanguage }

    /// A language picked in the player is kept for the next title.
    func rememberAudio(_ language: String, isAnime: Bool) {
        if isAnime { animeAudioLanguage = language } else { audioLanguage = language }
    }

    static let qualities = [0, 2160, 1080, 720, 480]

    var streamQualityCap: StreamQuality? {
        switch maxQuality {
        case 2160: .q2160
        case 1080: .q1080
        case 720: .q720
        case 480: .q480
        default: nil
        }
    }

    // MARK: Subtitles

    /// The language subtitles turn on in ("en"), or nil when they're off.
    var subtitleLanguage: String? { didSet { save(subtitleLanguage, Keys.subtitles) } }
    var prefersSDH: Bool { didSet { save(prefersSDH, Keys.sdh) } }
    var subtitleSize: SubtitleSize { didSet { save(subtitleSize.rawValue, Keys.subtitleSize) } }
    var subtitleColor: SubtitleColor { didSet { save(subtitleColor.rawValue, Keys.subtitleColor) } }
    var subtitleBackground: SubtitleBackground { didSet { save(subtitleBackground.rawValue, Keys.subtitleBackground) } }

    enum SubtitleSize: String, CaseIterable, Identifiable {
        case small, medium, large, extraLarge
        var id: Self { self }
        var name: String { self == .extraLarge ? "Extra Large" : rawValue.capitalized }
        /// Of the picture's height.
        var fraction: CGFloat {
            switch self {
            case .small: 0.034
            case .medium: 0.042
            case .large: 0.052
            case .extraLarge: 0.064
            }
        }
    }

    enum SubtitleColor: String, CaseIterable, Identifiable {
        case white, yellow
        var id: Self { self }
        var name: String { rawValue.capitalized }
        var color: Color { self == .white ? .white : Color(red: 1, green: 0.92, blue: 0.3) }
    }

    enum SubtitleBackground: String, CaseIterable, Identifiable {
        case none, translucent, solid
        var id: Self { self }
        var name: String { rawValue.capitalized }
        var opacity: Double {
            switch self {
            case .none: 0
            case .translucent: 0.55
            case .solid: 0.9
            }
        }
    }

    // MARK: Storage

    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Keys {
        static let appearance = "openstream.appearance"
        static let startPage = "openstream.startPage"
        static let heroAdvances = "openstream.home.heroAdvances"
        static let depth = "openstream.appearance.depth"
        static let filmLight = "openstream.appearance.filmLight"
        static let continueOnHome = "openstream.home.continueWatching"
        static let homeRows = "openstream.home.rows"
        static let hiddenHomeRows = "openstream.home.hiddenRows"
        static let pausesHistory = "openstream.library.pausesHistory"
        static let checksForUpdates = "openstream.updates.automatic"
        static let dns = "openstream.network.dns"
        static let autoStart = "openstream.player.autoStart"
        static let resume = "openstream.player.resume"
        static let autoplay = "openstream.player.autoplayNext"
        static let countdown = "openstream.player.countdown"
        static let skipIntros = "openstream.player.skipIntros"
        static let maxQuality = "openstream.player.maxQuality"
        static let animeAudioLanguage = "openstream.player.animeAudioLanguage"
        static let audioLanguage = "openstream.player.audioLanguage"
        static let subtitles = "openstream.subtitles.language"
        static let sdh = "openstream.subtitles.sdh"
        static let subtitleSize = "openstream.subtitles.size"
        static let subtitleColor = "openstream.subtitles.color"
        static let subtitleBackground = "openstream.subtitles.background"
    }

    init() {
        defaults.register(defaults: [
            Keys.heroAdvances: true, Keys.depth: true, Keys.filmLight: true, Keys.continueOnHome: true, Keys.checksForUpdates: true, Keys.autoStart: true, Keys.resume: true,
            Keys.autoplay: true, Keys.countdown: 8, Keys.maxQuality: 1080, Keys.audioLanguage: "en",
        ])
        appearance = Appearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        startPage = StartPage(rawValue: defaults.string(forKey: Keys.startPage) ?? "") ?? .home
        heroAdvances = defaults.bool(forKey: Keys.heroAdvances)
        showsDepth = defaults.bool(forKey: Keys.depth)
        showsFilmLight = defaults.bool(forKey: Keys.filmLight)
        showsContinueOnHome = defaults.bool(forKey: Keys.continueOnHome)
        homeRows = defaults.stringArray(forKey: Keys.homeRows) ?? []
        hiddenHomeRows = defaults.stringArray(forKey: Keys.hiddenHomeRows) ?? []
        pausesHistory = defaults.bool(forKey: Keys.pausesHistory)
        checksForUpdates = defaults.bool(forKey: Keys.checksForUpdates)
        dns = DNSChoice(rawValue: defaults.string(forKey: Keys.dns) ?? "") ?? .adguard
        startsAutomatically = defaults.bool(forKey: Keys.autoStart)
        resumesPlayback = defaults.bool(forKey: Keys.resume)
        autoplaysNextEpisode = defaults.bool(forKey: Keys.autoplay)
        nextEpisodeCountdown = defaults.integer(forKey: Keys.countdown)
        skipsIntros = defaults.bool(forKey: Keys.skipIntros)
        maxQuality = defaults.integer(forKey: Keys.maxQuality)
        // An empty string is the viewer's own "no preference"; nothing saved means the default.
        audioLanguage = defaults.string(forKey: Keys.audioLanguage).flatMap { $0.isEmpty ? nil : $0 }
        animeAudioLanguage = defaults.string(forKey: Keys.animeAudioLanguage)
        subtitleLanguage = defaults.string(forKey: Keys.subtitles)
        prefersSDH = defaults.bool(forKey: Keys.sdh)
        subtitleSize = SubtitleSize(rawValue: defaults.string(forKey: Keys.subtitleSize) ?? "") ?? .medium
        subtitleColor = SubtitleColor(rawValue: defaults.string(forKey: Keys.subtitleColor) ?? "") ?? .white
        subtitleBackground = SubtitleBackground(rawValue: defaults.string(forKey: Keys.subtitleBackground) ?? "") ?? .translucent
    }

    private func save(_ value: Any?, _ key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// Everything back as it was when the app was new.
    func reset() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("openstream.") && !key.hasPrefix("openstream.sources") {
            defaults.removeObject(forKey: key)
        }
        let fresh = AppSettings()
        appearance = fresh.appearance
        startPage = fresh.startPage
        heroAdvances = fresh.heroAdvances
        showsDepth = fresh.showsDepth
        showsFilmLight = fresh.showsFilmLight
        showsContinueOnHome = fresh.showsContinueOnHome
        homeRows = fresh.homeRows
        hiddenHomeRows = fresh.hiddenHomeRows
        pausesHistory = fresh.pausesHistory
        checksForUpdates = fresh.checksForUpdates
        dns = fresh.dns
        startsAutomatically = fresh.startsAutomatically
        resumesPlayback = fresh.resumesPlayback
        autoplaysNextEpisode = fresh.autoplaysNextEpisode
        nextEpisodeCountdown = fresh.nextEpisodeCountdown
        skipsIntros = fresh.skipsIntros
        maxQuality = fresh.maxQuality
        audioLanguage = fresh.audioLanguage
        animeAudioLanguage = fresh.animeAudioLanguage
        subtitleLanguage = fresh.subtitleLanguage
        prefersSDH = fresh.prefersSDH
        subtitleSize = fresh.subtitleSize
        subtitleColor = fresh.subtitleColor
        subtitleBackground = fresh.subtitleBackground
    }
}
