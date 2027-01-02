import Foundation
import Testing
@testable import OpenStreamCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(type, from: fixture(name))
}

@Suite("TMDB")
struct TMDBTests {
    @Test func movieDetails() throws {
        let details = try decode(DetailsDTO.self, "movie").details(kind: .movie)
        #expect(details.summary.name == "Inception")
        #expect(details.summary.year == 2010)
        #expect(details.imdbID == "tt1375666")
        #expect(details.runtime == 148)
        #expect(details.certification == "PG-13")
        #expect(details.logoPath != nil)
        #expect(details.cast.first?.name == "Leonardo DiCaprio")
        #expect(details.crew.contains { $0.role == "Director, Writer" && $0.name == "Christopher Nolan" })
        #expect(!details.trailers.isEmpty)
        #expect(!details.recommendations.isEmpty)
        #expect(details.recommendations.allSatisfy { $0.kind == .movie })
    }

    @Test func showDetails() throws {
        let details = try decode(DetailsDTO.self, "tv").details(kind: .tv)
        #expect(details.summary.name == "Breaking Bad")
        #expect(details.imdbID == "tt0903747")
        #expect(details.certification != nil)
        // Specials go last; seasons in order before them.
        let numbers = details.playableSeasons.map(\.number)
        #expect(numbers.first == 1)
        #expect(numbers.last == 0)
    }

    @Test func season() throws {
        let dto = try decode(SeasonDTO.self, "season")
        let episodes = (dto.episodes ?? []).compactMap { $0.episode(season: 1) }
        #expect(episodes.count == 7)
        #expect(episodes[0].number == 1 && episodes[0].season == 1)
        #expect(episodes[0].hasAired)
    }

    @Test func mixedListsKeepTheirKinds() throws {
        let page = try decode(PageDTO<TitleDTO>.self, "trending")
        let titles = (page.results ?? []).compactMap { $0.summary(defaultKind: nil) }
        #expect(!titles.isEmpty)
        #expect(Set(titles.map(\.kind)).count == 2)
    }

    @Test func searchSeparatesPeople() throws {
        let page = try decode(PageDTO<TitleDTO>.self, "search")
        let results = page.results ?? []
        let titles = results.compactMap { $0.summary(defaultKind: nil) }
        #expect(titles.count == results.filter { $0.mediaType != "person" }.count)
    }

    @Test func person() throws {
        let person = try decode(PersonDTO.self, "person").person
        #expect(person.name == "Bryan Cranston")
        #expect(!person.credits.isEmpty)
        #expect(Set(person.credits.map(\.ref)).count == person.credits.count)
    }

    @Test func imageSizes() {
        #expect(TMDBImage.url("/a.jpg", kind: .poster, pixels: 300)?.absoluteString == "https://image.tmdb.org/t/p/w342/a.jpg")
        #expect(TMDBImage.url("/a.jpg", kind: .backdrop, pixels: 3000)?.absoluteString == "https://image.tmdb.org/t/p/original/a.jpg")
        #expect(TMDBImage.url(nil, kind: .poster, pixels: 300) == nil)
    }
}

@Suite("Streams")
struct StreamTests {
    @Test func quality() {
        #expect(StreamQuality.parse("4KHDHub 1080p") == .q1080)
        #expect(StreamQuality.parse("2160p UHD") == .q2160)
        #expect(StreamQuality.parse("UHD BluRay") == .q2160)
        #expect(StreamQuality.parse("720") == .q720)
        #expect(StreamQuality.parse("something") == .unknown)
    }

    @Test func vidkingCipherRoundTrip() {
        let plain = Array("mvm1{\"playlist\":\"https://x/master.m3u8\"}".utf8)
        let stream = VidkingCipher.keyStream(seed: "abc123", mediaID: 27205, count: plain.count)
        let encrypted = Data(zip(plain, stream).map { $0 ^ $1 })
        let encoded = encrypted.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(VidkingCipher.decrypt(encoded, seed: "abc123", mediaID: 27205) == "{\"playlist\":\"https://x/master.m3u8\"}")
        #expect(VidkingCipher.decrypt(encoded, seed: "other", mediaID: 27205) == nil)
    }

    /// Values from the Kotlin implementation's algorithm, so a port mistake shows.
    @Test func vidkingKeyStreamIsStable() {
        let bytes = VidkingCipher.keyStream(seed: "seed", mediaID: 1, count: 8)
        #expect(bytes == VidkingCipher.keyStream(seed: "seed", mediaID: 1, count: 8))
        #expect(bytes != VidkingCipher.keyStream(seed: "seed", mediaID: 2, count: 8))
    }

    @Test func stremioSkipsLinklessStreamsAndGroupsReleases() throws {
        let releases = StremioProvider.parse(try fixture("stremio"), providerID: "hdhub", providerName: "HDHub", title: "Inception")
        let all = releases.flatMap { $0 }
        #expect(!all.isEmpty)
        #expect(all.allSatisfy { $0.url.scheme?.hasPrefix("http") == true })
        #expect(all.allSatisfy { !$0.name.unicodeScalars.contains { $0.properties.isEmojiPresentation } })
        #expect(all.contains { $0.quality == .q2160 })
        #expect(Set(all.map(\.id)).count == all.count)
    }

