import Observation
import OpenStreamCore
import SwiftUI

@Observable
final class TitlePageModel {
    private(set) var details: LoadState<TitleDetails> = .loading
    private(set) var season: LoadState<Season> = .loading
    private(set) var seasonNumber: Int?
    @ObservationIgnored private let tmdb: TMDB
    @ObservationIgnored private let ref: TitleRef
    @ObservationIgnored private var task: Task<Void, Never>?

    init(ref: TitleRef, tmdb: TMDB) {
        self.ref = ref
        self.tmdb = tmdb
    }

    func load(startingAt season: Int?) async {
        guard details.value == nil else { return }
        do {
            let loaded = try await tmdb.details(ref)
            withAnimation(.smooth) { details = .loaded(loaded) }
            guard ref.kind == .tv else { return }
            let seasons = loaded.playableSeasons
            if let number = seasons.first(where: { $0.number == season })?.number ?? seasons.first?.number { show(number) }
        } catch is CancellationError {
        } catch {
            details = .failed(error.friendlyMessage)
        }
    }

    func retry(startingAt season: Int?) async {
        details = .loading
        await load(startingAt: season)
    }

    func show(_ number: Int) {
        guard number != seasonNumber || season.value == nil else { return }
        seasonNumber = number
        season = .loading
        task?.cancel()
        task = Task {
            do {
                let loaded = try await tmdb.season(ref.id, number: number)
                guard !Task.isCancelled else { return }
                withAnimation(.smooth) { season = .loaded(loaded) }
            } catch is CancellationError {
            } catch {
                season = .failed(error.friendlyMessage)
            }
        }
    }
}

/// A film's or series' page, washed in its artwork's colour.
struct TitlePage: View {
    let title: TitleSummary
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model: TitlePageModel?
    @State private var pastHeader = false
    @State private var saved = 0
    @State private var readsAll = false

