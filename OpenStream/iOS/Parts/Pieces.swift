import OpenStreamCore
import SwiftUI

enum Format {
    /// "1h 42m", or "42 min" under an hour.
    static func minutes(_ seconds: Double) -> String {
        let total = max(1, Int((seconds / 60).rounded()))
        return total < 60 ? "\(total) min" : total % 60 == 0 ? "\(total / 60)h" : "\(total / 60)h \(total % 60)m"
    }

    /// "1:02:09"
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func day(_ text: String) -> String? {
        TMDBDate.parse(text)?.formatted(date: .abbreviated, time: .omitted)
    }
}

extension TitleSummary {
    var facts: String {
        [kind == .movie ? "Film" : "Series", year.map(String.init), rating > 0 ? "\(rating.formatted(.number.precision(.fractionLength(1)))) rating" : nil]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }

    var tmdbURL: URL { URL(string: "https://www.themoviedb.org/\(ref.kind.rawValue)/\(ref.id)")! }
}

/// Presses in under the finger; the lift back is what makes a tap feel answered.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.35), value: configuration.isPressed)
    }
}

/// A poster that opens its title, growing into the page. `shelf` keeps the same film in two rows
/// from claiming one transition.
struct PosterTile: View {
    let title: TitleSummary
    let shelf: String
    var width: CGFloat?
    var showsCaption = false
    var list: UserList?
    @Environment(AppModel.self) private var app
    @Environment(\.zoomSpace) private var space

    private var source: String { "\(shelf)-\(title.ref)" }

    var body: some View {
        NavigationLink(value: Place.title(title, source: source)) {
            VStack(alignment: .leading, spacing: 7) {
                Color.clear
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .overlay { Artwork(path: title.posterPath, kind: .poster, width: width ?? 170, placeholderSymbol: "film") }
                    .overlay(alignment: .topTrailing) {
                        if app.library.isWatched(title.ref) {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                                .padding(7)
                        }
                    }
                    .clipShape(.rect(cornerRadius: Metrics.radius))
                    .overlay { RoundedRectangle(cornerRadius: Metrics.radius).strokeBorder(.white.opacity(0.1), lineWidth: 0.5) }
                    .zoomSource(source, in: space)
                if showsCaption {
                    Text(title.name).font(.footnote.weight(.medium)).lineLimit(1)
                }
            }
            .frame(width: width)
        }
        .buttonStyle(PressStyle())
        .contextMenu { TitleActions(title: title, list: list) } preview: { TitlePreview(title: title).environment(app) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title.name), \(title.facts)")
        .accessibilityAddTraits(.isButton)
        .loadingPlaceholder(title.isPlaceholder)
    }
}

/// What touch and hold lifts out of a poster: the wide picture and what it's about.
struct TitlePreview: View {
    let title: TitleSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Artwork(path: title.backdropPath ?? title.posterPath, kind: .backdrop, width: 340, placeholderSymbol: "film")
                .frame(width: 340, height: 191)
            VStack(alignment: .leading, spacing: 6) {
                Text(title.name).font(.title3.bold())
                Text(title.facts).font(.caption).foregroundStyle(.secondary)
                Text(title.overview).font(.subheadline).lineLimit(5)
            }
            .padding(16)
        }
        .frame(width: 340, alignment: .leading)
    }
}

/// Everything that can be done with a title without opening it.
struct TitleActions: View {
    let title: TitleSummary
    var list: UserList?
    @Environment(AppModel.self) private var app

    var body: some View {
        let library = app.library
        Button("Play", systemImage: "play.fill") { app.playback.play(title) }
        let saved = library.isInWatchlist(title.ref)
        Button(saved ? "Remove from Watchlist" : "Add to Watchlist", systemImage: saved ? "bookmark.slash" : "bookmark") {
            library.toggleWatchlist(title)
        }
        AddToListItems(title: title)
        if let list {
            Button("Remove from \(list.name)", systemImage: "minus.circle") { library.remove(title.ref, fromList: list.id) }
        }
        Divider()
        if title.kind == .movie {
            let watched = library.isWatched(title.ref)
            Button(watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: watched ? "eye.slash" : "eye") {
                library.setWatched(!watched, title)
            }
        }
        ShareLink(item: title.tmdbURL, subject: Text(title.name))
        if library.isHidden(title.ref) {
            Button("Show While Browsing", systemImage: "eye") { library.unhide(title.ref) }
        } else {
            Button("Hide While Browsing", systemImage: "hand.raised", role: .destructive) { withAnimation { library.hide(title) } }
        }
    }
}

