import Foundation
import VideoToolbox

/// How one source is getting on with a search.
public enum SourceStatus: Hashable, Sendable {
    case waiting
    case searching
    case found(Int)
    case nothing
    case failed(String)
    /// A fallback source that wasn't asked because the others found streams.
    case skipped

    public var isDone: Bool {
        switch self {
        case .waiting, .searching: false
        default: true
        }
    }
}

public struct SearchUpdate: Sendable {
    public var providerID: String
    public var status: SourceStatus
    public var sources: [StreamSource]
}

/// Asks every enabled source at once and reports each as it answers, so the player can start
/// on the first good stream while slower sources are still looking.
///
/// Fallback sources (web players, which load whole pages) wait until the direct ones have
/// found nothing, or nothing after eight seconds. Each source gets 25 seconds.
public final class StreamFinder: Sendable {
    public let providers: [any StreamProvider]
    private let cache = ResolvedStreamCache()

    public init(providers: [any StreamProvider]) {
        self.providers = providers
    }

    static let perSourceLimit: Duration = .seconds(25)
    /// Web players load whole pages a few at a time, so their limit covers waiting their turn.
    static let fallbackLimit: Duration = .seconds(60)
    static let fallbackDelay: Duration = .seconds(8)

    /// The last complete search for this episode, if it found something in the last ten minutes.
    /// Links from sources expire, which is why the window is short and memory only.
    public func cached(_ identity: MediaIdentity) async -> [StreamSource]? {
        await cache.sources(for: cacheKey(identity))
    }

    public func forget(_ identity: MediaIdentity) async {
        await cache.remove(cacheKey(identity))
    }

