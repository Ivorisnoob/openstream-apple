import Foundation
import Network

/// Hands a `MatroskaStream` to AVPlayer over HTTP on this device only.
///
/// AVFoundation fetches HLS media parts itself and won't take them from a resource loader, so they
/// need a real address. The listener is bound to the loopback interface, and every stream lives
/// under a random path that other apps can't guess.
public final class MatroskaServer: @unchecked Sendable {
    public static let shared = MatroskaServer()

    private let queue = DispatchQueue(label: "openstream.matroska")
    private let lock = NSLock()
    private var listener: NWListener?
    private var streams: [String: MatroskaStream] = [:]
    private var order: [String] = []

    /// The address of the stream's master playlist.
    public func serve(_ stream: MatroskaStream) async throws -> URL {
        let port = try await start()
        let key = UUID().uuidString.lowercased()
        lock.withLock {
            streams[key] = stream
            order.append(key)
            // The one playing, and one more while a switch is under way.
            while order.count > 2 { streams[order.removeFirst()] = nil }
        }
        return URL(string: "http://127.0.0.1:\(port)/\(key)/master.m3u8")!
    }

    private func start() async throws -> UInt16 {
        // iOS takes sockets away from a suspended app, so an old listener is checked, not trusted.
        if let listener = lock.withLock({ listener }), listener.state == .ready, let port = listener.port { return port.rawValue }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        let fresh = try NWListener(using: parameters)
        fresh.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            fresh.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.first() { continuation.resume(returning: fresh.port?.rawValue ?? 0) }
                case .failed(let error): if once.first() { continuation.resume(throwing: error) }
                case .cancelled: if once.first() { continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            fresh.start(queue: queue)
        }
        lock.withLock {
            listener?.cancel()
            listener = fresh
        }
        return port
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var isDone = false
        func first() -> Bool { lock.withLock { defer { isDone = true }; return !isDone } }
    }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak connection] state in
            if case .failed = state { connection?.cancel() }
        }
        connection.start(queue: queue)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ held: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, isOver, error in
            guard let self, error == nil else { connection.cancel(); return }
            let all = held + (data ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
                let rest = Data(all[end.upperBound...])
                Task {
                    guard await self.reply(connection, head) else { return }
                    self.receive(connection, rest)
                }
            } else if isOver || all.count > 65536 {
                connection.cancel()
            } else {
                receive(connection, all)
            }
        }
    }

    /// Returns whether the connection is still open for another request.
    private func reply(_ connection: NWConnection, _ head: String) async -> Bool {
        let lines = head.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count >= 2, request[0] == "GET" || request[0] == "HEAD" else {
            await send(connection, "405 Method Not Allowed", nil, "", isHead: false)
            return true
        }
        let isHead = request[0] == "HEAD"
        let path = request[1].split(separator: "?")[0].split(separator: "/").map(String.init)
        guard let key = path.first, let stream = lock.withLock({ streams[key] }) else {
            await send(connection, "404 Not Found", nil, "", isHead: isHead)
            return true
        }
        // A media part has to come from the film's own server first. AVPlayer gives up on an address
        // that says nothing for a few seconds, so the answer is begun at once, its length to follow.
        if !isHead, let name = path.last, name.hasSuffix(".m4s") || name.hasSuffix(".vtt") {
            let type = name.hasSuffix(".vtt") ? "text/vtt" : path.count > 1 && path[1].hasPrefix("a") ? "audio/mp4" : "video/mp4"
            await write(connection, Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nCache-Control: no-store\r\nTransfer-Encoding: chunked\r\n\r\n".utf8))
            // On a slow host even a begun answer runs into that limit, so an empty box (or a
            // subtitle comment), which players skip, goes out every two seconds.
            let isText = name.hasSuffix(".vtt")
            if isText {
                // Close the WebVTT header block before any NOTE keepalive comment is sent.
                await write(connection, chunk(Data("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n".utf8)))
            }
            let keepAlive = isText ? chunk(Data("NOTE\n\n".utf8)) : chunk(Data([0, 0, 0, 8] + Array("free".utf8)))
            let waiting = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { break }
                    await write(connection, keepAlive)
                }
            }
            let found = try? await stream.answer(Array(path.dropFirst()))
            waiting.cancel()
            await waiting.value
            guard let answer = found else {
                // Cut off, which AVPlayer takes as a dropped connection and asks again.
                connection.cancel()
                return false
            }
            await write(connection, Self.chunkedBody(answer.data))
            return true
        }
        do {
            guard let answer = try await stream.answer(Array(path.dropFirst())) else {
                await send(connection, "404 Not Found", nil, "", isHead: isHead)
                return true
            }
            if let header = lines.first(where: { $0.lowercased().hasPrefix("range:") }),
               header.contains(/bytes=\d+-\d*/) {
                guard let span = Self.parseRange(header, total: answer.data.count) else {
                    await send(connection, "416 Range Not Satisfiable", nil, "Content-Range: bytes */\(answer.data.count)\r\n", isHead: isHead)
                    return true
                }
                let extra = "Content-Range: bytes \(span.lowerBound)-\(span.upperBound - 1)/\(answer.data.count)\r\n"
                await send(connection, "206 Partial Content", Answer(answer.data.subdata(in: span), answer.type), extra, isHead: isHead)
                return true
            }
            await send(connection, "200 OK", Answer(answer.data, answer.type), "", isHead: isHead)
        } catch {
            // 503 has AVPlayer ask again; by then the connection may be back.
            await send(connection, "503 Service Unavailable", nil, "", isHead: isHead)
        }
        return true
    }

    static func parseRange(_ header: String, total: Int) -> Range<Int>? {
        guard total > 0, let match = header.firstMatch(of: /bytes=(\d+)-(\d*)/),
              let from = Int(match.1), from < total
        else { return nil }
        let to = min(Int(match.2) ?? total - 1, total - 1)
        guard from <= to else { return nil }
        return from..<(to + 1)
    }

    static func chunkedBody(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data("0\r\n\r\n".utf8) }
        var out = Data((String(data.count, radix: 16) + "\r\n").utf8)
        out.append(data)
        out.append(Data("\r\n0\r\n\r\n".utf8))
        return out
    }

    private struct Answer {
        var data: Data
        var type: String
        init(_ data: Data, _ type: String) { self.data = data; self.type = type }
    }

    private func send(_ connection: NWConnection, _ status: String, _ answer: Answer?, _ extra: String, isHead: Bool) async {
        var out = Data(("HTTP/1.1 \(status)\r\nContent-Length: \(answer?.data.count ?? 0)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\n"
            + (answer.map { "Content-Type: \($0.type)\r\n" } ?? "") + extra + "\r\n").utf8)
        if !isHead, let answer { out.append(answer.data) }
        await write(connection, out)
    }

    private func chunk(_ data: Data) -> Data {
        var out = Data((String(data.count, radix: 16) + "\r\n").utf8)
        out.append(data)
        out.append(Data("\r\n".utf8))
        return out
    }

    private func write(_ connection: NWConnection, _ out: Data) async {
        await withCheckedContinuation { continuation in
            connection.send(content: out, completion: .contentProcessed { _ in continuation.resume() })
        }
    }
}
