import OpenStreamCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsPage: View {
    @Environment(AppModel.self) private var app
    @AppStorage("openstream.player.glow") private var glows = true
    @State private var exports = false
    @State private var imports = false
    @State private var note: String?
    @State private var cacheSize = 0
    @State private var asksToReset = false

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section("Watching") {
                Toggle("Start Automatically", isOn: $settings.startsAutomatically)
                Toggle("Pick Up Where You Left Off", isOn: $settings.resumesPlayback)
                Picker("Highest Quality", selection: $settings.maxQuality) {
                    ForEach(AppSettings.qualities, id: \.self) { Text($0 == 0 ? "Best Available" : $0 == 2160 ? "4K" : "\($0)p").tag($0) }
                }
                Toggle("Play Next Episode", isOn: $settings.autoplaysNextEpisode)
                if settings.autoplaysNextEpisode {
                    Picker("Countdown", selection: $settings.nextEpisodeCountdown) { ForEach([3, 5, 8, 10, 15], id: \.self) { Text("\($0) seconds").tag($0) } }
                }
                Toggle("Skip Intros and Recaps", isOn: $settings.skipsIntros)
                Toggle("Light Around the Picture", isOn: $glows)
            }
            SoundSection()
            Section {
                Picker("Language", selection: $settings.subtitleLanguage) {
                    Text("Off").tag(String?.none)
                    ForEach(Languages.codes, id: \.self) { Text(AudioLanguages.name($0)).tag(String?.some($0)) }
                }
                Toggle("Prefer SDH", isOn: $settings.prefersSDH)
                Picker("Size", selection: $settings.subtitleSize) { ForEach(AppSettings.SubtitleSize.allCases) { Text($0.name).tag($0) } }
                Picker("Colour", selection: $settings.subtitleColor) { ForEach(AppSettings.SubtitleColor.allCases) { Text($0.name).tag($0) } }
                Picker("Background", selection: $settings.subtitleBackground) { ForEach(AppSettings.SubtitleBackground.allCases) { Text($0.name).tag($0) } }
                CaptionLine(text: "This is how subtitles look.", height: 300)
                    .frame(maxWidth: .infinity, minHeight: 90)
                    .background(LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 14))
            } header: {
                Text("Subtitles")
            }
            Section("Home") {
                Picker("Appearance", selection: $settings.appearance) { ForEach(AppSettings.Appearance.allCases) { Text($0.name).tag($0) } }
                Toggle("Continue Watching on Home", isOn: $settings.showsContinueOnHome)
                NavigationLink("Rows") { HomeRowsPage() }
            }
            Section("Library") {
                Toggle("Pause Watch History", isOn: $settings.pausesHistory)
                if !app.library.hidden.isEmpty { NavigationLink("Hidden Titles") { HiddenPage() } }
                Button("Back Up Library", systemImage: "square.and.arrow.up") { exports = true }
                Button("Restore from Backup", systemImage: "square.and.arrow.down") { imports = true }
            }
            Section {
                Picker("DNS", selection: $settings.dns) { ForEach(DNSChoice.allCases) { Text($0.name).tag($0) } }
            } header: {
                Text("Network")
            } footer: {
                Text("Some internet providers block the service film information comes from. AdGuard, Cloudflare and Google get around that with encrypted DNS. System uses your network's own.")
            }
            Section("Storage") {
                LabeledContent("Artwork and Lists", value: Int64(cacheSize).formatted(.byteCount(style: .file)))
                Button("Clear Cache") {
                    ImagePipeline.shared.clear()
                    app.tmdb.clearCache()
                    measure()
                }
                NavigationLink("Sources", value: Place.sources)
            }
            Section {
                LabeledContent("Version", value: app.updates.currentVersion)
                Button("Check for Updates") { Task { await app.updates.check(asked: true) } }.disabled(app.updates.isChecking)
                Link("OpenStream on GitHub", destination: URL(string: "https://github.com/Ivorisnoob/openstream-apple")!)
                Button("Restore Default Settings", role: .destructive) { asksToReset = true }
                    .confirmationDialog("Restore default settings?", isPresented: $asksToReset) {
                        Button("Restore Defaults", role: .destructive) { settings.reset() }
                    }
            } header: {
                Text("About")
            } footer: {
                Text("Film and series information and images from TMDB. This product uses the TMDB API but is not endorsed or certified by TMDB.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: measure)
        .fileExporter(isPresented: $exports, document: BackupFile(data: app.library.backup()), contentType: .json, defaultFilename: "OpenStream Library") { result in
            if case .failure = result { note = "The backup couldn't be saved." }
        }
        .fileImporter(isPresented: $imports, allowedContentTypes: [.json]) { restore($0) }
        .alert("Library", isPresented: Binding { note != nil } set: { if !$0 { note = nil } }) { Button("OK") {} } message: { Text(note ?? "") }
        .modifier(UpdateAlert())
    }

    private func measure() { cacheSize = ImagePipeline.shared.urlCache.currentDiskUsage + app.tmdb.cacheSize }

    private func restore(_ result: Result<URL, any Error>) {
        guard case .success(let url) = result else { return }
        // Files outside the app are lent, and have to be given back.
        let isLent = url.startAccessingSecurityScopedResource()
        defer { if isLent { url.stopAccessingSecurityScopedResource() } }
        do {
            let summary = try app.library.restore(Data(contentsOf: url))
            note = "Added \(summary.watchlist) saved titles, \(summary.lists) lists and \(summary.progress) positions. Nothing was removed."
        } catch {
            note = "That file isn't an OpenStream backup."
        }
    }
}

