import OpenStreamCore
import SwiftUI

/// A whole list from TMDB, a page at a time as the viewer nears the end.
struct TitleGridPage: View {
    let name: String
    let lists: [TitleList]
    @Environment(AppModel.self) private var app
    @State private var titles: [TitleSummary] = []
    @State private var page = 0
    @State private var isLoading = false
    @State private var isDone = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let error, titles.isEmpty {
                LoadFailedView(message: error) { Task { await more() } }.padding(.top, 80)
            } else {
                PosterGrid(titles: app.library.visible(titles), shelf: "grid-\(name)") { Task { await more() } }
                if isLoading { ProgressView().padding(30) }
            }
        }
        .navigationTitle(name)
        .task { if titles.isEmpty { await more() } }
    }

    private func more() async {
        guard !isLoading, !isDone else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var found: [TitleSummary] = []
            for list in lists {
                let next = try await app.tmdb.titles(list, page: page + 1)
                found = found.isEmpty ? next : StreamingService.merge(found, next)
            }
            page += 1
            error = nil
            let known = Set(titles.map(\.ref))
            let new = found.filter { $0.posterPath != nil && !known.contains($0.ref) }
            isDone = found.isEmpty || page >= 25
            titles += new
        } catch is CancellationError {
        } catch {
            self.error = error.friendlyMessage
        }
    }
}

struct PersonPage: View {
    let id: Int
    let name: String
    @Environment(AppModel.self) private var app
    @State private var state: LoadState<Person> = .loading
    @State private var readsAll = false

    var body: some View {
        ScrollView {
            switch state {
            case .loading: ProgressView().padding(.top, 160)
            case .failed(let message): LoadFailedView(message: message) { Task { await load() } }.padding(.top, 80)
            case .loaded(let person):
                VStack(spacing: 18) {
                    Artwork(path: person.profilePath, kind: .profile, width: 185, placeholderSymbol: "person.fill")
                        .frame(width: 170, height: 170)
                        .clipShape(.circle)
                        .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
                        .padding(.top, 12)
                    VStack(spacing: 4) {
                        Text(person.name).font(.title.bold()).multilineTextAlignment(.center)
                        Text([person.knownFor, person.birthday.flatMap(Format.day), person.placeOfBirth].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  "))
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    if !person.biography.isEmpty {
                        Text(person.biography).font(.callout).lineLimit(readsAll ? nil : 5)
                            .onTapGesture { withAnimation(.smooth) { readsAll.toggle() } }
                    }
                }
                .padding(.horizontal, Metrics.margin)
                .padding(.bottom, 24)
                PosterGrid(titles: person.credits.filter { $0.posterPath != nil }, shelf: "person-\(id)")
            }
        }
        .background { TintWash(tint: Tints.shared[state.value?.profilePath], height: 0.6) }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task { if state.value == nil { await load() } }
    }

    private func load() async {
        do {
            let person = try await app.tmdb.person(id)
            state = .loaded(person)
            await Tints.shared.load(person.profilePath, kind: .profile)
        } catch is CancellationError {
        } catch {
            state = .failed(error.friendlyMessage)
        }
    }
}
