import Foundation

public enum MatroskaError: LocalizedError, Sendable {
    /// Some other kind of file; it should be opened the ordinary way.
    case notMatroska
    /// The server only sends whole files, so nothing past the start can be reached.
    case noRanges
    case damaged
    /// A codec Apple's decoders don't have.
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notMatroska: "Not a Matroska file"
        case .noRanges: "The server can't send part of the file"
        case .damaged: "The file couldn't be read"
        case .unsupported(let what): "\(what) can't be played here"
        }
    }
}

/// Reads parts of a file on a web server, trying again after a dropped connection.
struct RemoteBytes: Sendable {
    /// Where the link leads in the end: add-ons hand out redirects, and following one again for
    /// every part costs a second or more each time.
    var url: URL
    let headers: [String: String]

    struct Part: Sendable {
        var data: Data
        var total: Int
        var url: URL
    }

    func read(_ range: Range<Int>) async throws -> Part {
        var lastError: any Error = MatroskaError.damaged
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(400 * attempt)) }
            do {
                return try await once(range)
            } catch let error as MatroskaError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }

    private func once(_ range: Range<Int>) async throws -> Part {
        var request = URLRequest(url: url, timeoutInterval: 20)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        // Streamed, so a server that ignores the range is left before it sends a whole film.
        let (bytes, response) = try await SourceHTTP.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 200 {
            bytes.task.cancel()
            throw MatroskaError.noRanges
        }
        guard http.statusCode == 206 else {
            bytes.task.cancel()
            throw ProviderError.http(http.statusCode)
        }
        guard let span = http.value(forHTTPHeaderField: "Content-Range"),
              let match = span.firstMatch(of: /bytes (\d+)-\d+\/(\d+)/),
              Int(match.1) == range.lowerBound, let total = Int(match.2)
        else {
            bytes.task.cancel()
            throw MatroskaError.noRanges
        }
        var data = Data()
        data.reserveCapacity(range.count)
        for try await byte in bytes { data.append(byte) }
        guard data.count == min(range.upperBound, total) - range.lowerBound else { throw URLError(.networkConnectionLost) }
        return Part(data: data, total: total, url: http.url ?? url)
    }

    /// For servers already known to answer ranges: one request instead of two.
    func readKnown(_ range: Range<Int>, total: Int) async throws -> Data {
        let range = range.lowerBound..<min(range.upperBound, total)
        guard !range.isEmpty else { throw MatroskaError.damaged }
        var request = URLRequest(url: url, timeoutInterval: 20)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        var lastError: any Error = MatroskaError.damaged
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500 * attempt)) }
            do {
                let (data, response) = try await SourceHTTP.session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 206 else { throw ProviderError.http(status) }
                guard data.count == range.count else { throw URLError(.networkConnectionLost) }
                return data
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }
}

/// Walks EBML, the format under Matroska: every element is an id, a size and a body.
struct EBMLReader {
    let bytes: [UInt8]
    var position: Int
    let end: Int

    init(_ bytes: [UInt8], from: Int = 0, to: Int? = nil) {
        self.bytes = bytes
        position = from
        end = min(to ?? bytes.count, bytes.count)
    }

    struct Element {
        var id: UInt32
        /// Where the element itself starts.
        var start: Int
        var body: Range<Int>
        /// The size wasn't written (live recordings); the body runs to its parent's end.
        var isUnknownSize: Bool
        /// The body goes past the bytes at hand.
        var isCut: Bool
    }

    static func number(_ bytes: [UInt8], at position: Int, end: Int, keepMarker: Bool) -> (value: UInt64, length: Int)? {
        guard position < end else { return nil }
        let first = bytes[position]
        guard first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard position + length <= end else { return nil }
        var value = UInt64(keepMarker ? first : first & UInt8(truncatingIfNeeded: 0xFF >> length))
        for offset in 1..<max(length, 1) where offset < length { value = value << 8 | UInt64(bytes[position + offset]) }
        return (value, length)
    }

