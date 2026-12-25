import Observation
import OpenStreamCore
import SwiftUI
import UIKit
import UserNotifications

@Observable
final class Schedule {
    private(set) var state: LoadState<[UpcomingEntry]> = .loading

    func load(_ library: Library, tmdb: TMDB, fresh: Bool = false) async {
        let titles = Upcoming.candidates(watchlist: library.watchlist, continueWatching: library.continueWatching, history: library.history)
        let window = Upcoming.window()
        var entries: [UpcomingEntry] = []
        var failures = 0
        await withTaskGroup(of: [UpcomingEntry]?.self) { group in
            // A few at a time: this can be sixty series.
            var pending = titles.makeIterator()
            func next() { if let title = pending.next() { group.addTask { await Self.read(title, tmdb: tmdb, window: window, fresh: fresh) } } }
            for _ in 0..<6 { next() }
            for await found in group {
                if let found { entries += found } else { failures += 1 }
                next()
            }
        }
        guard !Task.isCancelled else { return }
        state = failures > 0 && failures == titles.count ? .failed("Upcoming couldn't be read. Check your connection.") : .loaded(Upcoming.sorted(entries))
    }

    private nonisolated static func read(_ title: TitleSummary, tmdb: TMDB, window: DateInterval, fresh: Bool) async -> [UpcomingEntry]? {
        guard let details = try? await tmdb.details(title.ref, fresh: fresh) else { return nil }
        if title.kind == .movie { return Upcoming.film(details.summary, window: window).map { [$0] } ?? [] }
        var seasons: [Season] = []
        for number in Upcoming.seasonsToRead(details) {
            if let season = try? await tmdb.season(title.ref.id, number: number, fresh: fresh) { seasons.append(season) }
        }
        return Upcoming.entries(title: title, details: details, seasons: seasons, window: window)
    }
}

/// Reminders are plain local notifications, which need no server and survive sideloading.
@Observable
final class Reminders {
    static let shared = Reminders()
    private(set) var ids: Set<String> = []
    var isDenied = false

    func read() async {
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        ids = Set(pending.map(\.identifier))
    }

    func toggle(_ entry: UpcomingEntry) async {
        let center = UNUserNotificationCenter.current()
        if ids.remove(entry.id) != nil {
            center.removePendingNotificationRequests(withIdentifiers: [entry.id])
            return
        }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { isDenied = true; return }
        let content = UNMutableNotificationContent()
        content.title = entry.title.name
        content.body = entry.episode.map { "Season \($0.season), episode \($0.number) is out today: \($0.name)" } ?? "Out today."
        content.sound = .default
        // TMDB knows the day and not the hour, so the evening is the honest time to say so.
        var when = Calendar.current.dateComponents([.year, .month, .day], from: entry.day)
        when.hour = 18
        let request = UNNotificationRequest(identifier: entry.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
        if (try? await center.add(request)) != nil { ids.insert(entry.id) }
    }
}

struct UpcomingPage: View {
    @Environment(AppModel.self) private var app
    @State private var schedule = Schedule()

    var body: some View {
        let today = Calendar.current.startOfDay(for: .now)
        Group {
            switch schedule.state {
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message): LoadFailedView(message: message) { Task { await schedule.load(app.library, tmdb: app.tmdb, fresh: true) } }
            case .loaded(let entries):
                if entries.isEmpty {
                    ContentUnavailableView("Nothing Coming Up", systemImage: "calendar", description: Text("New episodes of what you watch and films you've saved appear here."))
                } else {
                    let days = Dictionary(grouping: entries, by: \.day)
                    List {
                        ForEach(days.keys.filter { $0 >= today }.sorted(), id: \.self) { section($0, days[$0] ?? [], today: today) }
                        ForEach(days.keys.filter { $0 < today }.sorted(by: >), id: \.self) { section($0, days[$0] ?? [], today: today) }
                    }
                }
            }
        }
        .navigationTitle("Upcoming")
        .refreshable { await schedule.load(app.library, tmdb: app.tmdb, fresh: true) }
        .task {
            await Reminders.shared.read()
            await schedule.load(app.library, tmdb: app.tmdb)
        }
        .alert("Notifications Are Off", isPresented: Binding { Reminders.shared.isDenied } set: { Reminders.shared.isDenied = $0 }) {
            if let url = URL(string: UIApplication.openSettingsURLString) { Link("Open Settings", destination: url) }
            Button("OK", role: .cancel) {}
        } message: {
            Text("Turn them on in Settings to be reminded.")
        }
    }

    private func section(_ day: Date, _ entries: [UpcomingEntry], today: Date) -> some View {
        Section(name(day, today: today)) {
            ForEach(entries) { entry in
                HStack(spacing: 12) {
                    NavigationLink(value: Place.title(entry.title, source: "upcoming-\(entry.id)")) {
                        HStack(spacing: 12) {
                            Artwork(path: entry.episode?.stillPath ?? entry.title.backdropPath, kind: .still, width: 92, placeholderSymbol: "tv")
                                .frame(width: 88, height: 50).clipShape(.rect(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(entry.episode.map { "S\($0.season), E\($0.number)  \($0.name)" } ?? "Film").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    if day > today {
                        let isSet = Reminders.shared.ids.contains(entry.id)
                        Button(isSet ? "Remove Reminder" : "Remind Me", systemImage: isSet ? "bell.fill" : "bell") {
                            Task { await Reminders.shared.toggle(entry) }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .contentTransition(.symbolEffect(.replace))
                        .sensoryFeedback(.success, trigger: isSet)
                    }
                }
            }
        }
    }

    private func name(_ day: Date, today: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInTomorrow(day) { return "Tomorrow" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}
