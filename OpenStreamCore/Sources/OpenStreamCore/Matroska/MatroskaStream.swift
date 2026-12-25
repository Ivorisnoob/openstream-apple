import Foundation

/// A Matroska file on a web server, described and cut up as HLS while it plays.
///
/// AVFoundation decodes what these files hold (H.264, HEVC, AAC, Dolby Digital) but can't open the
/// container, so frames are copied from one wrapper into another and never re-encoded: HDR and
/// surround sound stay as they were. The file's own index says where each keyframe is, so a seek
/// fetches only the part it lands in.
public actor MatroskaStream {
    struct Segment: Sendable {
        var start: Double
        var duration: Double
        var range: Range<Int>
        var skip: Int
        var stop: (cluster: Int, offset: Int)?
        /// Older files' indexes name only the cluster; then the keyframes themselves, by their
        /// times, mark where this part begins and ends.
        var startKey: Double?
        var stopKey: Double?
    }

    private static let targetDuration = 3.5
    /// Memory for parts already fetched: picture, sound and subtitles are cut from the same bytes.
    private static let cacheLimit = 120_000_000

    let index: MatroskaIndex
    private let remote: RemoteBytes
    private let video: MatroskaTrack
    private let videoFormat: FragmentedMP4.Format
    private let audio: [(track: MatroskaTrack, format: FragmentedMP4.Format, start: Double)]
    private let subtitles: [MatroskaTrack]
    private let segments: [Segment]
    private let preferred: [String]
    private var parts: [Int: Task<[MatroskaFrame], any Error>] = [:]
    private var recent: [Int] = []
    private var finished: Set<Int> = [0]
    private var latest = 0

    /// Reads the start, the index and the first part. Throws when it isn't Matroska, or holds
    /// nothing this device decodes. `preferred` are spoken languages, best first.
    public static func open(_ source: StreamSource, preferred: [String]) async throws -> MatroskaStream {
        var remote = RemoteBytes(url: source.url, headers: source.headers)
        let index = try await MatroskaIndex.load(&remote)
        guard let video = index.tracks.first(where: { $0.kind == .video }) else { throw MatroskaError.unsupported("A file without a picture") }
        let videoFormat = try FragmentedMP4.video(video)
        let segments = cut(index)
        let first = try await fetch(segments[0], remote: remote, index: index)
        var audio: [(track: MatroskaTrack, format: FragmentedMP4.Format, start: Double)] = []
        let sounds = index.tracks.filter { $0.kind == .audio }
        for track in sounds where FragmentedMP4.canPlay(track) {
            guard let frame = first.first(where: { $0.track == track.number }),
                  let format = try? FragmentedMP4.audio(track, first: frame.data) else { continue }
            audio.append((track, format, frame.time))
        }
        if audio.isEmpty, let sound = sounds.first {
            throw MatroskaError.unsupported("\(sound.codec.replacingOccurrences(of: "A_", with: "")) sound")
        }
        return MatroskaStream(index: index, remote: remote, video: video, videoFormat: videoFormat, audio: audio,
                              segments: segments, preferred: preferred, first: first)
    }

    private init(index: MatroskaIndex, remote: RemoteBytes, video: MatroskaTrack, videoFormat: FragmentedMP4.Format,
                 audio: [(track: MatroskaTrack, format: FragmentedMP4.Format, start: Double)], segments: [Segment],
                 preferred: [String], first: [MatroskaFrame]) {
        self.index = index
        self.remote = remote
        self.video = video
        self.videoFormat = videoFormat
        self.audio = audio
        self.segments = segments
        self.preferred = preferred
        subtitles = index.tracks.filter { $0.kind == .subtitle && ["S_TEXT/UTF8", "S_TEXT/ASS", "S_TEXT/SSA"].contains($0.codec) }
        parts[0] = Task { first }
        recent = [0]
    }

    /// Spoken languages this can really play ("en", "hi").
    public nonisolated var languages: [String] { audio.map { Self.tag($0.track.language) } }

    private static func cut(_ index: MatroskaIndex) -> [Segment] {
        var starts: [MatroskaIndex.Cue] = []
        for cue in index.cues where starts.isEmpty || cue.time - starts.last!.time >= targetDuration { starts.append(cue) }
        return starts.enumerated().map { order, cue in
            let next = order + 1 < starts.count ? starts[order + 1] : nil
            // The next keyframe may sit partway into its cluster; what's before it belongs here.
            let end = next.map { $0.offset > 0 ? $0.cluster + $0.offset + 12 : $0.cluster } ?? index.mediaEnd
            return Segment(start: cue.time, duration: max(0.1, (next?.time ?? index.duration) - cue.time),
                           range: cue.cluster..<max(end, cue.cluster + 1), skip: cue.offset,
                           stop: next.flatMap { $0.offset > 0 ? ($0.cluster - cue.cluster, $0.offset) : nil },
                           startKey: order > 0 && cue.offset == 0 ? cue.time : nil,
                           stopKey: next.flatMap { $0.offset == 0 ? $0.time : nil })
        }
    }

    private static func fetch(_ segment: Segment, remote: RemoteBytes, index: MatroskaIndex) async throws -> [MatroskaFrame] {
        // Many hosts limit each connection, so a part comes over a few at once.
        let size = segment.range.count, count = min(4, max(1, size / 1_000_000))
        let bytes = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for piece in 0..<count {
                let from = segment.range.lowerBound + size * piece / count, to = segment.range.lowerBound + size * (piece + 1) / count
                group.addTask { (piece, try await remote.readKnown(from..<to, total: index.fileSize)) }
            }
            var pieces = [Data](repeating: Data(), count: count)
            for try await (piece, data) in group { pieces[piece] = data }
            var whole: [UInt8] = []
            whole.reserveCapacity(size)
            for piece in pieces { whole += piece }
            return whole
        }
        var all = bytes
        guard segment.startKey != nil || segment.stopKey != nil else {
            return MatroskaClusters.frames(all, skip: segment.skip, stop: segment.stop, index: index)
        }
        let video = index.tracks.first { $0.kind == .video }?.number
        func key(_ time: Double, in frames: [MatroskaFrame]) -> Int? {
            frames.firstIndex { $0.track == video && $0.isKey && abs($0.time - time) < 0.003 }
        }
        var frames = MatroskaClusters.frames(all, skip: 0, stop: nil, index: index)
        if let stop = segment.stopKey {
            // The next keyframe is somewhere in the cluster after these bytes.
            var tries = 0
            while key(stop, in: frames) == nil, tries < 6, segment.range.lowerBound + all.count < index.mediaEnd {
                let from = segment.range.lowerBound + all.count
                all += try await remote.readKnown(from..<min(from + 1_000_000, index.mediaEnd), total: index.fileSize)
                frames = MatroskaClusters.frames(all, skip: 0, stop: nil, index: index)
                tries += 1
            }
            if let end = key(stop, in: frames) { frames.removeSubrange(end...) }
        }
        if let start = segment.startKey, let begin = key(start, in: frames) { frames.removeSubrange(..<begin) }
        return frames
    }

    /// Picture and sound ask for the same part at nearly the same time; it's fetched once. The
    /// next two are begun as well, since a host can take seconds to answer at all.
    private func frames(_ number: Int) async throws -> [MatroskaFrame] {
        if abs(number - latest) > 3 {
            // The viewer jumped: what was under way for the old place would only slow this down.
            for (old, task) in parts where !finished.contains(old) && !(number...number + 2).contains(old) {
                task.cancel()
                parts[old] = nil
                recent.removeAll { $0 == old }
            }
        }
        latest = number
        for ahead in number + 1..<max(number + 1, min(number + 3, segments.count)) where parts[ahead] == nil {
            Task { [weak self] in _ = try? await self?.part(ahead) }
        }
        return try await part(number)
    }

    private func part(_ number: Int) async throws -> [MatroskaFrame] {
        recent.removeAll { $0 == number }
        recent.append(number)
        if let running = parts[number] { return try await running.value }
        let (segment, remote, index) = (segments[number], remote, index)
        let task = Task { try await Self.fetch(segment, remote: remote, index: index) }
        parts[number] = task
        var held = recent.reduce(0) { $0 + segments[$1].range.count }
        while held > Self.cacheLimit, recent.count > 3 {
            let old = recent.removeFirst()
            held -= segments[old].range.count
            parts[old] = nil
            finished.remove(old)
        }
        do {
            let frames = try await task.value
            finished.insert(number)
            return frames
        } catch {
            if parts[number] == task { parts[number] = nil }
            throw error
        }
    }

    // MARK: Answers

    struct Answer: Sendable {
        var data: Data
        var type: String
    }

    func answer(_ path: [String]) async throws -> Answer? {
        guard let first = path.first else { return nil }
        if first == "master.m3u8" { return playlist(master()) }
        guard path.count == 2 else { return nil }
        let name = path[1]
        let number = Int(name.prefix { $0 != "." })
        if name == "index.m3u8" {
            return playlist(first == "keys" ? keyframes() : media(extension: first.hasPrefix("s") ? "vtt" : "m4s", hasMap: !first.hasPrefix("s")))
        }
        if name == "init.mp4" {
            if first == "v" || first == "keys" { return Answer(data: FragmentedMP4.initialization(videoFormat), type: "video/mp4") }
            guard let order = Int(first.dropFirst()), audio.indices.contains(order) else { return nil }
            return Answer(data: FragmentedMP4.initialization(audio[order].format), type: "audio/mp4")
        }
        guard let number, segments.indices.contains(number) else { return nil }
        if first == "keys" { return Answer(data: try await keyframe(number), type: "video/mp4") }
        if first == "v" { return Answer(data: picture(try await frames(number), number), type: "video/mp4") }
        guard let order = Int(first.dropFirst()) else { return nil }
        if first.hasPrefix("a"), audio.indices.contains(order) {
            return Answer(data: sound(try await frames(number), number, order), type: "audio/mp4")
        }
        if first.hasPrefix("s"), subtitles.indices.contains(order) {
            return Answer(data: Data(text(try await frames(number), subtitles[order]).utf8), type: "text/vtt")
        }
        return nil
    }

    private func playlist(_ text: String) -> Answer { Answer(data: Data(text.utf8), type: "application/vnd.apple.mpegurl") }

    private func picture(_ frames: [MatroskaFrame], _ number: Int) -> Data {
        let own = frames.filter { $0.track == video.number }
        let times = own.map(\.time).sorted()
        // Matroska only says when a frame is shown. They're decoded at those same
        // times in file order, and each frame's signed offset makes up the difference.
        func ticks(_ time: Double) -> Int { Int((time * 90000).rounded()) }
        let usual = video.frameDuration ?? (times.count > 1 ? (times.last! - times[0]) / Double(times.count - 1) : 1.0 / 24)
        let samples = own.enumerated().map { order, frame in
            FragmentedMP4.Sample(data: frame.data,
                                 duration: max(1, order + 1 < times.count ? ticks(times[order + 1]) - ticks(times[order]) : ticks(usual)),
                                 offset: ticks(frame.time) - ticks(times[order]), isKey: frame.isKey)
        }
        let start = ticks(times.first ?? segments[number].start)
        return FragmentedMP4.segment(samples, start: start, sequence: number + 1)
    }

    private func sound(_ frames: [MatroskaFrame], _ number: Int, _ order: Int) -> Data {
        let (track, format, origin) = audio[order]
        let own = frames.filter { $0.track == track.number }
        let rate = Double(format.timescale), length = Double(format.frameLength)
        // Times are whole milliseconds in the file; back on the frame grid there are no tiny
        // gaps between parts to click.
        var start = (own.first?.time ?? segments[number].start) * rate
        let onGrid = (origin * rate).rounded() + ((start - origin * rate) / length).rounded() * length
        if abs(onGrid - start) < rate * 0.002 { start = onGrid }
        let samples = own.map { FragmentedMP4.Sample(data: $0.data, duration: format.frameLength) }
        return FragmentedMP4.segment(samples, start: Int(start.rounded()), sequence: number + 1)
    }

    private func text(_ frames: [MatroskaFrame], _ track: MatroskaTrack) -> String {
        func stamp(_ time: Double) -> String {
            let milliseconds = Int((time * 1000).rounded())
            return String(format: "%02d:%02d:%02d.%03d", milliseconds / 3_600_000, milliseconds / 60000 % 60, milliseconds / 1000 % 60, milliseconds % 1000)
        }
        // The server has already sent the "WEBVTT" line.
        var out = "X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n\n"
        for frame in frames where frame.track == track.number {
            var line = String(decoding: frame.data, as: UTF8.self).replacingOccurrences(of: "\r", with: "")
            if track.codec != "S_TEXT/UTF8" {
                // "order,layer,style,name,left,right,vertical,effect,text", with {\commands} in the text.
                line = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false).last.map(String.init) ?? ""
                line = line.replacing(/\{[^}]*\}/, with: "").replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\h", with: " ")
            }
            // An empty line would end the cue early.
            line = line.replacing(/<\/?font[^>]*>/, with: "").replacingOccurrences(of: "&", with: "&amp;")
                .split(separator: "\n").joined(separator: "\n")
            guard !line.isEmpty else { continue }
            out += "\(stamp(frame.time)) --> \(stamp(frame.time + (frame.duration ?? 3)))\n\(line)\n\n"
        }
        return out
    }

    /// One keyframe alone, for the pictures AVKit shows while the viewer scrubs.
    private func keyframe(_ number: Int) async throws -> Data {
        let segment = segments[number]
        var frame: MatroskaFrame?
        if let ready = parts[number] {
            frame = try await ready.value.first { $0.track == video.number && $0.isKey }
        }
        var size = 400_000
        while frame == nil {
            let range = segment.range.lowerBound..<min(segment.range.lowerBound + segment.skip + size, segment.range.upperBound)
            let bytes = [UInt8](try await remote.readKnown(range, total: index.fileSize))
            frame = MatroskaClusters.frames(bytes, skip: segment.skip, stop: segment.stop, index: index)
                .first { $0.track == video.number && $0.isKey && (segment.startKey == nil || abs($0.time - segment.startKey!) < 0.003) }
            if range.upperBound == segment.range.upperBound { break }
            size *= 4
        }
        guard let frame else { throw MatroskaError.damaged }
        let sample = FragmentedMP4.Sample(data: frame.data, duration: Int(segment.duration * 90000))
        return FragmentedMP4.segment([sample], start: Int((frame.time * 90000).rounded()), sequence: number + 1)
    }

    // MARK: Playlists

    private func media(extension ending: String, hasMap: Bool) -> String {
        let longest = Int((segments.map(\.duration).max() ?? 6).rounded(.up))
        var out = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(longest)\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        if hasMap { out += "#EXT-X-MAP:URI=\"init.mp4\"\n" }
        for (number, segment) in segments.enumerated() {
            out += String(format: "#EXTINF:%.5f,\n", segment.duration) + "\(number).\(ending)\n"
        }
        return out + "#EXT-X-ENDLIST\n"
    }

    private func keyframes() -> String {
        media(extension: "m4s", hasMap: true).replacingOccurrences(of: "#EXT-X-PLAYLIST-TYPE:VOD\n", with: "#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-I-FRAMES-ONLY\n")
    }

    private func master() -> String {
        var out = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n"
        let languages = audio.map { Self.tag($0.track.language) }
        let wanted = preferred.lazy.compactMap { languages.firstIndex(of: $0) }.first
        let chosen = wanted ?? audio.firstIndex { $0.track.isDefault } ?? 0
        var names = Set<String>()
        func unique(_ name: String) -> String {
            let plain = name.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " ")
            var result = plain, copy = 2
            while !names.insert(result).inserted { result = "\(plain) \(copy)"; copy += 1 }
            return result
        }
        for (order, item) in audio.enumerated() {
            let name = unique(Self.name(item.track))
            out += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"sound\",NAME=\"\(name)\",LANGUAGE=\"\(languages[order])\",DEFAULT=\(order == chosen ? "YES" : "NO"),"
                + "AUTOSELECT=YES,CHANNELS=\"\(item.format.channels)\",URI=\"a\(order)/index.m3u8\"\n"
        }
        names = []
        for (order, track) in subtitles.enumerated() {
            let sdh = track.isHearingImpaired || track.name.localizedCaseInsensitiveContains("SDH")
            out += "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"text\",NAME=\"\(unique(Self.name(track)))\",LANGUAGE=\"\(Self.tag(track.language))\","
                + "DEFAULT=NO,AUTOSELECT=\(track.isForced ? "YES" : "NO"),FORCED=\(track.isForced ? "YES" : "NO")"
                + (sdh ? ",CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound\"" : "")
                + ",URI=\"s\(order)/index.m3u8\"\n"
        }
        let average = Int(Double(index.fileSize) * 8 / index.duration)
        let peak = segments.map { Double($0.range.count) * 8 / $0.duration }.max() ?? Double(average)
        var codecs = [videoFormat.codec]
        for item in audio where !codecs.contains(item.format.codec) { codecs.append(item.format.codec) }
        let light = switch video.transfer { case 16: "PQ"; case 18: "HLG"; default: videoFormat.codec.hasPrefix("dvh1") ? "PQ" : "SDR" }
        let size = "RESOLUTION=\(video.width)x\(video.height),VIDEO-RANGE=\(light)"
        out += "#EXT-X-STREAM-INF:BANDWIDTH=\(Int(max(peak, Double(average)))),AVERAGE-BANDWIDTH=\(average),CODECS=\"\(codecs.joined(separator: ","))\",\(size)"
        if let duration = video.frameDuration, duration > 0 { out += String(format: ",FRAME-RATE=%.3f", 1 / duration) }
        if !audio.isEmpty { out += ",AUDIO=\"sound\"" }
        if !subtitles.isEmpty { out += ",SUBTITLES=\"text\"" }
        out += "\nv/index.m3u8\n"
        return out + "#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=\(max(200_000, average / 4)),CODECS=\"\(videoFormat.codec)\",\(size),URI=\"keys/index.m3u8\"\n"
    }

    private static func name(_ track: MatroskaTrack) -> String {
        let language = AudioLanguages.name(tag(track.language))
        let isPlain = track.name.isEmpty || track.name.count > 40 || track.name.contains("www.") || track.name.localizedCaseInsensitiveContains("hub")
        if isPlain { return tag(track.language) == "und" ? "Original" : language }
        return track.name.localizedCaseInsensitiveContains(language) ? track.name : "\(language) (\(track.name))"
    }

    /// "chi" and "zh-Hans" as HLS writes them. Matroska allows the older bibliographic codes.
    static func tag(_ language: String) -> String {
        let older = ["chi": "zh", "ger": "de", "fre": "fr", "cze": "cs", "dut": "nl", "gre": "el", "rum": "ro", "may": "ms", "per": "fa",
                     "slo": "sk", "ice": "is", "alb": "sq", "arm": "hy", "baq": "eu", "bur": "my", "geo": "ka", "mac": "mk", "wel": "cy", "pob": "pt"]
        if let code = older[language] { return code }
        guard language.count == 3 else { return language }
        return Locale.LanguageCode(language).identifier(.alpha2) ?? language
    }
}