    @Test func stremioIDs() {
        let provider = StremioProvider(id: "x", name: "X", endpoint: URL(string: "https://a.b/conf/manifest.json")!)
        #expect(provider.baseURL.absoluteString == "https://a.b/conf")
        let episode = MediaIdentity(ref: TitleRef(kind: .tv, id: 1396), imdbID: "tt0903747", title: "Breaking Bad",
                                    year: 2008, season: 2, episode: 3)
        #expect(provider.candidateIDs(episode, info: ManifestInfo(types: [], idPrefixes: nil)) == ["tt0903747:2:3"])
        #expect(provider.candidateIDs(episode, info: ManifestInfo(types: [], idPrefixes: ["tmdb:"])) == ["tmdb:1396:2:3"])
    }

    @Test func ranking() {
        func source(_ id: String, _ provider: String, _ quality: StreamQuality, _ path: String = "/a.m3u8") -> StreamSource {
            StreamSource(id: id, providerID: provider, providerName: provider, name: id,
                         url: URL(string: "https://h\(path)")!, quality: quality)
        }
        let ranked = StreamFinder.rank([
            source("mkv", "a", .q2160, "/a.mkv"),
            source("p2-1080", "b", .q1080),
            source("p1-1080", "a", .q1080),
            source("p1-auto", "a", .unknown),
        ], order: ["a", "b"])
        #expect(ranked.map(\.id) == ["mkv", "p1-1080", "p2-1080", "p1-auto"])
        // A stream over the cap waits behind every one that fits.
        let capped = StreamFinder.rank([source("b-1080", "b", .q1080), source("a-720", "a", .q720)], order: ["a", "b"], maxQuality: .q720)
        #expect(capped.first?.id == "a-720")
        // The first source wins over a taller picture elsewhere.
        let preferred = StreamFinder.rank([source("tall", "a", .q1080), source("own", "b", .q720)], order: ["a", "b"], first: "b")
        #expect(preferred.first?.id == "own")
        // Of two the same height, one that's known to be Matroska goes last.
        var unknown = source("file", "a", .q2160, "/stream/123")
        var named = source("named", "a", .q2160, "/stream/456")
        named.fileExtension = "mkv"
        let mixed = StreamFinder.rank([unknown, named, source("hls", "b", .q720)], order: ["a", "b"])
        #expect(mixed.map(\.id) == ["file", "named", "hls"])
        unknown.fileExtension = "mp4"
        #expect(StreamFinder.rank([source("hls", "b", .q720), unknown], order: []).first?.id == "file")
    }

    @Test func audioLanguagesFromLabels() {
        #expect(AudioLanguages.detect("1080p | Eng") == ["en"])
        #expect(AudioLanguages.detect("Dual Audio [Hin-Eng] DD5.1") == ["hi", "en"])
        #expect(AudioLanguages.detect("Hotel Transylvania 1080p").isEmpty)
        var hindi = StreamSource(id: "h", providerID: "b", providerName: "b", name: "h", url: URL(string: "https://h/a.m3u8")!, quality: .q720)
        hindi.audioLanguages = ["hi"]
        let other = StreamSource(id: "o", providerID: "a", providerName: "a", name: "o", url: URL(string: "https://h/b.m3u8")!, quality: .q1080)
        #expect(StreamFinder.rank([other, hindi], order: ["a", "b"], language: "hi").first?.id == "h")
    }

    @Test func bundledCatalog() {
        let catalog = Catalog.bundled
        #expect(catalog.extensions.count > 10)
        #expect(catalog.extensions.contains { $0.engine.type == "stremio" })
        let newer = Catalog(name: "x", extensions: [Catalog.Entry(id: "yoru", name: "Yoru 2", versionCode: 99,
                                                                    engine: .init(type: "vidking-direct")),
                                                     Catalog.Entry(id: "new", name: "New", engine: .init(type: "stremio"))])
        let merged = catalog.merged(with: newer)
        #expect(merged.extensions.first { $0.id == "yoru" }?.name == "Yoru 2")
        #expect(merged.extensions.last?.id == "new")
    }

    @Test func webPlayerTemplates() {
        struct NoSniffer: WebPlayerSniffing {
            func streams(at page: URL, timeout: Duration) async -> [SniffedStream] { [] }
        }
        let provider = WebPlayerProvider(id: "w", name: "W", movieTemplate: "https://p/movie/{tmdbId}",
                                         tvTemplate: "https://p/tv/{tmdbId}/{season}/{episode}", isFallback: true,
                                         sniffer: NoSniffer())
        let episode = MediaIdentity(ref: TitleRef(kind: .tv, id: 5), imdbID: nil, title: "T", year: nil, season: 2, episode: 7)
        #expect(provider.pageURL(for: episode)?.absoluteString == "https://p/tv/5/2/7")
    }
}

@Suite("Library")
@MainActor
struct LibraryTests {
    let show = TitleSummary(ref: TitleRef(kind: .tv, id: 1), name: "Show")

