import AppIntents
import Foundation
import OpenStreamCore

/// A film or series Siri and Shortcuts can name; found by searching TMDB.
nonisolated struct TitleEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Film or Series"
    static let defaultQuery = TitleEntityQuery()

    var id: String
    var name: String
    var detail: String
    var poster: URL?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)", image: poster.map { .init(url: $0) })
    }

    init(_ title: TitleSummary) {
        id = title.ref.description
        name = title.name
        detail = [title.kind.displayName, title.year.map(String.init)].compactMap { $0 }.joined(separator: ", ")
        poster = TMDBImage.url(title.posterPath, kind: .poster, pixels: 185)
    }
}

nonisolated struct TitleEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [TitleEntity] {
        var found: [TitleEntity] = []
        for id in identifiers {
            let parts = id.split(separator: ":")
            guard parts.count == 2, let kind = MediaKind(rawValue: String(parts[0])), let number = Int(parts[1]) else { continue }
            if let details = try? await Main.app.tmdb.details(TitleRef(kind: kind, id: number)) { found.append(TitleEntity(details.summary)) }
        }
        return found
    }

    @MainActor func entities(matching string: String) async throws -> [TitleEntity] {
        try await Main.app.tmdb.search(string).titles.prefix(12).map(TitleEntity.init)
    }

    @MainActor func suggestedEntities() async throws -> [TitleEntity] {
        let library = Main.app.library
        return (library.continueWatching.map(\.title) + library.watchlist).prefix(12).map(TitleEntity.init)
    }
}

struct PlayTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Play a Film or Series"
    static let description = IntentDescription("Plays a film, or a series from where you left off.")
    static let openAppWhenRun = true

    @Parameter(title: "Title") var target: TitleEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$target)") }

    @MainActor func perform() async throws -> some IntentResult {
        let parts = target.id.split(separator: ":")
        guard parts.count == 2, let kind = MediaKind(rawValue: String(parts[0])), let id = Int(parts[1]) else { return .result() }
        let details = try await Main.app.tmdb.details(TitleRef(kind: kind, id: id))
        Main.app.playback.play(details.summary, details: details)
        return .result()
    }
}

nonisolated struct ContinueWatchingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Watching"
    static let description = IntentDescription("Picks up the last thing you were watching.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let item = Main.app.library.continueWatching.first else {
            return .result(dialog: "There's nothing to pick up yet.")
        }
        Main.app.playback.resume(item)
        return .result(dialog: "Resuming \(item.title.name).")
    }
}

struct FitMyTimeIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Something That Fits"
    static let description = IntentDescription("Opens Tonight with films or episodes no longer than the time you have.")
    static let openAppWhenRun = true

    @Parameter(title: "Minutes", default: 90, inclusiveRange: (20, 240)) var minutes: Int

    static var parameterSummary: some ParameterSummary { Summary("Find something that fits \(\.$minutes) minutes") }

    @MainActor func perform() async throws -> some IntentResult {
        AppHooks.openTonight?(minutes)
        return .result()
    }
}

nonisolated struct OpenStreamShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueWatchingIntent(), phrases: ["Continue watching in \(.applicationName)", "Resume \(.applicationName)"],
                    shortTitle: "Continue Watching", systemImageName: "play.fill")
        AppShortcut(intent: FitMyTimeIntent(), phrases: ["What fits my evening in \(.applicationName)", "Find something in \(.applicationName)"],
                    shortTitle: "Fit My Time", systemImageName: "moon.stars")
        AppShortcut(intent: PlayTitleIntent(), phrases: ["Play something in \(.applicationName)", "Play \(\.$target) in \(.applicationName)"],
                    shortTitle: "Play a Title", systemImageName: "film")
    }
}
