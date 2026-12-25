import OpenStreamCore
import SwiftUI

struct LibraryScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let library = app.library
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if !library.continueWatching.isEmpty {
                    Shelf(title: "Continue Watching") { ForEach(library.continueWatching) { ContinueTile(item: $0) } }
                }
                VStack(spacing: 0) {
                    row("Upcoming", "calendar", .upcoming)
                    Divider().padding(.leading, 54)
                    row("History", "clock.arrow.circlepath", .history)
                    Divider().padding(.leading, 54)
                    row("Sources", "antenna.radiowaves.left.and.right", .sources, detail: "\(app.sources.enabledCount) on")
                }
                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
                .padding(.horizontal, Metrics.margin)
                Shelf(title: "Lists") {
                    ForEach(library.lists) { list in
                        NavigationLink(value: Place.userList(list.id)) { ListCollage(list: list) }
                            .buttonStyle(PressStyle())
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { app.listNaming = .rename(list) }
                                Button("Delete", systemImage: "trash", role: .destructive) { withAnimation { app.deleteList(list.id) } }
                            }
                    }
                    Button { app.listNaming = .new(nil) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 20).fill(.quaternary)
                                .overlay { Image(systemName: "plus").font(.title.weight(.semibold)).foregroundStyle(.secondary) }
                                .frame(width: 150, height: 150)
                            Text("New List").font(.subheadline.weight(.semibold))
                        }
                    }
                    .buttonStyle(PressStyle())
                }
                VStack(alignment: .leading, spacing: 12) {
                    ShelfHeader(title: "Watchlist", place: library.watchlist.count > 12 ? .watchlist : nil)
                    if library.watchlist.isEmpty {
                        ContentUnavailableView("Nothing Saved Yet", systemImage: "bookmark", description: Text("Touch and hold any poster to keep it here."))
                    } else {
                        PosterGrid(titles: Array(library.watchlist.prefix(12)), shelf: "library")
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Place.settings) { Label("Settings", systemImage: "gearshape") }
            }
        }
    }

    private func row(_ title: String, _ symbol: String, _ place: Place, detail: String? = nil) -> some View {
        NavigationLink(value: place) {
            HStack(spacing: 14) {
                Image(systemName: symbol).foregroundStyle(.tint).frame(width: 26)
                Text(title)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A list's cover is its first four posters.
private struct ListCollage: View {
    let list: UserList

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<2, id: \.self) { column in
                            let index = row * 2 + column
                            Artwork(path: list.titles.indices.contains(index) ? list.titles[index].posterPath : nil, kind: .poster, width: 75)
                                .frame(width: 74, height: 74)
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 20))
            VStack(alignment: .leading, spacing: 1) {
                Text(list.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(list.titles.count == 1 ? "1 title" : "\(list.titles.count) titles").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 150, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct WatchlistPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView { PosterGrid(titles: app.library.watchlist, shelf: "watchlist").padding(.vertical, 12) }
            .navigationTitle("Watchlist")
    }
}

struct UserListPage: View {
    let id: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let list = app.library.list(id)
        ScrollView {
            if let list, !list.titles.isEmpty {
                PosterGrid(titles: list.titles, shelf: "list-\(id)", list: list).padding(.vertical, 12)
            } else {
                ContentUnavailableView("Empty List", systemImage: "list.bullet.rectangle", description: Text("Touch and hold any poster and choose Add to List."))
                    .padding(.top, 80)
            }
        }
        .navigationTitle(list?.name ?? "List")
        .toolbar {
            if let list {
                Menu("More", systemImage: "ellipsis") {
                    Button("Rename", systemImage: "pencil") { app.listNaming = .rename(list) }
                    Button("Delete List", systemImage: "trash", role: .destructive) { app.deleteList(id); dismiss() }
                }
            }
        }
    }
}

struct ListNameForm: View {
    let naming: ListNaming
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            Form { TextField("Name", text: $name).focused($isFocused).onSubmit(save) }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save", systemImage: "checkmark", action: save).disabled(name.isEmpty) }
                }
        }
        .presentationDetents([.height(210)])
        .onAppear {
            if case .rename(let list) = naming { name = list.name }
            isFocused = true
        }
    }

    private var title: String { if case .rename = naming { "Rename List" } else { "New List" } }

    private func save() {
        guard !name.isEmpty else { return }
        switch naming {
        case .new(let title): app.library.createList(named: name, with: title)
        case .rename(let list): app.library.renameList(list.id, to: name)
        }
        dismiss()
    }
}

struct HistoryPage: View {
    @Environment(AppModel.self) private var app
    @State private var asksToClear = false

    var body: some View {
        let days = Dictionary(grouping: app.library.history) { Calendar.current.startOfDay(for: $0.watchedAt) }
        List {
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Section(day.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
                    ForEach(days[day] ?? []) { item in
                        NavigationLink(value: Place.title(item.title, source: "history-\(item.id)")) {
                            HStack(spacing: 12) {
                                Artwork(path: item.title.posterPath, kind: .poster, width: 46).frame(width: 44, height: 66).clipShape(.rect(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title.name).font(.body.weight(.medium)).lineLimit(1)
                                    if let season = item.season, let episode = item.episode {
                                        Text("S\(season), E\(episode)  \(item.episodeName ?? "")").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { app.library.removeHistory(item) } }
                    }
                }
            }
        }
        .overlay {
            if app.library.history.isEmpty {
                ContentUnavailableView("No History", systemImage: "clock", description: Text("What you finish is listed here."))
            }
        }
        .navigationTitle("History")
        .toolbar {
            Button("Clear", systemImage: "trash") { asksToClear = true }.disabled(app.library.history.isEmpty)
                .confirmationDialog("Clear all history?", isPresented: $asksToClear) {
                    Button("Clear History", role: .destructive) { app.library.clearHistory() }
                }
        }
    }
}
