import Foundation

/// Asks each file link for its first bytes before it's offered. Add-ons keep answers for days, so
/// many of their links lead to a web page or have expired; found out here, a dead link costs
/// nobody a wait after pressing Play. HLS and DASH aren't asked: they fail quickly by themselves.
actor LinkCheck {
    static let shared = LinkCheck()

    private var dead: [URL: Date] = [:]
    private static let remembered: TimeInterval = 600
    private static let atOnce = 4

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 7
        configuration.timeoutIntervalForResource = 7
        return URLSession(configuration: configuration)
    }()

    /// The sources whose links answer with a file, in the order given.
    func alive(_ sources: [StreamSource]) async -> [StreamSource] {
        dead = dead.filter { Date.now.timeIntervalSince($0.value) < Self.remembered }
        let known = Set(dead.keys)
        let session = session
        var results: [Int: Answer] = [:]
        await withTaskGroup(of: (Int, Answer).self) { group in
            var waiting = Array(sources.enumerated())[...]
            func askNext() {
                guard let (index, source) = waiting.popFirst() else { return }
                group.addTask { (index, known.contains(source.url) ? .dead : await Self.ask(source, session)) }
            }
            for _ in 0..<Self.atOnce { askNext() }
            for await (index, answer) in group {
                results[index] = answer
                askNext()
            }
        }
        for (index, answer) in results where answer == .dead { dead[sources[index].url] = .now }
        return sources.enumerated().filter { results[$0.offset] == .alive }.map(\.element)
    }

    /// A link that's merely slow isn't offered now, but may be asked again.
    enum Answer: Equatable { case alive, dead, slow }

    private static let transientErrors: Set<URLError.Code> = [
        .timedOut, .cancelled, .notConnectedToInternet, .networkConnectionLost,
        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
        .internationalRoamingOff, .resourceUnavailable,
    ]

    /// Transient network or DNS failures shouldn't blacklist a link for ten minutes.
    static func classify(_ error: any Error) -> Answer {
        if let urlError = error as? URLError {
            return transientErrors.contains(urlError.code) ? .slow : .dead
        }
        return .slow
    }

    private static func ask(_ source: StreamSource, _ session: URLSession) async -> Answer {
        if source.isHLS || source.isDASH { return .alive }
        var request = URLRequest(url: source.url)
        for (name, value) in source.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        do {
            // Only the answer's head is read: a host that ignores the range would send the whole film.
            let (bytes, response) = try await session.bytes(for: request)
            bytes.task.cancel()
            guard let http = response as? HTTPURLResponse else { return .dead }
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let isPage = type.hasPrefix("text/") || type.contains("json") || type.contains("xml")
            return (200..<300).contains(http.statusCode) && !isPage ? .alive : .dead
        } catch {
            return classify(error)
        }
    }
}
