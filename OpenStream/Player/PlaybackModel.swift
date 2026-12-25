import AVFoundation
import Foundation
import Observation
import OpenStreamCore
import os

/// The one player of the app. Finds streams for a film or episode, plays the best one, moves on
/// to the next if a stream fails, remembers where the viewer is, and lines up the next episode.
@Observable
final class PlaybackModel {
    enum Phase: Equatable {
        case idle
        /// Reading the title and its episodes before sources can be asked.
        case preparing
        case searching
        /// A stream was picked and AVFoundation is opening it.
        case loading
        case playing
        case failed(String)
    }

    let player = AVPlayer()
    private(set) var phase: Phase = .idle
    private(set) var title: TitleSummary?
    private(set) var details: TitleDetails?
    private(set) var episode: Episode?
    private(set) var seasonEpisodes: [Episode] = []
    private(set) var nextEpisode: Episode?
    private(set) var statuses: [String: SourceStatus] = [:]
    private(set) var sources: [StreamSource] = []
    private(set) var current: StreamSource?
    private(set) var failedSources: Set<String> = []
    /// The credits are close and there's an episode after this one.
    private(set) var showsUpNext = false
    /// Seconds until the next episode starts by itself.
    private(set) var countdown: Int?
    /// Bumped to ask the app to bring the player window forward.
    private(set) var windowRequests = 0
    /// When this film or episode was asked for.
    private(set) var startedAt = Date.now
    /// The picture is waiting for data: after a seek, or a slow stream.
    private(set) var isBuffering = false
    private(set) var bufferingSince: Date?
    /// Every stream found failed, so the sources held back are being asked too.
    private(set) var isLookingFurther = false
    private(set) var subtitleOptions: [SubtitleOption] = []
    private(set) var selectedSubtitle: SubtitleOption?
    private(set) var isLoadingSubtitle = false
    private(set) var subtitleError: String?
    /// The subtitle line on screen now.
    private(set) var cueText: String?
    /// The intro, recap or credits playing now, when its times are known.
    private(set) var activeSkip: SkipSegment?
    /// The playing stream's own audio tracks, when it has a choice of them.
    private(set) var audioTracks: [AVMediaSelectionOption] = []
    private(set) var selectedAudioTrack: AVMediaSelectionOption?
    /// Subtitles inside the playing file: made for it, so always in time with it.
    private(set) var embeddedSubtitles: [AVMediaSelectionOption] = []
    private(set) var selectedEmbeddedSubtitle: AVMediaSelectionOption?

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private let tmdb: TMDB
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var identity: MediaIdentity?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var pickTask: Task<Void, Never>?
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var searching = false
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var finishedThisItem = false
    @ObservationIgnored private var lastSaved: Date = .distantPast
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var failObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var errorLogObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var controlObservation: NSKeyValueObservation?
    @ObservationIgnored private var subtitleObserver: Any?
    @ObservationIgnored private var bufferTask: Task<Void, Never>?
    @ObservationIgnored private var furtherTask: Task<Void, Never>?
    @ObservationIgnored private var subtitleTask: Task<Void, Never>?
    @ObservationIgnored private var lookedFurther = false
    @ObservationIgnored private var hardErrors = 0
    @ObservationIgnored private var cues: [SubtitleCue] = []
    @ObservationIgnored private var audibleGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var skipTimes: [SkipSegment] = []
    @ObservationIgnored private var skipTask: Task<Void, Never>?
    @ObservationIgnored private var autoSkipped: Set<SkipSegment.Kind> = []
    @ObservationIgnored let search = SearchHub()
    @ObservationIgnored private var warmTask: Task<Void, Never>?
    @ObservationIgnored private var searchStarted = Date.now
    /// Times the playing stream was opened again after losing its connection.
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var warmedNext = false
    /// The viewer turned subtitles off or picked some for this film, so nothing picks for them.
    @ObservationIgnored private var choseSubtitles = false
    @ObservationIgnored private var legibleGroup: AVMediaSelectionGroup?
    /// Search Again asks the resting sources too.
    @ObservationIgnored private var searchesEverywhere = false
    /// Seconds the current stream has really played, by the clock (time observers also fire on
    /// seeks and rate changes, so they can't be counted); at 5 its source is remembered.
    @ObservationIgnored private var playedSeconds: Double = 0
    @ObservationIgnored private var lastPlayingTick: Date?
    @ObservationIgnored private var rememberedThisStream = false
    @ObservationIgnored private var openSubtitles: [SubtitleOption] = []