    mutating func next() -> Element? {
        guard let id = Self.number(bytes, at: position, end: end, keepMarker: true), id.length <= 4,
              let size = Self.number(bytes, at: position + id.length, end: end, keepMarker: false)
        else { return nil }
        let start = position
        let body = position + id.length + size.length
        let unknown = size.value == (UInt64(1) << (7 * UInt64(size.length))) - 1
        let wanted = unknown ? end : body + Int(clamping: min(size.value, UInt64(Int.max / 4)))
        position = min(wanted, end)
        return Element(id: UInt32(id.value), start: start, body: body..<max(body, min(wanted, end)),
                       isUnknownSize: unknown, isCut: wanted > end)
    }

    func inside(_ element: Element) -> EBMLReader { EBMLReader(bytes, from: element.body.lowerBound, to: element.body.upperBound) }

    func unsigned(_ element: Element) -> Int {
        Int(clamping: bytes[element.body].prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    }

    func float(_ element: Element) -> Double {
        let raw = bytes[element.body].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return switch element.body.count {
        case 4: Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw)))
        case 8: Double(bitPattern: raw)
        default: 0
        }
    }

    func text(_ element: Element) -> String {
        String(decoding: bytes[element.body].prefix { $0 != 0 }, as: UTF8.self)
    }
}

struct MatroskaTrack: Sendable {
    enum Kind: Int, Sendable { case video = 1, audio = 2, subtitle = 17 }

    var number = 0
    var kind: Kind?
    var codec = ""
    var codecPrivate: [UInt8] = []
    var language = "eng"  // What the format says a silent file means.
    var name = ""
    var isDefault = true
    var isForced = false
    var isHearingImpaired = false
    var frameDuration: Double?
    var width = 0, height = 0
    var displayWidth = 0, displayHeight = 0
    var transfer: Int?
    var primaries: Int?
    var matrix: Int?
    var fullRange = false
    var rate: Double = 48000
    var channels = 2
    /// Dolby Vision's configuration record, when the picture has one.
    var dolbyVision: [UInt8]?
    /// Bytes the muxer cut from the front of every frame to save space.
    var strippedHeader: [UInt8] = []
    var isDeflated = false
    var isEncrypted = false
}

/// What the start and the index of a file say: its tracks, and where each keyframe is.
struct MatroskaIndex: Sendable {
    struct Cue: Sendable {
        var time: Double
        /// The cluster's place in the file.
        var cluster: Int
        /// The keyframe's place inside the cluster's body.
        var offset: Int
    }

    var tracks: [MatroskaTrack] = []
    var cues: [Cue] = []
    var duration: Double = 0
    /// Seconds per timestamp unit.
    var unit = 0.001
    var fileSize = 0
    /// Where the clusters end: the index, or the end of the file.
    var mediaEnd = 0