struct AddToListItems: View {
    let title: TitleSummary
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu("Add to List", systemImage: "text.badge.plus") {
            ForEach(app.library.lists) { list in
                Toggle(list.name, isOn: Binding { app.library.isInList(list.id, title.ref) } set: { _ in app.library.toggle(title, inList: list.id) })
            }
            Divider()
            Button("New List", systemImage: "plus") { app.listNaming = .new(title) }
        }
    }
}

/// A row's name, which opens the whole list when there is one.
struct ShelfHeader: View {
    let title: String
    var place: Place?

    var body: some View {
        Group {
            if let place {
                NavigationLink(value: place) {
                    HStack(spacing: 5) {
                        Text(title)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            } else {
                Text(title)
            }
        }
        .font(.title3.bold())
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, Metrics.margin)
    }
}

struct Shelf<Content: View>: View {
    let title: String
    var place: Place?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeader(title: title, place: place)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) { content }
                    .scrollTargetLayout()
            }
            .contentMargins(.horizontal, Metrics.margin, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }
}

/// Something half-watched: the still it stopped in, and how much is left. Tapping carries on.
struct ContinueTile: View {
    let item: ContinueItem
    var width: CGFloat = 270
    @Environment(AppModel.self) private var app
    @Environment(Stage.self) private var stage

    var body: some View {
        Button { app.playback.resume(item) } label: {
            ZStack(alignment: .bottomLeading) {
                Artwork(path: item.stillPath ?? item.title.backdropPath, kind: .backdrop, width: width, placeholderSymbol: "play.rectangle")
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title.name).font(.headline).lineLimit(1)
                            Text(detail).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "play.fill")
                            .font(.footnote)
                            .padding(10)
                            .background(.black.opacity(0.45), in: .circle)
                    }
                    if !item.isNext {
                        ProgressView(value: item.position.fraction).tint(.white)
                    }
                }
                .foregroundStyle(.white)
                .padding(14)
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(PressStyle())
        .contextMenu {
            Button("Go to \(item.title.kind == .movie ? "Film" : "Series")", systemImage: "info.circle") {
                stage.push(.title(item.title, source: "continue-\(item.title.ref)"))
            }
            Button("Remove", systemImage: "xmark.circle", role: .destructive) {
                withAnimation { app.library.removeFromContinueWatching(item.title.ref) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Resume \(item.title.name), \(detail)")
        .accessibilityAddTraits(.isButton)
    }

    private var detail: String {
        let left = item.isNext ? "Next episode" : "\(Format.minutes(item.position.duration - item.position.seconds)) left"
        guard let season = item.season, let episode = item.episode else { return left }
        return "S\(season), E\(episode)  ·  \(left)"
    }
}

/// Posters in as many columns as fit.
struct PosterGrid: View {
    let titles: [TitleSummary]
    let shelf: String
    var list: UserList?
    var reachedEnd: (() -> Void)?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 190), spacing: 12)], spacing: 16) {
            ForEach(titles) { title in
                PosterTile(title: title, shelf: shelf, showsCaption: true, list: list)
                    .onAppear { if title.id == titles.last?.id { reachedEnd?() } }
            }
        }
        .padding(.horizontal, Metrics.margin)
    }
}

/// The title set in its own lettering when TMDB has it.
struct Lettering: View {
    let name: String
    let details: TitleDetails?
    var maxWidth: CGFloat = 280
    var maxHeight: CGFloat = 96

    var body: some View {
        Group {
            if let logo = details?.logoPath {
                let ratio = details?.logoAspectRatio ?? 3
                let width = min(maxWidth, maxHeight * ratio)
                Artwork(path: logo, kind: .logo, width: width, contentMode: .fit)
                    .frame(width: width, height: width / ratio)
                    .shadow(color: .black.opacity(0.45), radius: 10)
                    .accessibilityLabel(name)
            } else {
                Text(name).font(.largeTitle.bold()).lineLimit(3).minimumScaleFactor(0.7)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}