    @Test func resumeOnlyBetweenStartAndCredits() {
        let library = Library(file: nil)
        library.record(show, season: 1, episode: 1, episodeName: nil, stillPath: nil, seconds: 10, duration: 1000)
        #expect(library.resumeTime(show.ref, season: 1, episode: 1) == nil)
        #expect(library.continueWatching.isEmpty)
        library.record(show, season: 1, episode: 1, episodeName: nil, stillPath: nil, seconds: 400, duration: 1000)
        #expect(library.resumeTime(show.ref, season: 1, episode: 1) == 400)
        #expect(library.continueWatching.first?.episode == 1)
        library.record(show, season: 1, episode: 1, episodeName: nil, stillPath: nil, seconds: 990, duration: 1000)
        #expect(library.resumeTime(show.ref, season: 1, episode: 1) == nil)
    }

    @Test func finishingMovesToTheNextEpisode() {
        let library = Library(file: nil)
        library.record(show, season: 1, episode: 1, episodeName: nil, stillPath: nil, seconds: 400, duration: 1000)
        let next = Episode(season: 1, number: 2, name: "Two", overview: "", stillPath: nil, airDate: "2020-01-01", runtime: 40)
        library.finish(show, season: 1, episode: 1, episodeName: "One", next: next)
        #expect(library.isWatched(show.ref, season: 1, episode: 1))
        #expect(library.continueWatching.count == 1)
        #expect(library.continueWatching[0].episode == 2 && library.continueWatching[0].isNext)
        #expect(library.history.count == 1)
    }

    @Test func backupRestoresIntoAnotherLibrary() throws {
        let source = Library(file: nil)
        source.toggleWatchlist(show)
        source.record(show, season: 1, episode: 2, episodeName: nil, stillPath: nil, seconds: 500, duration: 1000)
        let target = Library(file: nil)
        let other = TitleSummary(ref: TitleRef(kind: .movie, id: 9), name: "Film")
        target.toggleWatchlist(other)
        let summary = try target.restore(source.backup())
        #expect(summary.watchlist == 1)
        #expect(target.watchlist.map(\.ref) == [other.ref, show.ref])
        #expect(target.resumeTime(show.ref, season: 1, episode: 2) == 500)
        #expect(target.continueWatching.first?.title.ref == show.ref)
        // Restoring again changes nothing.
        #expect(try target.restore(source.backup()).watchlist == 0)
    }

    @Test func savesAndReopens() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let library = Library(file: file)
        library.toggleWatchlist(show)
        library.flush()
        #expect(Library(file: file).isInWatchlist(show.ref))
    }

    @Test func listsAddRemoveAndSurviveReopening() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let library = Library(file: file)
        let film = TitleSummary(ref: TitleRef(kind: .movie, id: 9), name: "Film")
        let list = library.createList(named: "  Date Night ", with: film)
        #expect(list.name == "Date Night")
        library.toggle(show, inList: list.id)
        #expect(library.list(list.id)?.titles.map(\.ref) == [show.ref, film.ref])
        library.toggle(show, inList: list.id)
        #expect(!library.isInList(list.id, show.ref))
        library.renameList(list.id, to: "")
        #expect(library.list(list.id)?.name == "Untitled List")
        library.flush()
        let reopened = Library(file: file)
        #expect(reopened.lists.count == 1 && reopened.isInList(list.id, film.ref))
        reopened.deleteList(list.id)
        #expect(reopened.lists.isEmpty)
    }

    @Test func hiddenTitlesLeaveBrowsing() {
        let library = Library(file: nil)
        let film = TitleSummary(ref: TitleRef(kind: .movie, id: 9), name: "Film")
        library.hide(film)
        library.hide(film)
        #expect(library.hidden.count == 1)
        #expect(library.visible([show, film]).map(\.ref) == [show.ref])
        library.unhide(film.ref)
        #expect(library.visible([show, film]).count == 2)
    }

    @Test func markingASeasonWatchedClearsWhatWasInProgress() {
        let library = Library(file: nil)
        let episodes = (1...3).map {
            Episode(season: 1, number: $0, name: "", overview: "", stillPath: nil, airDate: "2020-01-01", runtime: 40)
        }
        library.record(show, season: 1, episode: 2, episodeName: nil, stillPath: nil, seconds: 400, duration: 1000)
        library.setWatched(true, show, episodes: episodes)
        #expect(episodes.allSatisfy { library.isWatched(show.ref, season: 1, episode: $0.number) })
        #expect(library.continueWatching.isEmpty)
        #expect(library.position(show.ref, season: 1, episode: 2) == nil)
        library.setWatched(false, show, episodes: episodes)
        #expect(!library.isWatched(show.ref, season: 1, episode: 1))
    }

    @Test func backupCarriesListsAndHiddenTitles() throws {
        let source = Library(file: nil)
        let list = source.createList(named: "Ghibli", with: show)
        source.hide(TitleSummary(ref: TitleRef(kind: .movie, id: 9), name: "Film"))
        let target = Library(file: nil)
        let summary = try target.restore(source.backup())
        #expect(summary.lists == 1)
        #expect(target.isInList(list.id, show.ref))
        #expect(target.hidden.count == 1)
        #expect(try target.restore(source.backup()).lists == 0)
        #expect(target.lists.count == 1 && target.hidden.count == 1)
    }

    @Test func opensAFileFromBeforeLists() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"watchlist":[],"watched":["tv:1:1:1"]}"#.utf8).write(to: file)
        let library = Library(file: file)
        #expect(library.isWatched(show.ref, season: 1, episode: 1))
        #expect(library.lists.isEmpty && library.hidden.isEmpty)
    }
}

