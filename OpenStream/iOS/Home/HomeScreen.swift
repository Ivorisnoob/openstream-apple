import OpenStreamCore
import SwiftUI

/// Home: a deck of posters to thumb through, whose colour fills the page, and shelves below.
struct HomeScreen: View {
    @Environment(AppModel.self) private var app
    @State private var section: HomeSection = .forYou
    @State private var feeds: [HomeSection: HomeFeed] = [:]
    @State private var front: TitleRef?

    var body: some View {
        ZStack {
            TintWash(tint: Tints.shared[frontTitle?.posterPath])
            if let feed = feeds[section] {
                FeedView(feed: feed, front: $front)
                    .id(section)
                    .transition(.opacity)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Section", selection: $section.animation(.smooth)) {
                    ForEach(HomeSection.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: section)
        .onAppear {
            guard feeds.isEmpty else { return }
            switch app.settings.startPage {
            case .movies: section = .movies
            case .shows: section = .shows
            case .anime: section = .anime
            default: break
            }
            for item in HomeSection.allCases { feeds[item] = HomeFeed(item, tmdb: app.tmdb) }
        }
    }

    private var frontTitle: TitleSummary? {
        let titles = feeds[section]?.featured.value ?? []
        return titles.first { $0.ref == front } ?? titles.first
    }
}

private struct FeedView: View {
    let feed: HomeFeed
    @Binding var front: TitleRef?
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if case .failed(let message) = feed.featured {
                LoadFailedView(message: message) { Task { await feed.loadFeatured(fresh: true) } }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 32) {
                        HeroDeck(titles: app.library.visible(feed.featured.value ?? TitleSummary.placeholders(3)), front: $front)
                        if feed.section == .forYou, app.settings.showsContinueOnHome, !app.library.continueWatching.isEmpty {
                            Shelf(title: "Continue Watching") {
                                ForEach(app.library.continueWatching.prefix(15)) { ContinueTile(item: $0) }
                            }
                        }
                        ForEach(feed.arranged(app.settings)) { row in
                            FeedShelf(feed: feed, row: row)
                        }
                    }
                    .padding(.bottom, 32)
                }
                .refreshable { await feed.refresh() }
            }
        }
        .task { await feed.loadFeatured() }
    }
}

private struct FeedShelf: View {
    let feed: HomeFeed
    let row: FeedRow
    @Environment(AppModel.self) private var app
    @Environment(\.zoomSpace) private var space

    var body: some View {
        let all = feed.loaded[row.key]
        // A service with nothing in this country, or a list that failed, simply isn't there.
        if !feed.failed.contains(row.key), all?.isEmpty != true {
            let titles = app.library.visible(all ?? TitleSummary.placeholders(5))
            let shelf = "\(feed.section.rawValue)-\(row.key)"
            Shelf(title: row.title, place: row.place) {
                switch row.look {
                case .poster: ForEach(titles) { PosterTile(title: $0, shelf: shelf, width: 124) }
                case .wide: ForEach(titles) { WideTile(title: $0, shelf: shelf) }
                case .ranked:
                    ForEach(Array(titles.enumerated()), id: \.element.id) { index, title in
                        RankedTile(rank: index + 1, title: title, shelf: shelf)
                    }
                }
            }
            .task { await feed.load(row) }
        }
    }
}

private struct WideTile: View {
    let title: TitleSummary
    let shelf: String
    @Environment(\.zoomSpace) private var space
    @Environment(AppModel.self) private var app

