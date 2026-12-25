import OpenStreamCore
import SwiftUI

/// Search: genres to wander through until something is typed, then answers as it is.
struct SearchScreen: View {
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var results: SearchResults?
    @State private var error: String?
    @State private var scope: MediaKind?
    @AppStorage("openstream.search.recent") private var recent = ""

    private var terms: [String] { recent.split(separator: "\n").map(String.init) }

    var body: some View {
        ScrollView {
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                browse
            } else if let error {
                LoadFailedView(message: error) { Task { await search() } }.padding(.top, 60)
            } else if let results {
                if results.titles.isEmpty, results.people.isEmpty {
                    ContentUnavailableView.search(text: text).padding(.top, 60)
                } else {
                    found(results)
                }
            } else {
                ProgressView().padding(.top, 120)
            }
        }
        .navigationTitle("Search")
        .searchable(text: $text, prompt: "Films, series and people")
        .onSubmit(of: .search, remember)
        .task(id: text) {
            // A pause in typing, so each letter isn't its own request.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    private func search() async {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { results = nil; return }
        do {
            let answer = try await app.tmdb.search(query)
            guard !Task.isCancelled else { return }
            error = nil
            withAnimation(.smooth(duration: 0.25)) { results = answer }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.friendlyMessage }
        }
    }

    private func remember() {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        recent = ([query] + terms.filter { $0.caseInsensitiveCompare(query) != .orderedSame }).prefix(8).joined(separator: "\n")
    }

    private func found(_ results: SearchResults) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Picker("Show", selection: $scope) {
                Text("All").tag(MediaKind?.none)
                Text("Movies").tag(MediaKind?.some(.movie))
                Text("Shows").tag(MediaKind?.some(.tv))
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Metrics.margin)
            if !results.people.isEmpty, scope == nil {
                Shelf(title: "People") {
                    ForEach(results.people) { PersonTile(id: $0.id, name: $0.name, detail: $0.knownFor, path: $0.profilePath) }
                }
            }
            PosterGrid(titles: results.titles.filter { scope == nil || $0.kind == scope }, shelf: "search")
                .simultaneousGesture(TapGesture().onEnded(remember))
        }
        .padding(.vertical, 12)
    }

    private var browse: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !terms.isEmpty {
                HStack {
                    Text("Recent").font(.title3.bold())
                    Spacer()
                    Button("Clear") { withAnimation { recent = "" } }.font(.subheadline)
                }
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(terms, id: \.self) { term in
                            Button(term, systemImage: "clock.arrow.circlepath") { text = term }.quietButton()
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
            Text("Browse").font(.title3.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 12)], spacing: 12) {
                ForEach(GenreTile.all) { tile in
                    NavigationLink(value: tile.place) { tile.view }.buttonStyle(PressStyle())
                }
            }
        }
        .padding(.horizontal, Metrics.margin)
        .padding(.vertical, 12)
    }
}

private struct GenreTile: Identifiable {
    let name: String
    let symbol: String
    let hue: Double
    let place: Place
    var id: String { name }

    var view: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.62, brightness: 0.68), Color(hue: (hue + 0.09).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.4)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: symbol)
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(.white.opacity(0.22))
                .rotationEffect(.degrees(-14))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 12, y: -4)
                .accessibilityHidden(true)
            Text(name).font(.headline).foregroundStyle(.white).padding(14)
        }
        .frame(height: 100)
        .clipShape(.rect(cornerRadius: 20))
    }

    private static func genre(_ name: String, _ symbol: String, _ hue: Double, _ id: Int, _ kind: MediaKind = .movie) -> GenreTile {
        GenreTile(name: name, symbol: symbol, hue: hue, place: .genre(Genre(id: id, name: name), kind))
    }

    static let all: [GenreTile] = [
        genre("Action", "flame.fill", 0.03, 28), genre("Comedy", "theatermasks.fill", 0.12, 35),
        genre("Drama", "heart.text.square.fill", 0.93, 18), genre("Science Fiction", "moon.stars.fill", 0.62, 878),
        genre("Thriller", "eye.fill", 0.75, 53), genre("Horror", "cloud.bolt.fill", 0.99, 27),
        genre("Romance", "heart.fill", 0.95, 10749), genre("Fantasy", "wand.and.stars", 0.78, 14),
        genre("Family", "figure.2.and.child.holdinghands", 0.33, 10751), genre("Animation", "paintpalette.fill", 0.48, 16),
        GenreTile(name: "Anime", symbol: "sparkles.tv.fill", hue: 0.88, place: .list(.anime(.tv), name: "Anime")),
        genre("Crime Series", "magnifyingglass", 0.58, 80, .tv), genre("Mystery Series", "questionmark.circle.fill", 0.68, 9648, .tv),
        genre("Documentaries", "globe.europe.africa.fill", 0.42, 99), genre("Reality", "person.3.fill", 0.08, 10764, .tv),
        genre("Westerns", "sun.dust.fill", 0.07, 37),
    ]
}