    /// Every source, the fallbacks only when needed. With `only`, just those sources, all at once:
    /// asked when every stream found so far has failed to play.
    /// `holdingFallback` never starts the web players: for a search begun before Play, which
    /// mustn't load pages for a title that's only being read about.
    /// `skipping` leaves out sources that are resting after failing again and again.
    public func search(_ identity: MediaIdentity, only: Set<String>? = nil, skipping: Set<String> = [],
                       holdingFallback: Bool = false) -> AsyncStream<SearchUpdate> {
        let providers = (only.map { ids in self.providers.filter { ids.contains($0.id) }.map { $0.asking() } } ?? self.providers)
            .filter { !skipping.contains($0.id) }
        let cache = self.cache
        let key = only == nil ? cacheKey(identity) : cacheKey(identity) + "|more"
        return AsyncStream { continuation in
            let task = Task {
                let direct = providers.filter { !$0.isFallback }
                let fallback = providers.filter(\.isFallback)
                for provider in providers {
                    continuation.yield(SearchUpdate(providerID: provider.id, status: provider.isFallback ? .waiting : .searching, sources: []))
                }
                var all: [StreamSource] = []
                var finishedAll = true
                await withTaskGroup(of: SearchUpdate?.self) { group in
                    for provider in direct {
                        group.addTask { await Self.run(provider, identity) }
                    }
                    let fallbackTimer = !fallback.isEmpty && !holdingFallback
                    if fallbackTimer {
                        group.addTask {
                            try? await Task.sleep(for: Self.fallbackDelay)
                            return nil
                        }
                    }
                    var directLeft = direct.count
                    var startedFallback = fallback.isEmpty
                    func startFallback() {
                        guard !startedFallback, !holdingFallback else { return }
                        startedFallback = true
                        for provider in fallback {
                            continuation.yield(SearchUpdate(providerID: provider.id, status: .searching, sources: []))
                            group.addTask { await Self.run(provider, identity) }
                        }
                    }
                    if direct.isEmpty { startFallback() }
                    for await update in group {
                        guard let update else {
                            if all.isEmpty { startFallback() }
                            continue
                        }
                        if Task.isCancelled { finishedAll = false; break }
                        all += update.sources
                        continuation.yield(update)
                        if direct.contains(where: { $0.id == update.providerID }) {
                            directLeft -= 1
                            if directLeft == 0, all.isEmpty { startFallback() }
                        }
                    }
                    if !startedFallback {
                        for provider in fallback {
                            continuation.yield(SearchUpdate(providerID: provider.id, status: .skipped, sources: []))
                        }
                    }
                }
                if finishedAll, !Task.isCancelled, !all.isEmpty { await cache.store(all, for: key) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(_ provider: any StreamProvider, _ identity: MediaIdentity) async -> SearchUpdate {
        let result = await withTaskGroup(of: Result<[StreamSource], any Error>?.self) { group in
            group.addTask {
                do { return .success(await LinkCheck.shared.alive(try await provider.resolve(identity))) } catch { return .failure(error) }
            }
            group.addTask {
                try? await Task.sleep(for: provider.isFallback || provider is Asked ? fallbackLimit : perSourceLimit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .failure(ProviderError.timedOut)
        }
        switch result {
        case .success(let sources):
            return SearchUpdate(providerID: provider.id, status: sources.isEmpty ? .nothing : .found(sources.count),
                                sources: sources)
        case .failure(let error):
            let message = (error as? LocalizedError)?.errorDescription ?? (error as? URLError).map { _ in "Couldn't connect" } ?? "Failed"
            return SearchUpdate(providerID: provider.id, status: .failed(message), sources: [])
        }
    }

    private func cacheKey(_ identity: MediaIdentity) -> String {
        identity.key + "|" + providers.map(\.id).joined(separator: ",")
    }

    /// The source asked first when the viewer has no better one for a title, as on Windows.
    /// HdHub's files hold every language in one file, so the sound is switched without loading
    /// anything; for anime, Anikoto starts sooner and has the original and the dub.
    public static func firstSource(isAnime: Bool) -> String { isAnime ? "anikoto" : "hdhub" }

    /// Best first, in Windows' order: what fits the quality cap; not in a wrong language; from the
    /// `first` source; in the wanted language; then the taller picture. Two things come from
    /// here: formats AVFoundation can't open go last, and a Mac that must decode HEVC on its
    /// processor gets H.264 first. Streams over the cap are a last resort, shortest first.
    public static func rank(_ sources: [StreamSource], order: [String], maxQuality: StreamQuality? = nil, language: String? = nil,
                            first: String? = nil, decodesHEVC: Bool = StreamFinder.decodesHEVC) -> [StreamSource] {
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        /// A stream that doesn't say is most often adaptive and around 720p.
        func height(_ source: StreamSource) -> Int { (source.quality == .unknown ? .q720 : source.quality).rawValue }
        func key(_ source: StreamSource) -> [Int] {
            let fits = maxQuality.map { source.quality == .unknown || source.quality <= $0 } ?? true
            let spoken = language == nil || source.audioLanguages.isEmpty ? 1 : source.audioLanguages.contains(language!) ? 2 : 0
            return [source.isLikelyPlayable ? 1 : 0, fits ? 1 : 0, spoken > 0 ? 1 : 0, source.providerID == first ? 1 : 0, spoken,
                    decodesHEVC || !source.isHEVC ? 1 : 0, fits ? height(source) : -height(source), source.playabilityRank,
                    -(position[source.providerID] ?? .max / 2)]
        }
        return sources.enumerated().map { (key($1), $0, $1) }.sorted { a, b in
            for (x, y) in zip(a.0, b.0) where x != y { return x > y }
            return a.1 < b.1
        }.map(\.2)
    }

    /// Whether this device decodes HEVC in hardware; without it, 1080p can stutter.
    public static let decodesHEVC = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
}

/// A provider asked directly, not held back as a fallback.
private struct Asked: StreamProvider {
    let base: any StreamProvider
    var id: String { base.id }
    var name: String { base.name }
    var isFallback: Bool { false }
    func resolve(_ identity: MediaIdentity) async throws -> [StreamSource] { try await base.resolve(identity) }
}

extension StreamProvider {
    func asking() -> any StreamProvider { Asked(base: self) }
}

actor ResolvedStreamCache {
    private var entries: [String: (sources: [StreamSource], at: Date)] = [:]
    private let lifetime: TimeInterval = 600

    func sources(for key: String) -> [StreamSource]? {
        guard let entry = entries[key] else { return nil }
        guard Date.now.timeIntervalSince(entry.at) < lifetime else {
            entries[key] = nil
            return nil
        }
        return entry.sources
    }

    func store(_ sources: [StreamSource], for key: String) {
        entries = entries.filter { Date.now.timeIntervalSince($0.value.at) < lifetime }
        entries[key] = (sources, .now)
    }

    func remove(_ key: String) {
        entries[key] = nil
    }
}