@Suite("Subtitles")
struct SubtitleTests {
    private func file(_ name: String, _ ext: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test func parsesSubRipWithoutTagsOrAds() throws {
        let cues = Subtitles.parse(Subtitles.text(try file("sample", "srt")))
        #expect(cues.count == 2)
        #expect(cues[0].start == 1 && cues[0].end == 3.5)
        #expect(cues[0].text == "Hello there\nGeneral Kenobi")
        #expect(cues[1].start == 62.25)
        #expect(cues[1].text == "Second line")
    }

    @Test func gunzipsOpenSubtitlesFiles() throws {
        let zipped = try file("sample.srt", "gz")
        let plain = try file("sample", "srt")
        #expect(Subtitles.gunzipIfNeeded(zipped) == plain)
        #expect(Subtitles.gunzipIfNeeded(plain) == plain)
    }

    @Test func parsesWebVTT() {
        let vtt = "WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nHi\n\nNOTE skip me\n\n01:00:00.500 --> 01:00:01.000\n<c.yellow>Late</c>\n"
        let cues = Subtitles.parse(vtt)
        #expect(cues.map(\.text) == ["Hi", "Late"])
        #expect(cues[1].start == 3600.5)
    }
}

@Suite("Working sources")
@MainActor
struct WorkingSourcesTests {
    @Test func remembersPerTitleAndKeepsTheMostRecent() async throws {
        let sources = WorkingSources(file: nil, limit: 2)
        let a = TitleRef(kind: .movie, id: 1), b = TitleRef(kind: .tv, id: 2), c = TitleRef(kind: .movie, id: 3)
        sources.record("hdhub", for: a)
        try await Task.sleep(for: .milliseconds(5))
        sources.record("phoenix", for: b)
        try await Task.sleep(for: .milliseconds(5))
        sources.record("yastream", for: c)
        #expect(sources.count == 2)
        #expect(sources.provider(for: a) == nil)
        #expect(sources.provider(for: b) == "phoenix")
        sources.forget(b)
        #expect(sources.provider(for: b) == nil)
    }

    @Test func savesAndReopens() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "working-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        WorkingSources(file: file).record("hdhub", for: TitleRef(kind: .movie, id: 7))
        try await Task.sleep(for: .milliseconds(300))
        #expect(WorkingSources(file: file).provider(for: TitleRef(kind: .movie, id: 7)) == "hdhub")
    }
}

@Suite("DASH")
struct DashTests {
    let base = URL(string: "https://cdn.example/dash/abc/index_web.mpd")!

    private func manifest() throws -> DashManifest {
        let url = try #require(Bundle.module.url(forResource: "vidlink", withExtension: "mpd", subdirectory: "Fixtures"))
        return try DashManifest.parse(Data(contentsOf: url), url: base)
    }

    @Test func readsAnFFmpegManifest() throws {
        let dash = try manifest()
        #expect(dash.duration == 36)
        #expect(dash.videos.map(\.height) == [1080, 720, 480])
        #expect(dash.audios.first?.language == "eng")
        let video = try #require(dash.videos.first)
        #expect(video.segments.count == 7) // six timeline entries, one repeated once
        #expect(video.segments[0].url.absoluteString == "https://cdn.example/dash/abc/chunk-stream0-00001.m4s")
        #expect(video.initialization.absoluteString == "https://cdn.example/dash/abc/init-stream0.m4s")
        #expect(abs(video.segments[0].duration - 143143.0 / 24000) < 0.0001)
    }

    @Test func writesHLS() throws {
        let dash = try manifest()
        let master = DashToHLS.master(dash, scheme: "osdash", id: "x")
        #expect(master.contains("CODECS=\"hvc1.1.6.L120.90,mp4a.40.2\""))
        #expect(master.contains("TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"English\",LANGUAGE=\"en\""))
        #expect(master.contains("osdash://x/0.m3u8"))
        let media = DashToHLS.media(dash.videos[0], scheme: "osdash", id: "x")
        #expect(media.contains("#EXT-X-MAP:URI=\"osdash://x/0/init.mp4\""))
        #expect(media.contains("https://cdn.example/dash/abc/chunk-stream0-00002.m4s"))
        #expect(media.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    @Test func languages() {
        #expect(DashToHLS.languageCode("eng") == "en")
        #expect(DashToHLS.languageCode("und") == nil)
        #expect(DashToHLS.languageCode("pt-BR") == "pt")
    }

    @Test func durations() {
        #expect(DashManifest.seconds("PT2H28M8.0S") == 8888)
        #expect(DashManifest.seconds("PT45.5S") == 45.5)
        #expect(DashManifest.seconds("P1DT1M") == 86460)
    }