    private var summary: TitleSummary { model?.details.value?.summary ?? title }
    private var tint: Tint? { Tints.shared[title.posterPath] }
    private var resume: ContinueItem? { app.library.continueItem(for: title.ref) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                header
                if case .failed(let message) = model?.details {
                    LoadFailedView(message: message) { Task { await model?.retry(startingAt: resume?.season) } }
                }
                if let model, let details = model.details.value {
                    if title.kind == .tv { EpisodeList(title: summary, details: details, model: model) }
                    PeopleShelf(details: details)
                    if !details.trailers.isEmpty { TrailerShelf(details: details) }
                    if !details.recommendations.isEmpty {
                        Shelf(title: "More Like This") {
                            ForEach(app.library.visible(details.recommendations)) { PosterTile(title: $0, shelf: "more-\(title.ref)", width: 124) }
                        }
                    }
                    Facts(details: details)
                }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .scrollEdgeEffectHidden(!pastHeader, for: .top)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 330 } action: { _, past in
            withAnimation(.easeInOut(duration: 0.2)) { pastHeader = past }
        }
        .background { TintWash(tint: tint, height: 0.9) }
        .tint(tint?.accent(scheme) ?? Color(.brand))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(title.name).font(.headline).lineLimit(1).opacity(pastHeader ? 1 : 0).accessibilityHidden(!pastHeader)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") { TitleActions(title: summary) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: saved)
        .task {
            await Tints.shared.load(title.posterPath)
        }
        .task {
            if model == nil { model = TitlePageModel(ref: title.ref, tmdb: app.tmdb) }
            await model?.load(startingAt: resume?.season)
            guard title.kind == .movie, let details = model?.details.value else { return }
            app.playback.warm(details, episode: nil)
        }
        // The search starts while the page is being read, so Play is nearly instant.
        .onChange(of: model?.season.value?.number) {
            guard let details = model?.details.value, let season = model?.season.value,
                  resume?.season == nil || resume?.season == season.number,
                  let episode = season.episodes.first(where: { $0.number == resume?.episode }) ?? season.episodes.first(where: \.hasAired)
            else { return }
            app.playback.warm(details, episode: episode)
        }
    }

    // MARK: Header

    private var header: some View {
        let details = model?.details.value
        return VStack(spacing: 0) {
            Color.clear
                .frame(height: sizeClass == .regular ? 520 : 400)
                .overlay {
                    Artwork(path: summary.backdropPath ?? summary.posterPath, kind: .backdrop, width: sizeClass == .regular ? 1000 : 640)
                        // Most title logos are white, so they need the picture's dark foot in light mode too.
                        .overlay {
                            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.65), location: 0.72)], startPoint: .top, endPoint: .bottom)
                        }
                        // The picture dissolves into the wash, so there is no edge to see.
                        .mask { LinearGradient(stops: [.init(color: .black, location: 0.84), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                        .visualEffect { content, proxy in
                            let pull = max(0, proxy.frame(in: .scrollView).minY)
                            return content.scaleEffect(1 + pull / 400, anchor: .bottom)
                        }
                }
                .overlay(alignment: .bottom) {
                    Lettering(name: summary.name, details: details, maxWidth: sizeClass == .regular ? 420 : 290, maxHeight: 110)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 28)
                        .padding(.bottom, sizeClass == .regular ? 88 : 68)
                }
                .accessibilityElement(children: .combine)
            VStack(spacing: 16) {
                Text(factLine(details)).font(.footnote.weight(.medium)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                playRow(details)
                if !summary.overview.isEmpty {
                    Text(summary.overview)
                        .font(.callout)
                        .lineLimit(readsAll ? nil : 4)
                        .frame(maxWidth: 640, alignment: .leading)
                        .contentShape(.rect)
                        .onTapGesture { withAnimation(.smooth) { readsAll.toggle() } }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint(readsAll ? "Shows less" : "Shows all")
                }
            }
            .padding(.horizontal, Metrics.margin)
            .padding(.top, 18)
        }
        .frame(maxWidth: .infinity)
    }

    private func playRow(_ details: TitleDetails?) -> some View {
        VStack(spacing: 12) {
            Button {
                app.playback.play(summary, details: details)
            } label: {
                Label(playLabel, systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .mainButton(tint)
            if let resume, !resume.isNext {
                ProgressView(value: resume.position.fraction)
                    .accessibilityLabel("Watched")
            }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    let isSaved = app.library.isInWatchlist(title.ref)
                    pill(isSaved ? "Saved" : "Watchlist", isSaved ? "bookmark.fill" : "bookmark") {
                        app.library.toggleWatchlist(summary)
                        saved += 1
                    }
                    if let trailer = details?.trailers.first {
                        Link(destination: trailer.url) { pillLabel("Trailer", "movieclapper") }.quietButton()
                    }
                    if title.kind == .movie {
                        let watched = app.library.isWatched(title.ref)
                        pill(watched ? "Watched" : "Mark Watched", watched ? "checkmark.circle.fill" : "checkmark.circle") {
                            app.library.setWatched(!watched, summary)
                            saved += 1
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 460)
    }

    private func pill(_ text: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { pillLabel(text, symbol) }.quietButton()
    }

    private func pillLabel(_ text: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.body).contentTransition(.symbolEffect(.replace))
            Text(text).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 40)
    }

    private var playLabel: String {
        guard title.kind == .tv else { return resume == nil ? "Play" : "Resume" }
        guard let resume, let season = resume.season, let episode = resume.episode else { return "Play First Episode" }
        return "\(resume.isNext ? "Play" : "Resume") S\(season), E\(episode)"
    }

    private func factLine(_ details: TitleDetails?) -> String {
        var parts = [summary.year.map(String.init), details?.certification, details?.runtime.map { Format.minutes(Double($0) * 60) }]
        if title.kind == .tv, let count = details?.playableSeasons.filter({ $0.number > 0 }).count, count > 0 {
            parts.append(count == 1 ? "1 season" : "\(count) seasons")
        }
        parts.append(details?.genres.prefix(2).map(\.name).joined(separator: ", "))
        if title.kind == .movie, let runtime = details?.runtime, resume == nil {
            let end = Date.now.addingTimeInterval(Double(runtime) * 60)
            parts.append("ends at \(end.formatted(date: .omitted, time: .shortened))")
        }
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
}

// MARK: Episodes

private struct EpisodeList: View {
    let title: TitleSummary
    let details: TitleDetails
    let model: TitlePageModel
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Menu {
                    Picker("Season", selection: Binding { model.seasonNumber ?? 1 } set: { model.show($0) }) {
                        ForEach(details.playableSeasons) { Text($0.name).tag($0.number) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(details.playableSeasons.first { $0.number == model.seasonNumber }?.name ?? "Episodes").font(.title3.bold())
                        if details.playableSeasons.count > 1 { Image(systemName: "chevron.up.chevron.down").font(.footnote.bold()) }
                    }
                }
                .buttonStyle(.plain)
                .disabled(details.playableSeasons.count < 2)
                Spacer()
                if let season = model.season.value {
                    let aired = season.episodes.filter(\.hasAired)
                    let all = !aired.isEmpty && aired.allSatisfy { app.library.isWatched(title.ref, season: $0.season, episode: $0.number) }
                    Button(all ? "Mark Season Unwatched" : "Mark Season Watched", systemImage: all ? "checkmark.circle.fill" : "checkmark.circle") {
                        withAnimation { app.library.setWatched(!all, title, episodes: aired) }
                    }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                }
            }
            switch model.season {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, minHeight: 160)
            case .failed(let message):
                LoadFailedView(message: message) { if let number = model.seasonNumber { model.show(number) } }
            case .loaded(let season):
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 20)], spacing: 18) {
                    ForEach(season.episodes) { episode in
                        EpisodeRow(title: title, details: details, episode: episode, episodes: season.episodes)
                    }
                }
            }
        }
        .padding(.horizontal, Metrics.margin)
    }
}