    static func load(_ remote: inout RemoteBytes) async throws -> MatroskaIndex {
        var part = try await remote.read(0..<262_144)
        var bytes = [UInt8](part.data)
        guard bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) else { throw MatroskaError.notMatroska }
        remote.url = part.url
        var index = MatroskaIndex()
        index.fileSize = part.total
        var found = try index.readStart(bytes)
        // Attached fonts and pictures can push the tracks further in than usual.
        if index.tracks.isEmpty, let tracks = found.tracksAt {
            let data = try await element(at: tracks, remote: remote, total: part.total)
            index.readTracks(EBMLReader(data))
        } else if index.tracks.isEmpty {
            part = try await remote.read(0..<4_194_304)
            bytes = [UInt8](part.data)
            found = try index.readStart(bytes)
        }
        guard !index.tracks.isEmpty else { throw MatroskaError.damaged }
        guard let cues = found.cuesAt else { throw MatroskaError.unsupported("A file without an index") }
        let video = index.tracks.first { $0.kind == .video }?.number
        let data = try await element(at: cues, remote: remote, total: part.total)
        index.readCues(EBMLReader(data), segment: found.segment, video: video)
        guard index.cues.count > 1, index.duration > 0 else { throw MatroskaError.damaged }
        index.mediaEnd = cues > index.cues.last!.cluster ? cues : part.total
        return index
    }

    /// One whole element, fetched in one or two requests.
    private static func element(at position: Int, remote: RemoteBytes, total: Int) async throws -> [UInt8] {
        let first = [UInt8](try await remote.readKnown(position..<position + 131_072, total: total))
        guard let id = EBMLReader.number(first, at: 0, end: first.count, keepMarker: true),
              let size = EBMLReader.number(first, at: id.length, end: first.count, keepMarker: false),
              size.value < 64_000_000
        else { throw MatroskaError.damaged }
        let whole = id.length + size.length + Int(size.value)
        if whole <= first.count { return Array(first[..<whole]) }
        let rest = try await remote.readKnown(position + first.count..<position + whole, total: total)
        return first + rest
    }

    private struct Start {
        var segment = 0
        var cuesAt: Int?
        var tracksAt: Int?
    }

    private mutating func readStart(_ bytes: [UInt8]) throws -> Start {
        var top = EBMLReader(bytes)
        var start = Start()
        while let element = top.next() {
            guard element.id == 0x1853_8067 else { continue }
            start.segment = element.body.lowerBound
            var segment = EBMLReader(bytes, from: element.body.lowerBound)
            while let child = segment.next() {
                switch child.id {
                case 0x114D_9B74: readSeek(segment.inside(child), &start)
                case 0x1549_A966: readInfo(segment.inside(child))
                case 0x1654_AE6B where !child.isCut:
                    readTracks(EBMLReader(bytes, from: child.start, to: child.body.upperBound))
                case 0x1C53_BB6B: start.cuesAt = child.start
                case 0x1F43_B675: return start
                default: break
                }
            }
            return start
        }
        throw MatroskaError.damaged
    }

    private func readSeek(_ reader: EBMLReader, _ start: inout Start) {
        var reader = reader
        while let seek = reader.next() {
            guard seek.id == 0x4DBB else { continue }
            var inner = reader.inside(seek)
            var id = 0, position = 0
            while let item = inner.next() {
                if item.id == 0x53AB { id = inner.unsigned(item) }
                if item.id == 0x53AC { position = inner.unsigned(item) }
            }
            if id == 0x1C53_BB6B { start.cuesAt = start.segment + position }
            if id == 0x1654_AE6B { start.tracksAt = start.segment + position }
        }
    }

    private mutating func readInfo(_ reader: EBMLReader) {
        var reader = reader
        var length = 0.0
        while let item = reader.next() {
            if item.id == 0x2AD7B1 { unit = Double(reader.unsigned(item)) / 1e9 }
            if item.id == 0x4489 { length = reader.float(item) }
        }
        duration = length * unit
    }

    /// `reader` stands at the Tracks element itself.
    private mutating func readTracks(_ reader: EBMLReader) {
        var outer = reader
        guard let element = outer.next() else { return }
        var list = outer.inside(element)
        while let entry = list.next() {
            guard entry.id == 0xAE else { continue }
            var track = MatroskaTrack()
            var regional: String?
            var item = list.inside(entry)
            while let field = item.next() {
                switch field.id {
                case 0xD7: track.number = item.unsigned(field)
                case 0x83: track.kind = MatroskaTrack.Kind(rawValue: item.unsigned(field))
                case 0x86: track.codec = item.text(field)
                case 0x63A2: track.codecPrivate = Array(item.bytes[field.body])
                case 0x22B59C: track.language = item.text(field)
                case 0x22B59D: regional = item.text(field)
                case 0x536E: track.name = item.text(field)
                case 0x88: track.isDefault = item.unsigned(field) == 1
                case 0x55AA: track.isForced = item.unsigned(field) == 1
                case 0x55AB: track.isHearingImpaired = item.unsigned(field) == 1
                case 0x23E383: track.frameDuration = Double(item.unsigned(field)) / 1e9
                case 0xE0: Self.readVideo(item.inside(field), &track)
                case 0xE1:
                    var audio = item.inside(field)
                    while let value = audio.next() {
                        if value.id == 0xB5 { track.rate = audio.float(value) }
                        if value.id == 0x9F { track.channels = audio.unsigned(value) }
                    }
                case 0x41E4:
                    var mapping = item.inside(field)
                    var type = 0
                    var extra: [UInt8] = []
                    while let value = mapping.next() {
                        if value.id == 0x41E7 { type = mapping.unsigned(value) }
                        if value.id == 0x41ED { extra = Array(mapping.bytes[value.body]) }
                    }
                    // 'dvcC' or 'dvvC'
                    if type == 0x6476_6343 || type == 0x6476_7643 { track.dolbyVision = extra }
                case 0x6D80: Self.readEncodings(item.inside(field), &track)
                default: break
                }
            }
            track.language = regional ?? track.language
            if track.displayWidth == 0 { track.displayWidth = track.width }
            if track.displayHeight == 0 { track.displayHeight = track.height }
            if track.kind != nil, track.number > 0 { tracks.append(track) }
        }
    }

    private static func readVideo(_ reader: EBMLReader, _ track: inout MatroskaTrack) {
        var reader = reader
        while let value = reader.next() {
            switch value.id {
            case 0xB0: track.width = reader.unsigned(value)
            case 0xBA: track.height = reader.unsigned(value)
            case 0x54B0: track.displayWidth = reader.unsigned(value)
            case 0x54BA: track.displayHeight = reader.unsigned(value)
            case 0x55B0:
                var colour = reader.inside(value)
                while let item = colour.next() {
                    if item.id == 0x55B1 { track.matrix = colour.unsigned(item) }
                    if item.id == 0x55B9 { track.fullRange = colour.unsigned(item) == 2 }
                    if item.id == 0x55BA { track.transfer = colour.unsigned(item) }
                    if item.id == 0x55BB { track.primaries = colour.unsigned(item) }
                }
            default: break
            }
        }
    }

    private static func readEncodings(_ reader: EBMLReader, _ track: inout MatroskaTrack) {
        var list = reader
        while let encoding = list.next() {
            guard encoding.id == 0x6240 else { continue }
            var item = list.inside(encoding)
            while let field = item.next() {
                if field.id == 0x5035 { track.isEncrypted = true }
                guard field.id == 0x5034 else { continue }
                var compression = item.inside(field)
                var method = 0
                var settings: [UInt8] = []
                while let value = compression.next() {
                    if value.id == 0x4254 { method = compression.unsigned(value) }
                    if value.id == 0x4255 { settings = Array(compression.bytes[value.body]) }
                }
                if method == 3 { track.strippedHeader = settings }
                if method == 0 { track.isDeflated = true }
            }
        }
    }

    private mutating func readCues(_ reader: EBMLReader, segment: Int, video: Int?) {
        var outer = reader
        guard let element = outer.next() else { return }
        var list = outer.inside(element)
        while let point = list.next() {
            guard point.id == 0xBB else { continue }
            var item = list.inside(point)
            var time = 0
            while let field = item.next() {
                if field.id == 0xB3 { time = item.unsigned(field) }
                guard field.id == 0xB7 else { continue }
                var place = item.inside(field)
                var track = 0, cluster = 0, offset = 0
                while let value = place.next() {
                    if value.id == 0xF7 { track = place.unsigned(value) }
                    if value.id == 0xF1 { cluster = place.unsigned(value) }
                    if value.id == 0xF0 { offset = place.unsigned(value) }
                }
                if track == video { cues.append(Cue(time: Double(time) * unit, cluster: segment + cluster, offset: offset)) }
            }
        }
        cues.sort { ($0.cluster, $0.offset) < ($1.cluster, $1.offset) }
    }
}