    init(tmdb: TMDB, library: Library) {
        self.tmdb = tmdb
        self.library = library
        player.preventsDisplaySleepDuringVideoPlayback = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 2),
                                                      queue: .main, using: Self.tick(self))
        subtitleObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10),
                                                          queue: .main, using: Self.subtitleTick(self))
        controlObservation = player.observe(\.timeControlStatus, options: [.new], changeHandler: Self.controlChanged(self))
    }

    var isActive: Bool { phase != .idle }

    /// "S1, E3 · Pilot" for an episode.
    var episodeLine: String? {
        guard let episode else { return nil }
        return "S\(episode.season), E\(episode.number) · \(episode.name)"
    }

    // MARK: Starting

    /// Plays a film, or a series from where the viewer is (or its first episode).
    func play(_ title: TitleSummary, details: TitleDetails? = nil, episode: Episode? = nil, seasonEpisodes: [Episode] = []) {
        if title.kind == .tv, episode == nil, let item = library.continueItem(for: title.ref) {
            resume(item)
            return
        }
        start(title, details: details, season: episode?.season, episode: episode?.number, episodes: seasonEpisodes)
    }

    func resume(_ item: ContinueItem) {
        start(item.title, details: nil, season: item.season, episode: item.episode, episodes: [])
    }

    func playNextEpisode() {
        guard let title, let nextEpisode else { return }
        let episodes = seasonEpisodes.contains(nextEpisode) ? seasonEpisodes : []
        start(title, details: details, season: nextEpisode.season, episode: nextEpisode.number, episodes: episodes)
    }

    func play(episode: Episode) {
        guard let title else { return }
        start(title, details: details, season: episode.season, episode: episode.number, episodes: seasonEpisodes)
    }

    private func start(_ title: TitleSummary, details: TitleDetails?, season: Int?, episode: Int?, episodes: [Episode]) {
        saveProgress()
        tearDownItem()
        searchTask?.cancel()
        furtherTask?.cancel()
        subtitleTask?.cancel()
        countdownTask?.cancel()
        lookedFurther = false
        isLookingFurther = false
        pickTask?.cancel()
        pickTask = nil
        skipTask?.cancel()
        skipTimes = []
        activeSkip = nil
        autoSkipped = []
        isLookingForMore = false
        subtitleOptions = []
        openSubtitles = []
        selectedSubtitle = nil
        subtitleError = nil
        cues = []
        cueText = nil
        chosenQuality = nil
        lastSubtitle = (nil, nil)
        choseSubtitles = false
        warmedNext = false
        retries = 0
        startedAt = .now
        self.title = title
        self.details = details?.ref == title.ref ? details : nil
        self.episode = nil
        nextEpisode = nil
        sources = []
        statuses = [:]
        failedSources = []
        current = nil
        countdown = nil
        showsUpNext = false
        phase = .preparing
        windowRequests += 1

        searchTask = Task {
            do {
                let details: TitleDetails
                if let known = self.details {
                    details = known
                } else {
                    details = try await tmdb.details(title.ref)
                }
                self.details = details
                if title.kind == .tv {
                    try await chooseEpisode(details: details, season: season, episode: episode, episodes: episodes)
                }
                guard !Task.isCancelled else { return }
                let identity = Self.identity(details, episode: self.episode)
                self.identity = identity
                Log.playback.notice("Start \(identity.key, privacy: .public) \(details.summary.name, privacy: .public)")
                pendingSeek = app?.settings.resumesPlayback == false ? nil
                    : library.resumeTime(title.ref, season: self.episode?.season, episode: self.episode?.number)
                loadSubtitleOptions(identity)
                loadSkipTimes(identity, details: details)
                await findSources(identity)
            } catch is CancellationError {
            } catch {
                phase = .failed(error.friendlyMessage)
            }
        }
    }

    private func chooseEpisode(details: TitleDetails, season: Int?, episode: Int?, episodes: [Episode]) async throws {
        let seasonNumber = season ?? details.playableSeasons.first?.number ?? 1
        var list = episodes.first?.season == seasonNumber ? episodes : []
        if list.isEmpty { list = try await tmdb.season(details.ref.id, number: seasonNumber).episodes }
        seasonEpisodes = list
        let chosen = list.first { $0.number == episode } ?? list.first { $0.hasAired } ?? list.first
        self.episode = chosen
        nextEpisode = try? await following(chosen, in: list, details: details)
    }

    /// The episode after this one: the next in its season, else the first of the next season.
    private func following(_ episode: Episode?, in list: [Episode], details: TitleDetails) async throws -> Episode? {
        guard let episode else { return nil }
        if let next = list.first(where: { $0.number == episode.number + 1 }) { return next.hasAired ? next : nil }
        let seasons = details.playableSeasons.map(\.number).filter { $0 > 0 }.sorted()
        guard let nextSeason = seasons.first(where: { $0 > episode.season }) else { return nil }
        let first = try await tmdb.season(details.ref.id, number: nextSeason).episodes.first
        return first?.hasAired == true ? first : nil
    }

    // MARK: Sources

    private func findSources(_ identity: MediaIdentity) async {
        guard let finder = app?.sources.finder else { return }
        if finder.providers.isEmpty {
            phase = .failed("No sources are on. Turn some on in Sources.")
            return
        }
        let everywhere = searchesEverywhere
        searchesEverywhere = false
        phase = .searching
        searching = true
        searchStarted = search.started(identity) ?? .now
        let resting = everywhere ? [] : app?.sources.resting ?? []
        if !resting.isEmpty { Log.playback.info("Resting: \(resting.sorted().joined(separator: ", "), privacy: .public)") }
        // The title page may have begun this search already; then its answers are waiting.
        for await update in search.updates(identity, finder: finder, skipping: resting) {
            guard !Task.isCancelled else { break }
            app?.sources.record(update.providerID, update.status)
            statuses[update.providerID] = update.status
            if case .failed(let message) = update.status {
                Log.playback.info("Source \(update.providerID, privacy: .public) failed: \(message, privacy: .public)")
            }
            if !update.sources.isEmpty {
                Log.playback.notice("Source \(update.providerID, privacy: .public) found \(update.sources.count) streams")
                sources = rank(sources + update.sources)
                refreshSubtitleOptions()
            }
            schedulePick()
        }
        guard !Task.isCancelled else { return }
        searching = false
        if current == nil {
            pickTask?.cancel()
            pickTask = nil
            pickBest()
        }
    }

    /// Asked first for this title: the source that last played it, else Windows' choice.
    private var firstSource: String {
        title.flatMap { app?.workingSources.provider(for: $0.ref) } ?? StreamFinder.firstSource(isAnime: isAnime)
    }

    /// Animation from Japan, China or Korea; a cartoon from anywhere else is an ordinary film to
    /// the sources.
    var isAnime: Bool { details.map(Self.isAnime) ?? false }

    static func isAnime(_ details: TitleDetails) -> Bool {
        details.genres.contains { $0.id == 16 } && ["ja", "zh", "cn", "ko"].contains(details.summary.originalLanguage ?? "ja")
    }

    private var wantedLanguage: String? { app?.settings.audioLanguage(isAnime: isAnime) }

    /// Begins looking before Play is pressed, and opens the likely pick, so the picture is there
    /// almost at once. Web players aren't loaded for this.
    func warm(_ details: TitleDetails, episode: Episode?) {
        guard let app, app.settings.startsAutomatically, !app.sources.finder.providers.isEmpty else { return }
        let identity = Self.identity(details, episode: episode)
        guard !search.isWarm(identity) else { return }
        let updates = search.updates(identity, finder: app.sources.finder, skipping: app.sources.resting, holdingFallback: true)
        let anime = Self.isAnime(details)
        let first = app.workingSources.provider(for: details.ref) ?? StreamFinder.firstSource(isAnime: anime)
        let language = app.settings.audioLanguage(isAnime: anime)
        warmTask?.cancel()
        warmTask = Task {
            var found: [StreamSource] = []
            for await update in updates { found += update.sources }
            guard !Task.isCancelled,
                  let best = StreamFinder.rank(found, order: app.sources.rankingOrder, maxQuality: app.settings.streamQualityCap,
                                               language: language, first: first).first, best.isLikelyPlayable
            else { return }
            await StreamAssets.prepare(best, languages: [language].compactMap { $0 })
        }
    }

    private static func identity(_ details: TitleDetails, episode: Episode?) -> MediaIdentity {
        MediaIdentity(ref: details.ref, imdbID: details.imdbID, title: details.summary.name, originalTitle: details.originalName,
                      year: details.summary.year, season: episode?.season ?? 1, episode: episode?.number ?? 1, airDate: episode?.airDate)
    }

    // MARK: Quality

    /// The picture sizes on offer, tallest first.
    var qualities: [StreamQuality] {
        Set(sources.filter { $0.isLikelyPlayable && !failedSources.contains($0.id) }.map(\.quality)).subtracting([.unknown]).sorted(by: >)
    }

    /// The size the viewer asked for in this film; nil lets the app choose.
    private(set) var chosenQuality: StreamQuality?

    func setQuality(_ quality: StreamQuality?) {
        chosenQuality = quality
        let usable = sources.filter { $0.isLikelyPlayable && !failedSources.contains($0.id) }
        guard let next = quality.map({ wanted in usable.filter { $0.quality == wanted } })?.first ?? rank(usable).first,
              next.id != current?.id else { return }
        choose(next)
    }

    private func rank(_ sources: [StreamSource]) -> [StreamSource] {
        StreamFinder.rank(sources, order: app?.sources.rankingOrder ?? [],
                          maxQuality: app?.settings.streamQualityCap, language: wantedLanguage, first: firstSource)
    }

    /// Nothing beats the preferred source, so its answer is played at once. While it's still
    /// looking it gets eight seconds from the start; after that, the first stream found waits a
    /// moment for better ones.
    private func schedulePick() {
        guard current == nil, !sources.isEmpty, app?.settings.startsAutomatically != false else { return }
        let first = firstSource, cap = app?.settings.streamQualityCap
        if sources.contains(where: { $0.providerID == first && $0.isLikelyPlayable && (cap == nil || $0.quality <= cap!) }) {
            pickTask?.cancel()
            pickTask = nil
            pickBest()
            return
        }
        guard pickTask == nil else { return }
        let isAsked = statuses[first].map { !$0.isDone } ?? false
        let wait = isAsked ? max(2, 8 - Date.now.timeIntervalSince(searchStarted)) : 2
        pickTask = Task {
            try? await Task.sleep(for: .seconds(wait))
            pickTask = nil
            guard !Task.isCancelled, current == nil else { return }
            pickBest()
        }
    }

    private func pickBest() {
        guard app?.settings.startsAutomatically != false else {
            if phase == .searching, !searching { phase = sources.isEmpty ? .failed(noStreams) : .searching }
            return
        }
        if let next = sources.first(where: { $0.isLikelyPlayable && !failedSources.contains($0.id) }) {
            choose(next)
        } else if searching {
            phase = .searching
        } else if !lookedFurther, let identity, !skippedSources.isEmpty {
            lookFurther(identity)
        } else {
            Log.playback.error("Nothing playable: \(self.sources.count) streams, \(self.failedSources.count) failed")
            phase = .failed(sources.isEmpty ? noStreams : "This isn't playing right now. Try again in a little while.")
        }
    }

    /// Sources held back because others found streams first.
    private var skippedSources: Set<String> {
        Set(statuses.filter { $0.value == .skipped }.map(\.key))
    }

    /// Every stream found so far failed: ask the sources that were held back before giving up,
    /// as a viewer would by trying another source.
    private func lookFurther(_ identity: MediaIdentity) {
        guard let finder = app?.sources.finder else { return }
        let ids = skippedSources
        lookedFurther = true
        isLookingFurther = true
        searching = true
        phase = .searching
        Log.playback.notice("Looking further: \(ids.count) more sources")
        furtherTask = Task {
            for await update in finder.search(identity, only: ids) {
                guard !Task.isCancelled else { return }
                app?.sources.record(update.providerID, update.status)
                statuses[update.providerID] = update.status
                guard !update.sources.isEmpty else { continue }
                Log.playback.notice("Source \(update.providerID, privacy: .public) found \(update.sources.count) streams")
                sources = rank(sources + update.sources)
                refreshSubtitleOptions()
                if current == nil { pickBest() }
            }
            guard !Task.isCancelled else { return }
            searching = false
            isLookingFurther = false
            if current == nil { pickBest() }
        }
    }

    private var noStreams: String {
        "This isn't available to watch yet. New releases can take a few days."
    }

    /// Plays a stream, keeping the viewer's place when switching between streams.
    func choose(_ source: StreamSource) {
        let seconds = player.currentItem.map { CMTimeGetSeconds($0.currentTime()) } ?? 0
        if current != nil, seconds.isFinite, seconds > 5 { pendingSeek = seconds }
        tearDownItem()
        current = source
        phase = .loading
        finishedThisItem = false

        hardErrors = 0
        retries = 0
        playedSeconds = 0
        lastPlayingTick = nil
        rememberedThisStream = false
        Log.playback.notice("Play \(source.providerID, privacy: .public) \(source.quality.label, privacy: .public) \(source.container, privacy: .public) \(source.url.host() ?? "", privacy: .public)")
        refreshSubtitleOptions()

        // A stream that hasn't started in 20 seconds is as good as broken.
        stallTask = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, current?.id == source.id, phase == .loading else { return }
            sourceFailed(source)
        }

        // DASH has its manifest fetched and rewritten first; everything else opens at once.
        Task {
            let asset: AVURLAsset
            do {
                asset = try await StreamAssets.asset(for: source, languages: [wantedLanguage].compactMap { $0 })
            } catch {
                guard current?.id == source.id else { return }
                Log.playback.error("Couldn't open \(source.container, privacy: .public) from \(source.providerID, privacy: .public): \(error.localizedDescription, privacy: .public)")
                sourceFailed(source)
                return
            }
            guard current?.id == source.id else { return }
            if lacksItsLanguage(source) {
                Log.playback.notice("\(source.providerID, privacy: .public) has the wanted language only in a format that can't be played")
                sourceFailed(source)
                return
            }
            attach(asset, source: source)
        }
    }

    private func attach(_ asset: AVURLAsset, source: StreamSource) {
        let item = AVPlayerItem(asset: asset)
        if let cap = app?.settings.maxQuality, cap > 0 {
            // A square of the height's size: the width a stream reports varies with its shape.
            item.preferredMaximumResolution = CGSize(width: CGFloat(cap) * 16 / 9, height: CGFloat(cap))
        }
        statusObservation = item.observe(\.status, options: [.new], changeHandler: Self.statusChanged(self, source: source))
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                             queue: .main, using: Self.ended(self))
        failObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item,
                                                              queue: .main, using: Self.failedMidway(self, source: source))
        errorLogObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: item,
                                                                  queue: .main, using: Self.errorLogged(self, source: source))
        player.replaceCurrentItem(with: item)
        player.play()
    }

    /// A file can promise English and hold it only as DTS, which Apple's devices don't decode.
    /// Then another stream in that language comes first, when there is one.
    private func lacksItsLanguage(_ source: StreamSource) -> Bool {
        guard let wanted = wantedLanguage, source.audioLanguages.contains(wanted), let real = StreamAssets.languages(of: source),
              !real.isEmpty, !real.contains(wanted), !real.contains("und") else { return false }
        return sources.contains { $0.id != source.id && $0.isLikelyPlayable && !failedSources.contains($0.id) && $0.audioLanguages.contains(wanted) }
    }

    /// A film that was already playing most likely lost its connection for a moment, so the same
    /// stream is opened again, twice at most, before another takes over.
    private func dropped(_ source: StreamSource) {
        guard current?.id == source.id else { return }
        guard playedSeconds >= 5, retries < 2 else { return sourceFailed(source) }
        retries += 1
        Log.playback.notice("Reopening \(source.providerID, privacy: .public) after a drop")
        let count = retries
        choose(source)
        retries = count
    }

    private func sourceFailed(_ source: StreamSource) {
        guard current?.id == source.id else { return }
        StreamAssets.forget(source)
        Log.playback.error("Stream failed: \(source.providerID, privacy: .public) \(source.url.host() ?? "", privacy: .public) \(self.player.currentItem?.error?.localizedDescription ?? "", privacy: .public)")
        // A stream that drops mid-film hands its place to the next one.
        let seconds = player.currentItem.map { CMTimeGetSeconds($0.currentTime()) } ?? 0
        if seconds.isFinite, seconds > 5 { pendingSeek = seconds }
        failedSources.insert(source.id)
        current = nil
        tearDownItem()
        pickBest()
    }

    func searchAgain() {
        guard let title else { return }
        if let identity { search.forget(identity) }
        searchesEverywhere = true
        start(title, details: details, season: episode?.season, episode: episode?.number, episodes: seasonEpisodes)
    }

    // MARK: Progress

    func saveProgress() {
        guard app?.settings.pausesHistory != true else { return }
        guard let title, current != nil, let item = player.currentItem else { return }
        let seconds = CMTimeGetSeconds(item.currentTime())
        let duration = CMTimeGetSeconds(item.duration)
        guard seconds.isFinite, duration.isFinite, duration > 60 else { return }
        library.record(title, season: episode?.season, episode: episode?.number, episodeName: episode?.name,
                       stillPath: episode?.stillPath ?? title.backdropPath, seconds: seconds, duration: duration)
        lastSaved = .now
    }

    private func progressed(seconds: Double, duration: Double) {
        guard duration.isFinite, duration > 60, seconds.isFinite else { return }
        if Date.now.timeIntervalSince(lastSaved) >= 5 { saveProgress() }
        if !rememberedThisStream, let current, let title {
            let now = Date.now
            if player.timeControlStatus == .playing, let last = lastPlayingTick {
                playedSeconds += min(now.timeIntervalSince(last), 1.5)
            }
            lastPlayingTick = player.timeControlStatus == .playing ? now : nil
            if playedSeconds >= 5 {
                rememberedThisStream = true
                app?.workingSources.record(current.providerID, for: title.ref)
                Log.playback.info("Remembered \(current.providerID, privacy: .public) for \(title.ref.description, privacy: .public)")
            }
        }
        let segments = SkipTimes.best(skipTimes, duration: duration)
        let active = segments.first { seconds >= $0.start && seconds < $0.end - 2 }
        if active != activeSkip { activeSkip = active }
        if let active, active.kind != .credits, app?.settings.skipsIntros == true, !autoSkipped.contains(active.kind) {
            autoSkipped.insert(active.kind)
            skip(active)
        }
        let remaining = duration - seconds
        // Up Next comes up when the credits start, when they're known; else near the end.
        let inCredits = active?.kind == .credits
        let nearEnd = nextEpisode != nil && (inCredits || remaining < max(45, duration * 0.03))
        if nearEnd != showsUpNext { showsUpNext = nearEnd }
        // The next episode is looked for while this one's last minutes play.
        if !warmedNext, remaining < 240, let details, let nextEpisode {
            warmedNext = true
            warm(details, episode: nextEpisode)
        }
        if !finishedThisItem, seconds / duration >= Library.finishedFraction {
            finishedThisItem = true
            markFinished()
        }
    }

    private func markFinished() {
        guard let title, app?.settings.pausesHistory != true else { return }
        library.finish(title, season: episode?.season, episode: episode?.number, episodeName: episode?.name, next: nextEpisode)
    }

    private func itemEnded() {
        if !finishedThisItem {
            finishedThisItem = true
            markFinished()
        }
        if sleepTimer == .endOfItem {
            sleepTimer = nil
            return
        }
        guard nextEpisode != nil, app?.settings.autoplaysNextEpisode == true else { return }
        countdown = max(1, app?.settings.nextEpisodeCountdown ?? 5)
        countdownTask = Task {
            while let left = countdown, left > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                countdown = left - 1
            }
            guard !Task.isCancelled else { return }
            playNextEpisode()
        }
    }

    func cancelCountdown() {
        countdownTask?.cancel()
        countdown = nil
    }

    // MARK: Sleep timer

    /// When playback pauses by itself, as Android's sleep timer: after a time, or when this episode
    /// or film ends (and then nothing plays next).
    enum SleepTimer: Equatable {
        case at(Date)
        case endOfItem
    }

    private(set) var sleepTimer: SleepTimer?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?

    static let sleepMinutes = [15, 30, 45, 60, 90]

    func sleep(after minutes: Int) {
        let end = Date.now.addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimer = .at(end)
        sleepTask?.cancel()
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            sleepTimer = nil
            player.pause()
            saveProgress()
        }
    }

    func sleepAtEnd() {
        sleepTask?.cancel()
        sleepTimer = .endOfItem
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTimer = nil
    }

    // MARK: Stopping

    /// The player window closed.
    func stop() {
        saveProgress()
        searchTask?.cancel()
        furtherTask?.cancel()
        subtitleTask?.cancel()
        pickTask?.cancel()
        pickTask = nil
        countdownTask?.cancel()
        cancelSleepTimer()
        tearDownItem()
        cueText = nil
        phase = .idle
        current = nil
        showsUpNext = false
        countdown = nil
    }

    private func tearDownItem() {
        stallTask?.cancel()
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        if let errorLogObserver { NotificationCenter.default.removeObserver(errorLogObserver) }
        endObserver = nil
        failObserver = nil
        errorLogObserver = nil
        bufferTask?.cancel()
        isBuffering = false
        bufferingSince = nil
        audioTracks = []
        selectedAudioTrack = nil
        audibleGroup = nil
        legibleGroup = nil
        embeddedSubtitles = []
        selectedEmbeddedSubtitle = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: Waiting for data

    /// The spinner shows only when waiting lasts long enough to notice, so quick seeks stay calm.
    private func controlStatusChanged(_ status: AVPlayer.TimeControlStatus, reason: AVPlayer.WaitingReason?) {
        bufferTask?.cancel()
        guard status == .waitingToPlayAtSpecifiedRate, reason != .noItemToPlay, phase == .playing else {
            isBuffering = false
            bufferingSince = nil
            return
        }
        bufferTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            isBuffering = true
            bufferingSince = .now
            Log.playback.info("Waiting for data: \(reason?.rawValue ?? "", privacy: .public)")
        }
    }

    /// Moves by some seconds, never past either end.
    func jump(_ seconds: Double) {
        guard let item = player.currentItem else { return }
        let end = item.duration.seconds, target = max(0, item.currentTime().seconds + seconds)
        player.seek(to: CMTime(seconds: end.isFinite ? min(target, end - 1) : target, preferredTimescale: 600))
    }

    /// Subtitles off, or back to what was showing before; the first in the viewer's language if nothing was.
    func toggleSubtitles() -> Bool {
        if let shown = selectedEmbeddedSubtitle {
            lastSubtitle = (nil, shown)
            selectSubtitle(nil)
            return false
        }
        if let shown = selectedSubtitle {
            lastSubtitle = (shown, nil)
            selectSubtitle(nil)
            return false
        }
        let language = app?.settings.audioLanguage ?? "en"
        if let inside = lastSubtitle.inside ?? embeddedSubtitles.first(where: { Self.language(of: $0) == language }), embeddedSubtitles.contains(inside) {
            selectEmbeddedSubtitle(inside)
            return true
        }
        guard let option = lastSubtitle.file ?? subtitleOptions.first else { return false }
        selectSubtitle(option)
        return true
    }

    @ObservationIgnored private var lastSubtitle: (file: SubtitleOption?, inside: AVMediaSelectionOption?) = (nil, nil)

    /// The next stream, at the same spot: from the "slow" prompt.
    func tryAnotherStream() {
        guard let current else { return }
        Log.playback.notice("Viewer moved on from a slow stream")
        sourceFailed(current)
    }

    /// AVFoundation retries a missing segment every few seconds for a long time. Two hard HTTP
    /// refusals (gone, forbidden) mean the stream is broken here: move on at once.
    private func errorLogged(_ item: AVPlayerItem, source: StreamSource) {
        guard let event = item.errorLog()?.events.last, current?.id == source.id else { return }
        let comment = event.errorComment ?? ""
        Log.playback.error("Stream error \(event.errorStatusCode) \(comment, privacy: .public) on \(source.providerID, privacy: .public)")
        let http = comment.firstMatch(of: /HTTP (\d{3})/).flatMap { Int($0.1) }
        guard let http, [401, 403, 404, 410].contains(http) else { return }
        // Only a stream that's stuck counts: a missing side file (a trick-play playlist used
        // for scrubbing) mustn't switch away from a picture that keeps playing.
        let uri = event.uri ?? ""
        guard player.timeControlStatus != .playing, !uri.lowercased().contains("iframe") else {
            Log.playback.info("Ignored \(http) while playing: \(uri.suffix(60), privacy: .public)")
            return
        }
        hardErrors += 1
        if hardErrors >= 2 { sourceFailed(source) }
    }

    // MARK: Skipping

    /// AniSkip's times, for anime only: the episode is mapped to its MyAnimeList entry first.
    private func loadSkipTimes(_ identity: MediaIdentity, details: TitleDetails) {
        guard isAnime else { return }
        skipTask = Task {
            guard let ref = await AnimeEpisodeMapper.shared.map(identity), let malID = ref.malID else { return }
            let found = await SkipTimes.segments(malID: malID, episode: identity.ref.kind == .movie ? 1 : ref.episode)
            guard !Task.isCancelled else { return }
            skipTimes = found
            Log.playback.info("Skip times: \(found.map(\.kind.rawValue).joined(separator: ", "), privacy: .public) (MAL \(malID) ep \(ref.episode))")
        }
    }

    func skip(_ segment: SkipSegment) {
        Log.playback.info("Skipping \(segment.kind.rawValue, privacy: .public)")
        activeSkip = nil
        let target = segment.end
        Task { await player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) }
    }

    // MARK: Audio

    /// Reads the stream's audio tracks once it opens, and switches to the viewer's language if the
    /// stream has it.
    private func loadAudioTracks(_ item: AVPlayerItem, source: StreamSource) {
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
                  current?.id == source.id, player.currentItem === item
            else { return }
            audibleGroup = group
            audioTracks = group.options
            selectedAudioTrack = item.currentMediaSelection.selectedMediaOption(in: group)
            Log.playback.info("Audio tracks: \(group.options.map(\.displayName).joined(separator: ", "), privacy: .public)")
            if let language = wantedLanguage, Self.language(of: selectedAudioTrack) != language,
               let match = group.options.first(where: { Self.language(of: $0) == language }) {
                item.select(match, in: group)
                selectedAudioTrack = match
            }
            await loadEmbeddedSubtitles(item, source: source)
        }
    }

    static func language(of option: AVMediaSelectionOption?) -> String? {
        guard let option else { return nil }
        if let code = option.locale?.language.languageCode?.identifier { return code }
        return option.extendedLanguageTag.map { String($0.prefix(2)).lowercased() }
    }

    /// The languages of what's playing: its tracks, else what its source says.
    var currentLanguages: [String] {
        let fromTracks = audioTracks.compactMap { Self.language(of: $0) }
        return fromTracks.isEmpty ? (current?.audioLanguages ?? []) : fromTracks
    }

    /// One stream for each language the playing stream doesn't have, the best of each.
    var otherLanguageStreams: [(language: String, source: StreamSource)] {
        let have = Set(currentLanguages)
        var seen = Set<String>()
        var result: [(String, StreamSource)] = []
        for source in sources where source.id != current?.id && source.isLikelyPlayable && !failedSources.contains(source.id) {
            for language in source.audioLanguages where !have.contains(language) && seen.insert(language).inserted {
                result.append((language, source))
            }
        }
        return result.sorted { AudioLanguages.name($0.0) < AudioLanguages.name($1.0) }
    }

    /// Sources were skipped because the remembered one had streams; asking them finds the
    /// languages they have, while playback carries on.
    var canLookForMore: Bool { !skippedSources.isEmpty && !isLookingForMore }
    private(set) var isLookingForMore = false

    func lookForMoreStreams() {
        guard let finder = app?.sources.finder, let identity, canLookForMore else { return }
        let ids = skippedSources
        isLookingForMore = true
        Log.playback.notice("Looking for more streams in \(ids.count) sources while playing")
        furtherTask = Task {
            for await update in finder.search(identity, only: ids) {
                guard !Task.isCancelled else { return }
                app?.sources.record(update.providerID, update.status)
                statuses[update.providerID] = update.status
                guard !update.sources.isEmpty else { continue }
                sources = rank(sources + update.sources)
                refreshSubtitleOptions()
            }
            isLookingForMore = false
        }
    }

    func selectAudioTrack(_ option: AVMediaSelectionOption) {
        guard let item = player.currentItem, let group = audibleGroup else { return }
        item.select(option, in: group)
        selectedAudioTrack = option
        if let language = Self.language(of: option) { app?.settings.rememberAudio(language, isAnime: isAnime) }
        autoSelectSubtitle()
    }

    /// Another stream in that language, at the same spot; the language is remembered.
    func playLanguage(_ language: String, from source: StreamSource) {
        app?.settings.rememberAudio(language, isAnime: isAnime)
        Log.playback.notice("Switching to \(language, privacy: .public) from \(source.providerID, privacy: .public)")
        choose(source)
    }

    // MARK: Subtitles

    private func loadSubtitleOptions(_ identity: MediaIdentity) {
        let preferred = [Locale.current.language.languageCode?.identifier].compactMap { $0 }
        subtitleTask = Task {
            let found = await OpenSubtitles.search(identity, preferred: preferred)
            guard !Task.isCancelled else { return }
            Log.playback.info("OpenSubtitles: \(found.count) files")
            openSubtitles = found
            refreshSubtitleOptions()
        }
    }

    /// The playing stream's own files first (timed for it), then other sources', then OpenSubtitles.
    private func refreshSubtitleOptions() {
        var seen = Set<URL>()
        func options(_ source: StreamSource) -> [SubtitleOption] {
            source.subtitles.map { subtitle in
                SubtitleOption(id: "\(source.providerID)-\(subtitle.url.absoluteString)", url: subtitle.url,
                               language: Subtitles.languageName(subtitle.language) ?? subtitle.label,
                               languageCode: subtitle.language, origin: source.providerName,
                               headers: source.headers.filter { $0.key != "Range" })
            }
        }
        let own = current.map(options) ?? []
        let others = sources.filter { $0.id != current?.id }.flatMap(options)
        subtitleOptions = (own + others + openSubtitles).filter { seen.insert($0.url).inserted }
        autoSelectSubtitle()
    }

    /// Subtitles come back on in the language last chosen.
    private func autoSelectSubtitle() {
        guard selectedSubtitle == nil, selectedEmbeddedSubtitle == nil, !isLoadingSubtitle, !choseSubtitles,
              phase == .playing, let settings = app?.settings, let language = settings.subtitleLanguage ?? foreignSoundLanguage
        else { return }
        if let inside = embeddedSubtitles.first(where: { Self.language(of: $0) == language && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }) {
            show(inside)
            return
        }
        let matching = subtitleOptions.filter { ($0.languageCode ?? $0.language) == language }
        guard let option = matching.first(where: { $0.isHearingImpaired == settings.prefersSDH }) ?? matching.first else { return }
        load(option)
    }

    /// With subtitles off, they still come on when the sound is in a language the viewer didn't ask for.
    private var foreignSoundLanguage: String? {
        guard let wanted = app?.settings.audioLanguage, let spoken = currentLanguages.first.map({ Self.language(of: selectedAudioTrack) ?? $0 }),
              spoken != "und", spoken != wanted else { return nil }
        return wanted
    }

    private func loadEmbeddedSubtitles(_ item: AVPlayerItem, source: StreamSource) async {
        let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        guard current?.id == source.id, player.currentItem === item else { return }
        legibleGroup = group
        embeddedSubtitles = group?.options ?? []
        autoSelectSubtitle()
    }

    private func show(_ option: AVMediaSelectionOption?) {
        guard let item = player.currentItem, let group = legibleGroup else { return }
        item.select(option, in: group)
        selectedEmbeddedSubtitle = option
    }

    /// Subtitles from inside the file; the system draws them, in Picture in Picture too.
    func selectEmbeddedSubtitle(_ option: AVMediaSelectionOption) {
        selectSubtitle(nil)
        show(option)
        if let language = Self.language(of: option) { app?.settings.subtitleLanguage = language }
    }

    /// The viewer's pick; nil turns subtitles off, and both are remembered for next time.
    func selectSubtitle(_ option: SubtitleOption?) {
        choseSubtitles = true
        show(nil)
        app?.settings.subtitleLanguage = option.map { $0.languageCode ?? $0.language }
        guard let option else {
            subtitleTask?.cancel()
            selectedSubtitle = nil
            cues = []
            cueText = nil
            isLoadingSubtitle = false
            return
        }
        load(option)
    }

    private func load(_ option: SubtitleOption) {
        selectedSubtitle = option
        isLoadingSubtitle = true
        subtitleError = nil
        cues = []
        cueText = nil
        Task {
            do {
                let loaded = try await Subtitles.load(option)
                guard selectedSubtitle?.id == option.id else { return }
                cues = loaded
                Log.playback.info("Subtitles: \(loaded.count) lines from \(option.origin, privacy: .public)")
            } catch {
                guard selectedSubtitle?.id == option.id else { return }
                subtitleError = "These subtitles couldn't be loaded."
                Log.playback.error("Subtitles failed: \(option.url.host() ?? "", privacy: .public)")
            }
            if selectedSubtitle?.id == option.id { isLoadingSubtitle = false }
        }
    }

    private func updateCue(at seconds: Double) {
        guard !cues.isEmpty else { return }
        // The last line starting at or before now, if it hasn't ended.
        var low = 0, high = cues.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].start <= seconds { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        let text = found.flatMap { cues[$0].end > seconds ? cues[$0].text : nil }
        if text != cueText { cueText = text }
    }

    // MARK: Callbacks
    //
    // AVFoundation calls these on its own threads; they're built outside the main actor and hop
    // back to it, so a closure written in a main-actor method is never run elsewhere.

    private nonisolated static func tick(_ model: PlaybackModel) -> @Sendable (CMTime) -> Void {
        { [weak model] _ in
            MainActor.assumeIsolated {
                guard let model, let item = model.player.currentItem else { return }
                model.progressed(seconds: CMTimeGetSeconds(item.currentTime()), duration: CMTimeGetSeconds(item.duration))
            }
        }
    }

    private nonisolated static func statusChanged(_ model: PlaybackModel, source: StreamSource)
        -> @Sendable (AVPlayerItem, NSKeyValueObservedChange<AVPlayerItem.Status>) -> Void {
        { [weak model] item, _ in
            let status = item.status
            Task { @MainActor in
                guard let model, model.current?.id == source.id else { return }
                switch status {
                case .readyToPlay:
                    model.stallTask?.cancel()
                    if model.audioTracks.isEmpty, let item = model.player.currentItem { model.loadAudioTracks(item, source: source) }
                    if let seek = model.pendingSeek {
                        model.pendingSeek = nil
                        await model.player.seek(to: CMTime(seconds: seek, preferredTimescale: 600))
                    }
                    model.phase = .playing
                    model.player.play()
                    model.autoSelectSubtitle()
                case .failed:
                    model.sourceFailed(source)
                default:
                    break
                }
            }
        }
    }

    private nonisolated static func subtitleTick(_ model: PlaybackModel) -> @Sendable (CMTime) -> Void {
        { [weak model] time in
            MainActor.assumeIsolated { model?.updateCue(at: CMTimeGetSeconds(time)) }
        }
    }

    private nonisolated static func controlChanged(_ model: PlaybackModel)
        -> @Sendable (AVPlayer, NSKeyValueObservedChange<AVPlayer.TimeControlStatus>) -> Void {
        { [weak model] player, _ in
            let status = player.timeControlStatus
            let reason = player.reasonForWaitingToPlay
            Task { @MainActor in model?.controlStatusChanged(status, reason: reason) }
        }
    }

    private nonisolated static func errorLogged(_ model: PlaybackModel, source: StreamSource) -> @Sendable (Notification) -> Void {
        { [weak model] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { model?.errorLogged(item, source: source) }
        }
    }

    private nonisolated static func ended(_ model: PlaybackModel) -> @Sendable (Notification) -> Void {
        { [weak model] _ in
            MainActor.assumeIsolated { model?.itemEnded() }
        }
    }

    private nonisolated static func failedMidway(_ model: PlaybackModel, source: StreamSource) -> @Sendable (Notification) -> Void {
        { [weak model] _ in
            MainActor.assumeIsolated { model?.dropped(source) }
        }
    }
}