private struct EpisodeRow: View {
    let title: TitleSummary
    let details: TitleDetails
    let episode: Episode
    let episodes: [Episode]
    @Environment(AppModel.self) private var app

    var body: some View {
        let watched = app.library.isWatched(title.ref, season: episode.season, episode: episode.number)
        Button {
            app.playback.play(title, details: details, episode: episode, seasonEpisodes: episodes)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    Artwork(path: episode.stillPath, kind: .still, width: 150, placeholderSymbol: "tv")
                        .frame(width: 138, height: 78)
                        .overlay(alignment: .bottom) {
                            if let position = app.library.position(title.ref, season: episode.season, episode: episode.number), !watched {
                                ProgressView(value: position.fraction).padding(6)
                            }
                        }
                        .clipShape(.rect(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Episode \(episode.number)").font(.caption).foregroundStyle(.secondary)
                        Text(episode.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if watched { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).accessibilityLabel("Watched") }
                }
                if !episode.overview.isEmpty {
                    Text(episode.overview).font(.footnote).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .disabled(!episode.hasAired)
        .opacity(episode.hasAired ? 1 : 0.55)
        .contextMenu {
            Button(watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: watched ? "eye.slash" : "eye") {
                app.library.setWatched(!watched, title, season: episode.season, episode: episode.number)
            }
            Button("Mark All Before as Watched", systemImage: "checkmark.rectangle.stack") {
                app.library.setWatched(true, title, episodes: episodes.filter { $0.number < episode.number && $0.hasAired })
            }
            .disabled(episode.number <= 1)
        }
    }

    private var detail: String {
        [episode.runtime.map { "\($0) min" }, Format.day(episode.airDate)].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

// MARK: Below

private struct PeopleShelf: View {
    let details: TitleDetails

    var body: some View {
        if !details.cast.isEmpty {
            Shelf(title: "Cast") {
                ForEach(details.cast.prefix(24)) { PersonTile(id: $0.id, name: $0.name, detail: $0.role, path: $0.profilePath) }
            }
        }
    }
}

struct PersonTile: View {
    let id: Int
    let name: String
    let detail: String
    let path: String?
    var action: (() -> Void)?

    var body: some View {
        Group {
            if let action {
                Button(action: action) { label }
            } else {
                NavigationLink(value: Place.person(id: id, name: name)) { label }
            }
        }
        .buttonStyle(PressStyle())
    }

    private var label: some View {
        VStack(spacing: 6) {
            Artwork(path: path, kind: .profile, width: 84, placeholderSymbol: "person.fill")
                .frame(width: 84, height: 84)
                .clipShape(.circle)
            Text(name).font(.caption.weight(.semibold))
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(2, reservesSpace: false)
        .multilineTextAlignment(.center)
        .frame(width: 92, alignment: .top)
        .accessibilityElement(children: .combine)
    }
}

private struct TrailerShelf: View {
    let details: TitleDetails

    var body: some View {
        Shelf(title: "Trailers") {
            ForEach(details.trailers.prefix(8)) { trailer in
                Link(destination: trailer.url) {
                    VStack(alignment: .leading, spacing: 6) {
                        // YouTube's own still, so each clip looks like itself.
                        AsyncImage(url: URL(string: "https://i.ytimg.com/vi/\(trailer.key)/mqdefault.jpg")) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
                            Rectangle().fill(.quaternary)
                        }
                        .frame(width: 220, height: 124)
                        .overlay { Image(systemName: "play.fill").foregroundStyle(.white).padding(14).background(.black.opacity(0.45), in: .circle) }
                        .clipShape(.rect(cornerRadius: 14))
                        Text(trailer.name).font(.caption.weight(.medium)).lineLimit(1)
                    }
                    .frame(width: 220, alignment: .leading)
                }
                .buttonStyle(PressStyle())
            }
        }
    }
}

private struct Facts: View {
    let details: TitleDetails

    var body: some View {
        let rows: [(String, String)] = [
            ("Status", details.status), ("Released", Format.day(details.summary.date) ?? ""),
            ("Original title", details.originalName == details.summary.name ? "" : details.originalName),
            ("Made by", details.crew.prefix(4).map { "\($0.name) (\($0.role))" }.joined(separator: ", ")),
            ("Studios", details.studios.prefix(3).joined(separator: ", ")),
        ].filter { !$0.1.isEmpty }
        VStack(alignment: .leading, spacing: 14) {
            Text("About").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if !details.tagline.isEmpty { Text(details.tagline).font(.callout.italic()).foregroundStyle(.secondary) }
            ForEach(rows, id: \.0) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.0).font(.caption).foregroundStyle(.secondary)
                    Text(row.1).font(.subheadline).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, Metrics.margin)
    }
}