/// One frame of one track, as it lies in a cluster.
struct MatroskaFrame: Sendable {
    var track: Int
    var time: Double
    var isKey: Bool
    var duration: Double?
    var data: [UInt8]
}

enum MatroskaClusters {
    /// Every frame between two keyframes of the index. `bytes` starts at a cluster; frames before
    /// `skip` in the first cluster belong to the part before, frames from `stop` on to the next.
    static func frames(_ bytes: [UInt8], skip: Int, stop: (cluster: Int, offset: Int)?, index: MatroskaIndex) -> [MatroskaFrame] {
        var frames: [MatroskaFrame] = []
        var reader = EBMLReader(bytes)
        var isFirst = true
        while let cluster = reader.next() {
            guard cluster.id == 0x1F43_B675 else { continue }
            let isLast = stop.map { cluster.start >= $0.cluster } ?? false
            var time = 0
            var inner = reader.inside(cluster)
            while let element = inner.next() {
                if element.id == 0xE7 { time = inner.unsigned(element); continue }
                guard !element.isCut else { break }
                let offset = element.start - cluster.body.lowerBound
                if isFirst, offset < skip { continue }
                if isLast, let stop, offset >= stop.offset { return frames }
                if element.id == 0xA3 {
                    frames += block(inner.bytes, element.body, clusterTime: time, key: nil, duration: nil, index: index)
                } else if element.id == 0xA0 {
                    var group = inner.inside(element)
                    var body: Range<Int>?
                    var refers = false
                    var duration: Double?
                    while let item = group.next() {
                        if item.id == 0xA1 { body = item.body }
                        if item.id == 0xFB { refers = true }
                        if item.id == 0x9B { duration = Double(group.unsigned(item)) * index.unit }
                    }
                    if let body {
                        frames += block(inner.bytes, body, clusterTime: time, key: !refers, duration: duration, index: index)
                    }
                }
            }
            isFirst = false
        }
        return frames
    }