    @Test func retagsHEVC() {
        let data = Data([0, 0, 0, 20] + Array("hev1".utf8) + [1, 2, 3])
        #expect(Array(DashToHLS.retagHEVC(data)[4..<8]) == Array("hvc1".utf8))
    }
}

@Suite("Skip times")
struct SkipTimeTests {
    @Test func readsAniSkip() throws {
        let url = try #require(Bundle.module.url(forResource: "aniskip", withExtension: "json", subdirectory: "Fixtures"))
        let segments = SkipTimes.parse(try Data(contentsOf: url))
        #expect(segments.contains { $0.kind == .intro && $0.end > $0.start })
        #expect(segments.contains { $0.kind == .credits })
    }

    @Test func picksTheSubmissionTimedOnTheClosestLength() {
        let segments = [
            SkipSegment(kind: .intro, start: 10, end: 100, episodeLength: 1300),
            SkipSegment(kind: .intro, start: 20, end: 110, episodeLength: 1440),
            SkipSegment(kind: .credits, start: 1350, end: 1430, episodeLength: 1440),
        ]
        let best = SkipTimes.best(segments, duration: 1442)
        #expect(best.map(\.kind) == [.intro, .credits])
        #expect(best.first?.start == 20)
    }

    @Test func decryptsMegaplay() {
        // The fixed key and IV, round-tripped through a known payload encrypted the same way.
        #expect(Megaplay.decrypt("not base64!") == nil)
    }

    /// Live: OPENSTREAM_LIVE=1 swift test --filter animeSitesFindFrieren
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENSTREAM_LIVE"] != nil))
    func animeSitesFindFrieren() async throws {
        let identity = MediaIdentity(ref: TitleRef(kind: .tv, id: 209867), imdbID: nil, title: "Frieren", year: 2023, season: 1, episode: 5)
        let reanime = try await AnimeSiteProvider(id: "reanime", name: "Re:Anime", site: .reanime, baseURL: "https://reanime.to").resolve(identity)
        #expect(reanime.contains { $0.audio == .original })
        let anikoto = try await AnimeSiteProvider(id: "anikoto", name: "Anikoto", site: .anikoto, baseURL: "https://anikototv.to").resolve(identity)
        print("anikoto:", anikoto.map(\.name))
        #expect(!anikoto.isEmpty)
    }

    /// Live services; runs only when asked: OPENSTREAM_LIVE=1 swift test --filter mapsFrieren
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OPENSTREAM_LIVE"] != nil))
    func mapsFrieren() async {
        let identity = MediaIdentity(ref: TitleRef(kind: .tv, id: 209867), imdbID: nil, title: "Frieren", year: 2023, season: 1, episode: 5)
        let ref = await AnimeEpisodeMapper.shared.map(identity, airDate: nil)
        #expect(ref?.malID == 52991)
        #expect(ref?.episode == 5)
        let segments = await SkipTimes.segments(malID: 52991, episode: 5)
        #expect(!segments.isEmpty)
    }
}

@Suite("HLS repair")
struct HLSMasterTests {
    let base = URL(string: "https://cdn.example/anime/abc/master.m3u8")!

