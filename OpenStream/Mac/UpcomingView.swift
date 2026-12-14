import OpenStreamCore
import SwiftUI

/// The schedule behind Upcoming: read when the page opens, again after an hour or when what the
/// viewer follows changes.
@Observable
final class UpcomingModel {
    private(set) var state: LoadState<[UpcomingEntry]> = .loading
    @ObservationIgnored private let tmdb: TMDB
    @ObservationIgnored private var loadedFor: [TitleRef] = []
    @ObservationIgnored private var loadedAt: Date = .distantPast
    @ObservationIgnored private var task: Task<Void, Never>?

    init(tmdb: TMDB) {
        self.tmdb = tmdb
    }

    func loadIfNeeded(_ titles: [TitleSummary]) {
        let refs = titles.map(\.ref)
        guard refs != loadedFor || Date.now.timeIntervalSince(loadedAt) > 3600 || state.value == nil else { return }
        load(titles)
    }

    func load(_ titles: [TitleSummary], fresh: Bool = false) {
        loadedFor = titles.map(\.ref)
        loadedAt = .now
        task?.cancel()
        let tmdb = tmdb
        task = Task {
            let window = Upcoming.window()
            var entries: [UpcomingEntry] = []
            var failures = 0
            // A few titles at a time: TMDB answers fast, and most come from the cache.
            await withTaskGroup(of: Reading.self) { group in
                var pending = titles.makeIterator()
                for _ in 0..<6 {
                    guard let title = pending.next() else { break }
                    group.addTask { await Self.entries(for: title, tmdb: tmdb, window: window, fresh: fresh) }
                }
                for await result in group {
                    entries += result.entries
                    if result.failed { failures += 1 }
                    if let title = pending.next() {
                        group.addTask { await Self.entries(for: title, tmdb: tmdb, window: window, fresh: fresh) }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            if failures > 0, failures == titles.count {
                state = .failed("Upcoming couldn't be read. Check your connection and try again.")
            } else {
                state = .loaded(Upcoming.sorted(entries))
            }
        }
    }

    /// What one title gave, and whether its details couldn't be read: when every title failed the
    /// page says so rather than claiming nothing is coming.
    private nonisolated struct Reading: Sendable {
        var entries: [UpcomingEntry] = []
        var failed = false
    }

    private nonisolated static func entries(for title: TitleSummary, tmdb: TMDB, window: DateInterval,
                                            fresh: Bool) async -> Reading {
        let details = try? await tmdb.details(title.ref, fresh: fresh)
        if title.kind == .movie {
            // The Watchlist's copy may be old; the details carry the current release date.
            let current = details?.summary ?? title
            return Reading(entries: Upcoming.film(current, window: window).map { [$0] } ?? [], failed: details == nil)
        }
        guard let details else { return Reading(failed: true) }
        var seasons: [Season] = []
        for number in Upcoming.seasonsToRead(details) {
            if let season = try? await tmdb.season(title.ref.id, number: number, fresh: fresh) { seasons.append(season) }
        }
        return Reading(entries: Upcoming.entries(title: title, details: details, seasons: seasons, window: window))
    }
}

/// What's coming from the series and films the viewer follows, day by day, as a calendar list.
struct UpcomingView: View {
    @Environment(AppModel.self) private var app

    private var titles: [TitleSummary] {
        Upcoming.candidates(watchlist: app.library.watchlist, continueWatching: app.library.continueWatching,
                            history: app.library.history)
    }

    var body: some View {
        let model = app.upcoming
        Group {
            if titles.isEmpty {
                ContentUnavailableView("Nothing to Follow Yet", systemImage: "calendar",
                                       description: Text("New episodes of the series you watch and the films on your Watchlist show here as they come out."))
            } else {
                switch model.state {
                case .failed(let message):
                    LoadFailedView(message: message) { model.load(titles, fresh: true) }
                case .loaded(let entries) where entries.isEmpty:
                    ContentUnavailableView("Nothing Coming Up", systemImage: "calendar",
                                           description: Text("No new episodes or releases in the next three months from what you follow."))
                default:
                    schedule(model.state.value)
                }
            }
        }
        .navigationTitle("Upcoming")
        .task(id: titles.map(\.ref)) { model.loadIfNeeded(titles) }
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { model.load(titles, fresh: true) }
                    .disabled(titles.isEmpty)
            }
        }
    }

    private func schedule(_ entries: [UpcomingEntry]?) -> some View {
        let today = Calendar.current.startOfDay(for: .now)
        let all = entries ?? []
        let coming = Dictionary(grouping: all.filter { $0.day >= today }, by: \.day).sorted { $0.key < $1.key }
        let aired = all.filter { $0.day < today }.reversed()
        return List {
            ForEach(coming, id: \.key) { day, items in
                Section(Self.heading(day)) {
                    ForEach(items) { UpcomingRow(entry: $0, showsDay: false) }
                }
            }
            if !aired.isEmpty {
                Section("Recently Aired") {
                    ForEach(Array(aired)) { UpcomingRow(entry: $0, showsDay: true) }
                }
            }
        }
        .listStyle(.inset)
        .overlay {
            if entries == nil { ProgressView() }
        }
    }

    /// "Today", "Tomorrow", then "Friday, 19 December", in the viewer's own words for days.
    private static func heading(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInTomorrow(day) { return "Tomorrow" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

private struct UpcomingRow: View {
    let entry: UpcomingEntry
    let showsDay: Bool

    var body: some View {
        NavigationLink(value: Route.title(entry.title)) {
            HStack(spacing: 14) {
                Artwork(path: entry.episode?.stillPath ?? entry.title.backdropPath, kind: .still, width: 112,
                        placeholderSymbol: entry.title.kind == .movie ? "film" : "tv")
                    .frame(width: 112, height: 63)
                    .clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title.name).font(.headline)
                    Text(detail).foregroundStyle(.secondary)
                }
                Spacer()
                if showsDay {
                    Text(entry.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .contextMenu { TitleMenuItems(title: entry.title) }
    }

    private var detail: String {
        guard let episode = entry.episode else { return "Film release" }
        let label = "S\(episode.season), E\(episode.number) · \(episode.name)"
        return episode.number == 1 ? "\(label) · Season Premiere" : label
    }
}