    static func block(_ bytes: [UInt8], _ range: Range<Int>, clusterTime: Int, key: Bool?, duration: Double?,
                      index: MatroskaIndex) -> [MatroskaFrame] {
        guard let number = EBMLReader.number(bytes, at: range.lowerBound, end: range.upperBound, keepMarker: false),
              range.lowerBound + number.length + 3 <= range.upperBound,
              let track = index.tracks.first(where: { $0.number == Int(number.value) })
        else { return [] }
        var position = range.lowerBound + number.length
        let relative = Int(Int16(bitPattern: UInt16(bytes[position]) << 8 | UInt16(bytes[position + 1])))
        let flags = bytes[position + 2]
        position += 3
        let time = Double(clusterTime + relative) * index.unit
        let sizes = laces(bytes, &position, end: range.upperBound, kind: flags >> 1 & 3)
        var frames: [MatroskaFrame] = []
        for (order, size) in sizes.enumerated() where size >= 0 && position + size <= range.upperBound {
            var data = track.strippedHeader + bytes[position..<position + size]
            if track.isDeflated, data.count > 6,
               let plain = try? (Data(data.dropFirst(2)) as NSData).decompressed(using: .zlib) { data = [UInt8](plain as Data) }
            position += size
            frames.append(MatroskaFrame(track: track.number, time: time + Double(order) * (track.frameDuration ?? 0),
                                        isKey: key ?? (flags & 0x80 != 0), duration: duration, data: data))
        }
        return frames
    }

    /// The sizes of the frames packed in one block.
    private static func laces(_ bytes: [UInt8], _ position: inout Int, end: Int, kind: UInt8) -> [Int] {
        guard kind != 0, position < end else { return [end - position] }
        let count = Int(bytes[position]) + 1
        position += 1
        if kind == 2 { return Array(repeating: (end - position) / count, count: count) }
        var sizes: [Int] = []
        if kind == 1 {
            for _ in 0..<count - 1 {
                var size = 0
                while position < end {
                    let byte = Int(bytes[position])
                    position += 1
                    size += byte
                    if byte < 255 { break }
                }
                sizes.append(size)
            }
        } else {
            var size = 0
            for order in 0..<count - 1 {
                guard let value = EBMLReader.number(bytes, at: position, end: end, keepMarker: false) else { return [] }
                position += value.length
                // The first size is plain; each later one is the difference from the one before.
                size = order == 0 ? Int(value.value) : size + Int(value.value) - ((1 << (7 * value.length - 1)) - 1)
                sizes.append(size)
            }
        }
        return sizes + [end - position - sizes.reduce(0, +)]
    }
}