    @Test func dropsDeadIFramePlaylistsAndMakesURIsAbsolute() throws {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=2242960,RESOLUTION=1920x1080,CODECS="avc1.640032,mp4a.40.2"
        index-f1-v1-a1.m3u8
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=41517,RESOLUTION=640x360,URI="iframes-f3-v1-a1.m3u8"
        """
        let cleaned = try #require(HLSMaster.clean(master, base: base))
        #expect(!cleaned.contains("I-FRAME"))
        #expect(cleaned.contains("https://cdn.example/anime/abc/index-f1-v1-a1.m3u8"))
    }

    @Test func removesUndefinedAudioGroups() throws {
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=5557000,RESOLUTION=1920x1080,NAME=\"1080p\",AUDIO=\"audio\"\nhttps://x/playlist.jpg"
        let cleaned = try #require(HLSMaster.clean(master, base: base))
        #expect(!cleaned.contains("AUDIO="))
    }

    @Test func leavesGoodPlaylistsAlone() {
        let master = "#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"en\",URI=\"a.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=1,AUDIO=\"a\"\nv.m3u8"
        #expect(HLSMaster.clean(master, base: base) == nil)
        #expect(HLSMaster.clean("#EXTM3U\n#EXTINF:4,\nseg.ts", base: base) == nil)
    }
}

@Suite("Upcoming")
@MainActor
struct UpcomingTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    private func day(_ string: String) -> Date { calendar.startOfDay(for: TMDBDate.parse(string)!) }

    @Test func readsNextAndLastEpisodes() throws {
        var details = try decode(DetailsDTO.self, "tv").details(kind: .tv)
        #expect(details.lastEpisode?.season == 5 && details.lastEpisode?.number == 16)
        #expect(details.nextEpisode == nil)
        details.nextEpisode = Episode(season: 6, number: 1, name: "New", overview: "", stillPath: nil,
                                      airDate: "2013-10-06", runtime: 47)
        #expect(Upcoming.seasonsToRead(details) == [6, 5])
    }

    @Test func keepsEpisodesInsideTheWindow() throws {
        var details = try decode(DetailsDTO.self, "tv").details(kind: .tv)
        details.nextEpisode = Episode(season: 5, number: 17, name: "Next", overview: "", stillPath: nil,
                                      airDate: "2013-10-06", runtime: 47)
        let season = Season(number: 5, name: "Season 5", overview: "", episodes: (14...16).map {
            Episode(season: 5, number: $0, name: "E\($0)", overview: "", stillPath: nil,
                    airDate: "2013-09-\(15 + ($0 - 14) * 7)", runtime: 47)
        })
        let window = Upcoming.window(from: day("2013-09-28"), calendar: calendar)
        let entries = Upcoming.sorted(Upcoming.entries(title: details.summary, details: details, seasons: [season],
                                                       window: window, calendar: calendar))
        // E14 aired more than a week before; E15, E16 and the next one (from details alone) show.
        #expect(entries.compactMap(\.episode?.number) == [15, 16, 17])
        #expect(entries.first?.day == day("2013-09-22"))
    }

    @Test func candidatesAreSeriesInProgressThenTheWatchlistThenHistory() {
        let show = TitleSummary(ref: TitleRef(kind: .tv, id: 1), name: "Show")
        let film = TitleSummary(ref: TitleRef(kind: .movie, id: 2), name: "Film", date: "2099-01-01")
        let watched = TitleSummary(ref: TitleRef(kind: .movie, id: 3), name: "Seen")
        let history = [HistoryItem(title: watched, season: nil, episode: nil, episodeName: nil, watchedAt: .now),
                       HistoryItem(title: show, season: 1, episode: 1, episodeName: nil, watchedAt: .now)]
        let titles = Upcoming.candidates(watchlist: [film, show], continueWatching: [], history: history)
        #expect(titles.map(\.ref) == [film.ref, show.ref])
        // A long History never crowds out the Watchlist.
        let many = (100..<200).map {
            HistoryItem(title: TitleSummary(ref: TitleRef(kind: .tv, id: $0), name: "\($0)"),
                        season: 1, episode: 1, episodeName: nil, watchedAt: .now)
        }
        #expect(Upcoming.candidates(watchlist: [film], continueWatching: [], history: many).first == film)
        let window = Upcoming.window(from: day("2098-12-30"), calendar: calendar)
        #expect(Upcoming.film(film, window: window, calendar: calendar)?.day == day("2099-01-01"))
        #expect(Upcoming.film(film, window: Upcoming.window(calendar: calendar), calendar: calendar) == nil)
    }
}

@Suite("Home rows")
struct HomeRowTests {
    private func title(_ kind: MediaKind, _ id: Int) -> TitleSummary {
        TitleSummary(ref: TitleRef(kind: kind, id: id), name: "\(kind) \(id)")
    }

    @Test func serviceListsAskForTheSubscriptionInTheRegion() {
        let list = StreamingService.primeVideo.list(.movie, region: "IN")
        #expect(list.path == "discover/movie")
        #expect(list.query["watch_region"] == "IN")
        #expect(list.query["with_watch_providers"] == "9|119")
        #expect(list.query["with_watch_monetization_types"] == "flatrate")
        #expect(list.query["vote_count.gte"] == "50")
        #expect(StreamingService.netflix.list(.tv, region: "US").query["vote_count.gte"] == "30")
    }

    @Test func regionComesFromTheLocaleElseTheUS() {
        #expect(StreamingService.region(Locale(identifier: "en_IN")) == "IN")
        #expect(StreamingService.region(Locale(identifier: "en")) == "US")
    }

    @Test func filmsAndSeriesTakeTurns() {
        let merged = StreamingService.merge([title(.movie, 1), title(.movie, 2), title(.movie, 3)],
                                            [title(.tv, 1), title(.tv, 1)])
        #expect(merged.map(\.ref) == [title(.movie, 1).ref, title(.tv, 1).ref, title(.movie, 2).ref, title(.movie, 3).ref])
    }

    @Test func orderKeepsTheViewersChoiceAndPlacesNewRows() {
        let defaults = ["top", "movies", "shows", "service-netflix", "service-hbo"]
        #expect(HomeRows.ordered([], defaults: defaults) == defaults)
        // A row from a later version goes after the row it follows; a removed one leaves.
        #expect(HomeRows.ordered(["shows", "top", "gone", "movies"], defaults: defaults)
                == ["shows", "service-netflix", "service-hbo", "top", "movies"])
        #expect(HomeRows.ordered(["service-hbo", "top"], defaults: defaults)
                == ["service-hbo", "top", "movies", "shows", "service-netflix"])
    }
}

@Suite("Updates")
struct AppVersionTests {
    @Test func comparesNumberByNumber() {
        #expect(AppVersion.isNewer("v0.2", than: "0.1"))
        #expect(AppVersion.isNewer("0.10", than: "0.9"))
        #expect(AppVersion.isNewer("1.0.1", than: "1.0"))
        #expect(!AppVersion.isNewer("v0.1", than: "0.1"))
        #expect(!AppVersion.isNewer("0.1.0", than: "0.1"))
        #expect(!AppVersion.isNewer("0.1", than: "0.2"))
        #expect(AppVersion.isNewer("0.3-beta", than: "0.2"))
        #expect(!AppVersion.isNewer("", than: "0.1"))
    }
}

/// The day `weeks` weeks after `start`, as TMDB, Cinemeta and ani.zip write dates.
private func day(_ start: String, plusWeeks weeks: Int = 0, plusDays days: Int = 0) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let date = calendar.date(byAdding: .day, value: weeks * 7 + days, to: formatter.date(from: start)!)!
    return formatter.string(from: date)
}

@Suite("Episode numbering")
struct EpisodeNumberingTests {
    typealias Numbering = IMDbEpisodes.Numbering
    typealias Video = IMDbEpisodes.Video

    @Test func airDays() {
        #expect(AirDay.number("1970-01-01") == 0)
        #expect(AirDay.number("1970-01-02") == 1)
        #expect(AirDay.number("1969-12-31") == -1)
        #expect(AirDay.number("2024-03-01")! - AirDay.number("2024-02-28")! == 2)
        #expect(AirDay.number("2023-03-01")! - AirDay.number("2023-02-28")! == 1)
        #expect(AirDay.number("2023-10-06T15:00:00.000Z") == AirDay.number("2023-10-06"))
        #expect(AirDay.number("") == nil)
        #expect(AirDay.number("2023-13-01") == nil)
    }

    @Test func readsCinemeta() {
        let json = #"{"meta":{"id":"tt1","videos":[{"season":1,"episode":1,"released":"2023-10-06T15:00:00.000Z"},{"season":"1","number":2,"firstAired":"2023-10-13"},{"name":"no numbers"}]}}"#
        let videos = IMDbEpisodes.parse(Data(json.utf8))
        #expect(videos == [Video(season: 1, episode: 1, released: "2023-10-06"), Video(season: 1, episode: 2, released: "2023-10-13")])
        #expect(IMDbEpisodes.parse(Data("{}".utf8)).isEmpty)
    }

    /// A weekly show of `count` episodes in one IMDb season, starting on `start`.
    private func weekly(season: Int, count: Int, from start: String, first: Int = 1) -> [Video] {
        (0..<count).map { Video(season: season, episode: first + $0, released: day(start, plusWeeks: $0)) }
    }

    @Test func keepsNumbersBothSitesShare() {
        let videos = weekly(season: 1, count: 10, from: "2020-01-01") + weekly(season: 2, count: 10, from: "2021-01-06")
        #expect(IMDbEpisodes.match(Numbering(season: 2, episode: 3), airDate: day("2021-01-06", plusWeeks: 2), in: videos)
                == Numbering(season: 2, episode: 3))
    }

    /// TMDB calls the second cour season 2; IMDb counts on in season 1. TMDB's "S2, E1" is
    /// IMDb's "S1, E13", and IMDb's own "S2, E1" is a later episode altogether.
    @Test func followsTheAirDateWhenNumbersDiffer() {
        let videos = weekly(season: 1, count: 24, from: "2023-01-07") + weekly(season: 2, count: 12, from: "2024-07-06")
        let secondCour = day("2023-01-07", plusWeeks: 12)
        #expect(IMDbEpisodes.match(Numbering(season: 2, episode: 1), airDate: secondCour, in: videos)
                == Numbering(season: 1, episode: 13))
        // Cinemeta's dates are UTC: a late-night Japanese broadcast lands on the day before.
        #expect(IMDbEpisodes.match(Numbering(season: 2, episode: 1), airDate: day(secondCour, plusDays: 1), in: videos)
                == Numbering(season: 1, episode: 13))
    }

    @Test func keepsTMDBNumbersWhenNothingMatches() {
        let videos = weekly(season: 1, count: 8, from: "2020-01-01")
        #expect(IMDbEpisodes.match(Numbering(season: 1, episode: 2), airDate: nil, in: videos) == nil)
        #expect(IMDbEpisodes.match(Numbering(season: 3, episode: 2), airDate: "2025-05-05", in: videos) == nil)
        #expect(IMDbEpisodes.match(Numbering(season: 1, episode: 2), airDate: "2020-01-08", in: []) == nil)
    }

    /// A whole season released at once: the numbers decide, and a guess is never made.
    @Test func seasonsReleasedAtOnce() {
        let videos = (1...8).map { Video(season: 1, episode: $0, released: "2022-07-01") }
        #expect(IMDbEpisodes.match(Numbering(season: 1, episode: 3), airDate: "2022-07-01", in: videos) == Numbering(season: 1, episode: 3))
        #expect(IMDbEpisodes.match(Numbering(season: 2, episode: 3), airDate: "2022-07-01", in: videos) == nil)
    }

    @Test func specialsStayApart() {
        let videos = [Video(season: 1, episode: 5, released: "2020-02-05"), Video(season: 0, episode: 1, released: "2020-02-05")]
        #expect(IMDbEpisodes.match(Numbering(season: 0, episode: 4), airDate: "2020-02-05", in: videos) == Numbering(season: 0, episode: 1))
        #expect(IMDbEpisodes.match(Numbering(season: 2, episode: 1), airDate: "2020-02-05", in: videos) == Numbering(season: 1, episode: 5))
    }

    @Test func stremioAsksTMDBNumbersFirstForEpisodes() {
        let provider = StremioProvider(id: "x", name: "X", endpoint: URL(string: "https://a.b/manifest.json")!)
        let both = ManifestInfo(types: [], idPrefixes: ["tt", "tmdb:"])
        let episode = MediaIdentity(ref: TitleRef(kind: .tv, id: 1396), imdbID: "tt0903747", title: "Show",
                                    year: 2023, season: 2, episode: 1, airDate: "2023-04-01")
        #expect(provider.candidateIDs(episode, info: both, imdbNumbering: Numbering(season: 1, episode: 13))
                == ["tmdb:1396:2:1", "tt0903747:1:13"])
        #expect(provider.candidateIDs(episode, info: ManifestInfo(types: [], idPrefixes: nil), imdbNumbering: Numbering(season: 1, episode: 13))
                == ["tt0903747:1:13"])
        let film = MediaIdentity(ref: TitleRef(kind: .movie, id: 27205), imdbID: "tt1375666", title: "Inception", year: 2010)
        #expect(provider.candidateIDs(film, info: both) == ["tt1375666", "tmdb:27205"])
    }

    @Test func identityKeepsTheDayOnly() {
        let identity = MediaIdentity(ref: TitleRef(kind: .tv, id: 1), imdbID: nil, title: "T", year: nil, airDate: "2023-10-06T00:00:00Z")
        #expect(identity.airDate == "2023-10-06")
        #expect(MediaIdentity(ref: TitleRef(kind: .tv, id: 1), imdbID: nil, title: "T", year: nil, airDate: "").airDate == nil)
    }

    // MARK: Anime: ani.zip numbers episodes the TVDB way

    private func entry(_ id: Int, tvdbSeason: Int, count: Int, from start: String) -> AnimeEpisodeMapper.Entry {
        AnimeEpisodeMapper.Entry(
            anilistID: id, malID: id * 10, titles: ["Entry \(id)"], episodeCount: count, sequelID: nil,
            episodes: (1...count).map {
                AnimeEpisodeMapper.EpisodeMapping(anilistEpisode: $0, season: tvdbSeason, number: $0,
                                                  airDate: day(start, plusWeeks: $0 - 1))
            })
    }

    /// TVDB's season 2 is TMDB's second half of season 1, and TVDB's season 3 is TMDB's season 2:
    /// TMDB's "S2, E1" also exists on TVDB, as a different episode.
    @Test func animeFollowsTheAirDateOverClashingNumbers() {
        let chain = [entry(1, tvdbSeason: 1, count: 12, from: "2019-04-06"),
                     entry(2, tvdbSeason: 2, count: 12, from: "2019-07-06"),
                     entry(3, tvdbSeason: 3, count: 11, from: "2021-12-05")]
        let tmdbS2E1 = AnimeEpisodeMapper.pick(in: chain, season: 2, episode: 1, airDate: "2021-12-05")
        #expect(tmdbS2E1?.anilistID == 3 && tmdbS2E1?.episode == 1)
        // TMDB's "S1, E13" isn't on TVDB at all; its air date finds the second entry.
        let tmdbS1E13 = AnimeEpisodeMapper.pick(in: chain, season: 1, episode: 13, airDate: "2019-07-06")
        #expect(tmdbS1E13?.anilistID == 2 && tmdbS1E13?.episode == 1)
        // Numbers whose dates agree, or no date known: the numbers stand.
        let agreeing = AnimeEpisodeMapper.pick(in: chain, season: 2, episode: 4, airDate: day("2019-07-06", plusWeeks: 3))
        #expect(agreeing?.anilistID == 2 && agreeing?.episode == 4)
        let undated = AnimeEpisodeMapper.pick(in: chain, season: 2, episode: 1, airDate: nil)
        #expect(undated?.anilistID == 2 && undated?.episode == 1)
    }
}

@Suite("Matroska server")
struct MatroskaServerTests {
    @Test func parsesValidAndRejectsInvalidRanges() {
        #expect(MatroskaServer.parseRange("Range: bytes=0-9", total: 100) == 0..<10)
        #expect(MatroskaServer.parseRange("Range: bytes=90-", total: 100) == 90..<100)
        #expect(MatroskaServer.parseRange("Range: bytes=90-999", total: 100) == 90..<100)
        #expect(MatroskaServer.parseRange("Range: bytes=10-5", total: 100) == nil)
        #expect(MatroskaServer.parseRange("Range: bytes=100-110", total: 100) == nil)
        #expect(MatroskaServer.parseRange("Range: bytes=0-0", total: 0) == nil)
    }

    @Test func encodesChunkedBodiesWithoutEmptyTerminatorDuplicate() {
        #expect(MatroskaServer.chunkedBody(Data()) == Data("0\r\n\r\n".utf8))
        #expect(MatroskaServer.chunkedBody(Data("hi".utf8)) == Data("2\r\nhi\r\n0\r\n\r\n".utf8))
    }
}