enum Languages {
    static let codes = ["en", "ja", "ko", "hi", "es", "fr", "de", "it", "pt", "ru", "ar", "zh", "tr", "ta", "te", "pl", "nl", "id", "th", "uk"]
}

private struct SoundSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Section("Sound") {
            Picker("Language", selection: $settings.audioLanguage) {
                Text("As Released").tag(String?.none)
                ForEach(Languages.codes, id: \.self) { Text(AudioLanguages.name($0)).tag(String?.some($0)) }
            }
            Picker("Anime", selection: $settings.animeAudioLanguage) {
                Text("Same as Above").tag(String?.none)
                ForEach(Languages.codes, id: \.self) { Text(AudioLanguages.name($0)).tag(String?.some($0)) }
            }
        }
    }
}

private struct UpdateAlert: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding { app.updates.offer != nil } set: { if !$0 { app.updates.offer = nil } }) {
            if case .available(let release) = app.updates.offer {
                Button("Open Download Page") { openURL(release.htmlUrl) }
                Button("Later", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private var title: String {
        switch app.updates.offer {
        case .available(let release): "OpenStream \(release.version) is available"
        case .upToDate: "OpenStream is up to date"
        case .failed(let message): message
        case nil: ""
        }
    }
}

struct BackupFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct HomeRowsPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let rows = HomeFeed.rows(.forYou)
        let names = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0.title) })
        let order = HomeRows.ordered(app.settings.homeRows, defaults: rows.map(\.key))
        List {
            ForEach(order, id: \.self) { key in
                Toggle(names[key] ?? key, isOn: Binding { !app.settings.hiddenHomeRows.contains(key) } set: { shown in
                    app.settings.hiddenHomeRows.removeAll { $0 == key }
                    if !shown { app.settings.hiddenHomeRows.append(key) }
                })
            }
            .onMove { from, to in
                var moved = order
                moved.move(fromOffsets: from, toOffset: to)
                app.settings.homeRows = moved
            }
        }
        .navigationTitle("Home Rows")
        .toolbar { EditButton() }
    }
}

private struct HiddenPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List(app.library.hidden) { title in
            HStack {
                Text(title.name)
                Spacer()
                Button("Show") { withAnimation { app.library.unhide(title.ref) } }.buttonStyle(.bordered)
            }
        }
        .navigationTitle("Hidden Titles")
    }
}

struct SourcesPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let entries = app.sources.entries.filter(\.isSupported)
        List {
            Section {
                ForEach(entries) { entry in
                    Toggle(isOn: Binding { app.sources.isEnabled(entry) } set: { app.sources.setEnabled($0, entry) }) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.name).font(.body.weight(.medium))
                            Text(app.sources.summary(entry.id) ?? entry.description ?? entry.kindLabel).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { app.sources.move(from: $0, to: $1) }
            } footer: {
                Text("Asked together; when two copies are equally good, the one higher up wins. OpenStream hosts nothing itself.")
            }
        }
        .navigationTitle("Sources")
        .toolbar { EditButton() }
        .refreshable { await app.sources.refresh(force: true) }
    }
}
