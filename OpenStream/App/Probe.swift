#if DEBUG
import AppKit
import AVFoundation
import Foundation
import OpenStreamCore

/// Debug builds only: checks the parts that can't be seen from a terminal, then quits.
///
///     OPENSTREAM_PROBE=movie:27205 Debug/OpenStream.app/Contents/MacOS/OpenStream
///     OPENSTREAM_PROBE=tv:1396:1:1 …
///
/// Searches every enabled source for the title, prints what each found, then opens the best
/// streams with AVPlayer and reports whether they reach `readyToPlay` and advance.
enum Probe {
    static func runIfAsked() {
        guard let spec = ProcessInfo.processInfo.environment["OPENSTREAM_PROBE"] else { return }
        Task { @MainActor in
            await run(spec)
            exit(0)
        }
    }

    /// `OPENSTREAM_OPEN=movie:27205` opens a title's page, and `OPENSTREAM_OPEN=play:movie:27205`
    /// plays it, to look at a screen without clicking through to it.
    static func openIfAsked(_ app: AppModel) async {
        guard let spec = ProcessInfo.processInfo.environment["OPENSTREAM_OPEN"] else { return }
        if let place = (SidebarItem.browse + SidebarItem.library).first(where: { $0.name.lowercased() == spec }) { return app.select(place) }
        var parts = spec.split(separator: ":").map(String.init)
        let plays = parts.first == "play"
        if plays { parts.removeFirst() }
        guard parts.count == 2, let kind = MediaKind(rawValue: parts[0]), let id = Int(parts[1]),
              let details = try? await app.tmdb.details(TitleRef(kind: kind, id: id)) else { return }
        // A page's dark look, without changing the viewer's own setting.
        if ProcessInfo.processInfo.environment["OPENSTREAM_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if plays { app.playback.player.isMuted = true; app.playback.play(details.summary, details: details) } else { app.open(.title(details.summary)) }
    }

    private static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    @MainActor
    private static func run(_ spec: String) async {
        if spec.hasPrefix("sniff "), let page = URL(string: String(spec.dropFirst(6))) {
            let found = await WebPlayerSniffer().streams(at: page, timeout: .seconds(25))
            log("probe: sniffed \(found.count): \(found.map(\.url.absoluteString))")
            return
        }
        let parts = spec.split(separator: ":").map(String.init)
        guard parts.count >= 2, let kind = MediaKind(rawValue: parts[0]), let id = Int(parts[1]) else {
            log("probe: bad spec \(spec)")
            return
        }
        let tmdb = TMDB(apiKey: Secrets.tmdbKey, cacheDirectory: nil)
        let ref = TitleRef(kind: kind, id: id)
        guard let details = try? await tmdb.details(ref) else {
            log("probe: TMDB details failed (key set: \(!Secrets.tmdbKey.isEmpty))")
            return
        }
        log("probe: \(details.summary.name) imdb=\(details.imdbID ?? "-") logo=\(details.logoPath != nil)")
        let season = parts.count > 2 ? Int(parts[2]) ?? 1 : 1
        let episode = parts.count > 3 ? Int(parts[3]) ?? 1 : 1
        // The air date is how IMDb's and AniList's numbering are matched to TMDB's.
        var airDate: String?
        if kind == .tv, let list = try? await tmdb.season(id, number: season) {
            airDate = list.episodes.first { $0.number == episode }?.airDate
        }
        let identity = MediaIdentity(ref: ref, imdbID: details.imdbID, title: details.summary.name,
                                     originalTitle: details.originalName, year: details.summary.year,
                                     season: season, episode: episode, airDate: airDate)
        let store = SourcesStore(folder: FileManager.default.temporaryDirectory.appending(path: "openstream-probe"))
        let only = ProcessInfo.processInfo.environment["OPENSTREAM_PROBE_SOURCES"].map { Set($0.split(separator: ",").map(String.init)) }
        // Every supported source, on or off, unless a list is given.
        let providers = store.catalog.extensions.filter(\.isSupported)
            .compactMap { $0.provider(sniffer: WebPlayerSniffer()) }
            .filter { only?.contains($0.id) ?? true }
        let finder = StreamFinder(providers: providers)
        log("probe: asking \(providers.count) sources")
        let started = Date.now
        var all: [StreamSource] = []
        for await update in finder.search(identity) {
            let elapsed = Date.now.timeIntervalSince(started).formatted(.number.precision(.fractionLength(1)))
            switch update.status {
            case .searching, .waiting: continue
            default: break
            }
            log("probe: [\(elapsed)s] \(update.providerID): \(update.status)")
            for source in update.sources.prefix(3) {
                log("probe:     \(source.quality.label) \(source.container) \(source.name.prefix(50)) \(source.url.host() ?? "")")
            }
            all += update.sources
        }
        let ranked = StreamFinder.rank(all, order: store.rankingOrder).filter(\.isLikelyPlayable)
        log("probe: \(all.count) streams, \(ranked.count) likely playable")
        for source in ranked.prefix(4) {
            let result = await tryPlaying(source)
            log("probe: play \(source.providerID) \(source.quality.label) \(source.container) -> \(result)")
        }
    }

    @MainActor
    private static func tryPlaying(_ source: StreamSource) async -> String {
        let asset: AVURLAsset
        do { asset = try await StreamAssets.asset(for: source) } catch { return "couldn't open: \(error)" }
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            if item.status == .failed {
                return "failed: \(item.error?.localizedDescription ?? "?") \((item.error as NSError?)?.underlyingErrors.first?.localizedDescription ?? "")"
            }
            let seconds = CMTimeGetSeconds(item.currentTime())
            if item.status == .readyToPlay, seconds > 1.5 {
                let size = item.presentationSize
                // Seek halfway and see that it gets there and plays on.
                let duration = CMTimeGetSeconds(item.duration)
                var seekResult = "no seek"
                if duration.isFinite, duration > 120 {
                    let target = duration / 2
                    let started = Date.now
                    _ = await player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
                    seekResult = "seek stuck"
                    for _ in 0..<40 {
                        try? await Task.sleep(for: .milliseconds(500))
                        let now = CMTimeGetSeconds(item.currentTime())
                        if item.status == .failed { seekResult = "seek failed: \(item.error?.localizedDescription ?? "")"; break }
                        if now > target + 1 {
                            seekResult = "seek ok in \(Date.now.timeIntervalSince(started).formatted(.number.precision(.fractionLength(1))))s"
                            break
                        }
                    }
                    let errors = item.errorLog()?.events.compactMap { $0.errorComment } ?? []
                    if !errors.isEmpty { seekResult += " (errors: \(Set(errors).joined(separator: "; ").prefix(120)))" }
                }
                player.pause()
                let audio = (try? await asset.loadMediaSelectionGroup(for: .audible))?.options.map(\.displayName) ?? []
                return "playing (t=\(Int(seconds))s, \(Int(size.width))x\(Int(size.height)), duration \(Int(CMTimeGetSeconds(item.duration)))s, audio \(audio), languages \(source.audioLanguages)), \(seekResult)"
            }
        }
        player.pause()
        return "no progress in 20s (status \(item.status.rawValue))"
    }
}
#endif