    var body: some View {
        let source = "\(shelf)-\(title.ref)"
        NavigationLink(value: Place.title(title, source: source)) {
            VStack(alignment: .leading, spacing: 8) {
                Artwork(path: title.backdropPath ?? title.posterPath, kind: .backdrop, width: 250, placeholderSymbol: "tv")
                    .frame(width: 250, height: 141)
                    .clipShape(.rect(cornerRadius: Metrics.radius))
                    .zoomSource(source, in: space)
                Text(title.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            .frame(width: 250, alignment: .leading)
        }
        .buttonStyle(PressStyle())
        .contextMenu { TitleActions(title: title) } preview: { TitlePreview(title: title).environment(app) }
        .loadingPlaceholder(title.isPlaceholder)
    }
}

/// The rank stands behind the poster, half hidden, as a number on a spine.
private struct RankedTile: View {
    let rank: Int
    let title: TitleSummary
    let shelf: String
    @ScaledMetric private var size: CGFloat = 118

    var body: some View {
        HStack(alignment: .bottom, spacing: -18) {
            Text("\(rank)")
                .font(.system(size: min(size, 150), weight: .black, design: .rounded))
                .kerning(-8)
                .foregroundStyle(.primary.opacity(0.22))
                .frame(minWidth: 62, alignment: .trailing)
                .accessibilityHidden(true)
            PosterTile(title: title, shelf: shelf, width: 124)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("Number \(rank)")
    }
}

/// Posters as a hand of prints: the front one square on and glossy, its neighbours turned away.
private struct HeroDeck: View {
    let titles: [TitleSummary]
    @Binding var front: TitleRef?
    @Environment(AppModel.self) private var app
    @Environment(\.zoomSpace) private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var width: CGFloat = 390
    @State private var saved = 0

    private var isWide: Bool { sizeClass == .regular }
    private var cardWidth: CGFloat { isWide ? min(760, width * 0.72) : min(320, width * 0.74) }

    var body: some View {
        let current = titles.first { $0.ref == front } ?? titles.first
        VStack(spacing: 20) {
            ScrollView(.horizontal) {
                HStack(spacing: isWide ? 24 : 8) {
                    ForEach(titles) { title in
                        card(title, isFront: title.id == current?.id)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max(0, (width - cardWidth) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $front, anchor: .center)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .sensoryFeedback(.selection, trigger: front)

            if let current, !current.isPlaceholder { actions(current) }
        }
        .padding(.top, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func card(_ title: TitleSummary, isFront: Bool) -> some View {
        let source = "hero-\(title.ref)"
        let still = reduceMotion
        return NavigationLink(value: Place.title(title, source: source)) {
            Artwork(path: isWide ? title.backdropPath : title.posterPath, kind: isWide ? .backdrop : .poster, width: cardWidth)
                .frame(width: cardWidth, height: isWide ? cardWidth * 9 / 16 : cardWidth * 1.5)
                .overlay(alignment: .bottomLeading) {
                    // A wide still has no lettering of its own; a poster does.
                    if isWide {
                        LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                        Text(title.name).font(.largeTitle.bold()).foregroundStyle(.white).shadow(radius: 10).padding(28)
                    }
                }
                .clipShape(.rect(cornerRadius: 26))
                .overlay { RoundedRectangle(cornerRadius: 26).strokeBorder(.white.opacity(0.16), lineWidth: 0.5) }
                .zoomSource(source, in: space, radius: 26)
                .glossy(isFront)
                .shadow(color: .black.opacity(isFront ? 0.4 : 0.15), radius: isFront ? 24 : 8, y: 14)
        }
        .buttonStyle(PressStyle())
        .contextMenu { TitleActions(title: title) }
        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
            content
                .scaleEffect(still ? 1 : 1 - abs(phase.value) * 0.14)
                .rotation3DEffect(.degrees(still ? 0 : phase.value * -28), axis: (0, 1, 0), perspective: 0.6)
                .opacity(1 - abs(phase.value) * 0.25)
        }
        .task { await Tints.shared.load(title.posterPath) }
        .accessibilityLabel("\(title.name), \(title.facts)")
        .loadingPlaceholder(title.isPlaceholder)
    }

    private func actions(_ title: TitleSummary) -> some View {
        VStack(spacing: 14) {
            Text(title.facts)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    let isSaved = app.library.isInWatchlist(title.ref)
                    Button { app.library.toggleWatchlist(title); saved += 1 } label: {
                        Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 26, height: 30)
                    }
                    .quietButton()
                    .accessibilityLabel(isSaved ? "Remove from Watchlist" : "Add to Watchlist")
                    Button { app.playback.play(title) } label: {
                        Label("Play", systemImage: "play.fill").font(.headline).frame(width: 128, height: 30)
                    }
                    .mainButton()
                    ShareLink(item: title.tmdbURL) {
                        Image(systemName: "square.and.arrow.up").frame(width: 26, height: 30)
                    }
                    .quietButton()
                    .accessibilityLabel("Share")
                }
            }
        }
        .sensoryFeedback(.success, trigger: saved)
        .animation(.smooth, value: title.ref)
    }
}
