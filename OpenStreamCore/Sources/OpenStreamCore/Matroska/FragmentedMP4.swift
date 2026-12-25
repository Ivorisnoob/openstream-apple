import Foundation

/// Writes the two pieces of fragmented MP4 that HLS needs: a track's description, and runs of its
/// frames. The frames themselves are copied untouched.
enum FragmentedMP4 {
    struct Sample {
        var data: [UInt8]
        var duration: Int
        /// How long after decoding it's shown.
        var offset = 0
        var isKey = true
    }

    /// How a track is described to AVFoundation.
    struct Format: Sendable {
        var isVideo: Bool
        var timescale: Int
        /// The sample entry box, whole.
        var entry: [UInt8]
        /// For the playlist's CODECS ("hvc1.2.4.L120.90").
        var codec: String
        var width = 0, height = 0
        /// PCM samples in each audio frame.
        var frameLength = 0
        var channels = 0
    }

    // MARK: Boxes

    static func box(_ type: String, _ parts: [UInt8]...) -> [UInt8] {
        let size = 8 + parts.reduce(0) { $0 + $1.count }
        var out: [UInt8] = []
        out.reserveCapacity(size)
        out += u32(size)
        out += Array(type.utf8)
        for part in parts { out += part }
        return out
    }

    static func u16(_ value: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] }
    static func u32(_ value: Int) -> [UInt8] { u16(value >> 16) + u16(value) }
    static func u64(_ value: Int) -> [UInt8] { u32(value >> 32) + u32(value) }
    private static func zeros(_ count: Int) -> [UInt8] { Array(repeating: 0, count: count) }
    private static let matrix = u32(0x10000) + zeros(12) + u32(0x10000) + zeros(12) + u32(0x4000_0000)

    static func initialization(_ format: Format) -> Data {
        let header = box("mvhd", u32(0), u32(0), u32(0), u32(1000), u32(0), u32(0x10000), u16(0x100), zeros(10), matrix, zeros(24), u32(2))
        let track = box("tkhd", u32(7), u32(0), u32(0), u32(1), u32(0), u32(0), zeros(8), u16(0), u16(0),
                        u16(format.isVideo ? 0 : 0x100), u16(0), matrix, u32(format.width << 16), u32(format.height << 16))
        let mediaHeader = box("mdhd", u32(0), u32(0), u32(0), u32(format.timescale), u32(0), u16(0x55C4), u16(0))
        let handler = box("hdlr", u32(0), u32(0), Array((format.isVideo ? "vide" : "soun").utf8), zeros(12), Array("OpenStream".utf8), [0])
        let kind = format.isVideo ? box("vmhd", u32(1), zeros(8)) : box("smhd", u32(0), zeros(4))
        let place = box("dinf", box("dref", u32(0), u32(1), box("url ", u32(1))))
        let table = box("stbl", box("stsd", u32(0), u32(1), format.entry), box("stts", u32(0), u32(0)), box("stsc", u32(0), u32(0)),
                        box("stsz", u32(0), u32(0), u32(0)), box("stco", u32(0), u32(0)))
        let media = box("mdia", mediaHeader, handler, box("minf", kind, place, table))
        let extends = box("mvex", box("trex", u32(0), u32(1), u32(1), u32(0), u32(0), u32(0)))
        return Data(box("ftyp", Array("iso6".utf8), u32(1), Array("iso6mp41cmfc".utf8)) + box("moov", header, box("trak", track, media), extends))
    }

    /// `start` is the first frame's decode time.
    static func segment(_ samples: [Sample], start: Int, sequence: Int) -> Data {
        // The run's data offset counts from the moof box, whose size is known from the frame count.
        let runSize = 8 + 4 + 4 + 4 + samples.count * 16
        let moofSize = 8 + 16 + 8 + 16 + 20 + runSize
        var run: [UInt8] = u32(0x0100_0F01) + u32(samples.count) + u32(moofSize + 8)
        run.reserveCapacity(runSize)
        for sample in samples {
            run += u32(sample.duration) + u32(sample.data.count) + u32(sample.isKey ? 0x0200_0000 : 0x0101_0000) + u32(sample.offset)
        }
        let fragment = box("traf", box("tfhd", u32(0x020000), u32(1)), box("tfdt", u32(0x0100_0000), u64(max(0, start))), box("trun", run))
        var out = Data(box("moof", box("mfhd", u32(0), u32(sequence)), fragment))
        let size = samples.reduce(8) { $0 + $1.data.count }
        out.reserveCapacity(out.count + size)
        out.append(contentsOf: u32(size) + Array("mdat".utf8))
        for sample in samples { out.append(contentsOf: sample.data) }
        return out
    }

    // MARK: Video

    static func video(_ track: MatroskaTrack) throws -> Format {
        guard !track.isEncrypted else { throw MatroskaError.unsupported("An encrypted file") }
        let config = track.codecPrivate
        var type: String, codec: String, boxes: [UInt8]
        switch track.codec {
        case "V_MPEG4/ISO/AVC":
            guard config.count > 6 else { throw MatroskaError.damaged }
            // High 10 and above have no decoder on Apple's devices.
            guard config[1] <= 100 else { throw MatroskaError.unsupported("10-bit H.264") }
            type = "avc1"
            codec = "avc1." + config[1...3].map { String(format: "%02X", $0) }.joined()
            boxes = box("avcC", config)
        case "V_MPEGH/ISO/HEVC":
            guard config.count > 22 else { throw MatroskaError.damaged }
            type = "hvc1"
            codec = hevcCodec(config)
            boxes = box("hvcC", config)
            // Profile 5 has no ordinary picture underneath: read as plain HEVC its colours are wrong.
            if let vision = track.dolbyVision, vision.count >= 4, vision[2] >> 1 == 5 {
                type = "dvh1"
                let level = Int(vision[2] & 1) << 5 | Int(vision[3] >> 3)
                codec = "dvh1.05." + String(format: "%02d", level)
                boxes += box("dvcC", vision)
            }
        default:
            throw MatroskaError.unsupported(track.codec.replacingOccurrences(of: "V_", with: ""))
        }
        if let transfer = track.transfer, let primaries = track.primaries, transfer != 2 {
            boxes += box("colr", Array("nclx".utf8), u16(primaries), u16(transfer), u16(track.matrix ?? 2), [track.fullRange ? 0x80 : 0])
        }
        // Old DVDs and some broadcasts store a squeezed picture.
        let wide = track.displayWidth * track.height, tall = track.displayHeight * track.width
        if wide > 0, tall > 0, abs(Double(wide) / Double(tall) - 1) > 0.01 { boxes += box("pasp", u32(wide), u32(tall)) }
        let entry = box(type, zeros(6), u16(1), zeros(16), u16(track.width), u16(track.height), u32(0x480000), u32(0x480000), u32(0),
                        u16(1), zeros(32), u16(0x18), u16(0xFFFF), boxes)
        return Format(isVideo: true, timescale: 90000, entry: entry, codec: codec, width: track.width, height: track.height)
    }

    private static func hevcCodec(_ config: [UInt8]) -> String {
        let space = ["", "A", "B", "C"][Int(config[1] >> 6)]
        let tier = config[1] & 0x20 == 0 ? "L" : "H"
        let flags = config[2...5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var reversed: UInt32 = 0
        for bit in 0..<32 where flags & (1 << UInt32(bit)) != 0 { reversed |= 1 << UInt32(31 - bit) }
        var constraints = Array(config[6...11])
        while constraints.last == 0 { constraints.removeLast() }
        return (["hvc1.\(space)\(config[1] & 0x1F)", String(reversed, radix: 16, uppercase: true), "\(tier)\(config[12])"]
            + constraints.map { String($0, radix: 16, uppercase: true) }).joined(separator: ".")
    }

    // MARK: Audio

    /// `first` is one frame of the track: Dolby's description comes from the frames themselves.
    static func audio(_ track: MatroskaTrack, first: [UInt8]) throws -> Format {
        guard !track.isEncrypted else { throw MatroskaError.unsupported("An encrypted file") }
        let codec = track.codec
        if codec.hasPrefix("A_AAC") {
            let rate = Int(track.rate)
            let config = track.codecPrivate.count >= 2 ? track.codecPrivate : lowComplexity(rate: rate, channels: track.channels)
            let type = Int(config[0] >> 3)
            return sound("mp4a", box("esds", u32(0), elementary(config)), rate: rate, channels: track.channels, length: 1024,
                         codec: "mp4a.40.\(type == 31 ? 42 : type)")
        }
        if codec == "A_AC3" || codec == "A_EAC3" {
            return try dolby(track, first)
        }
        if codec == "A_FLAC" {
            let private_ = track.codecPrivate.starts(with: Array("fLaC".utf8)) ? Array(track.codecPrivate.dropFirst(4)) : track.codecPrivate
            guard private_.count >= 38 else { throw MatroskaError.damaged }
            var info = Array(private_[0..<38])
            info[0] |= 0x80
            return sound("fLaC", box("dfLa", u32(0), info), rate: Int(track.rate), channels: track.channels,
                         length: Int(info[4]) << 8 | Int(info[5]), codec: "fLaC")
        }
        if codec == "A_OPUS" {
            let head = track.codecPrivate
            guard head.count >= 19 else { throw MatroskaError.damaged }
            let config = [0, head[9], head[11], head[10], head[15], head[14], head[13], head[12], head[17], head[16]] + head[18...]
            return sound("Opus", box("dOps", config), rate: 48000, channels: track.channels, length: opusLength(first), codec: "Opus")
        }
        throw MatroskaError.unsupported(codec.replacingOccurrences(of: "A_", with: ""))
    }

    static func canPlay(_ track: MatroskaTrack) -> Bool {
        !track.isEncrypted && (track.codec.hasPrefix("A_AAC") || ["A_AC3", "A_EAC3", "A_FLAC", "A_OPUS"].contains(track.codec))
    }

    private static func sound(_ type: String, _ config: [UInt8], rate: Int, channels: Int, length: Int, codec: String) -> Format {
        let entry = box(type, zeros(6), u16(1), zeros(8), u16(channels), u16(16), u32(0), u32(min(rate, 65535) << 16), config)
        return Format(isVideo: false, timescale: rate, entry: entry, codec: codec, frameLength: max(length, 1), channels: channels)
    }

    private static func lowComplexity(rate: Int, channels: Int) -> [UInt8] {
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        let index = rates.firstIndex(of: rate) ?? 3
        return u16(2 << 11 | index << 7 | (channels == 8 ? 7 : channels) << 3)
    }

    private static func elementary(_ config: [UInt8]) -> [UInt8] {
        func descriptor(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag, 0x80, 0x80, 0x80, UInt8(body.count)] + body }
        let decoder = descriptor(4, [0x40, 0x15, 0, 0, 0] + u32(0) + u32(0) + descriptor(5, config))
        return descriptor(3, u16(1) + [0] + decoder + descriptor(6, [2]))
    }

    private static func opusLength(_ frame: [UInt8]) -> Int {
        guard let first = frame.first else { return 960 }
        let config = Int(first >> 3)
        let one = switch config {
        case 0..<12: [480, 960, 1920, 2880][config & 3]
        case 12..<16: [480, 960][config & 1]
        default: [120, 240, 480, 960][config & 3]
        }
        return switch first & 3 {
        case 0: one
        case 1, 2: one * 2
        default: one * Int((frame.count > 1 ? frame[1] : 1) & 0x3F)
        }
    }

    private struct Bits {
        let bytes: [UInt8]
        var position: Int
        mutating func read(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count {
                let byte = position >> 3 < bytes.count ? bytes[position >> 3] : 0
                value = value << 1 | Int(byte >> UInt8(7 - position & 7) & 1)
                position += 1
            }
            return value
        }
    }

    private static func pack(_ fields: [(Int, Int)]) -> [UInt8] {
        var out: [UInt8] = []
        var byte = 0, filled = 0
        for (value, width) in fields {
            for bit in stride(from: width - 1, through: 0, by: -1) {
                byte = byte << 1 | (value >> bit & 1)
                filled += 1
                if filled == 8 { out.append(UInt8(byte)); byte = 0; filled = 0 }
            }
        }
        if filled > 0 { out.append(UInt8(byte << (8 - filled))) }
        return out
    }

    private static func dolby(_ track: MatroskaTrack, _ frame: [UInt8]) throws -> Format {
        guard frame.count > 8, frame[0] == 0x0B, frame[1] == 0x77 else { throw MatroskaError.damaged }
        let rates = [48000, 44100, 32000]
        // Both kinds keep their version in the same place; above 10 is Dolby Digital Plus.
        if frame[5] >> 3 <= 10 {
            var bits = Bits(bytes: frame, position: 32)
            let rate = bits.read(2), size = bits.read(6), version = bits.read(5), mode = bits.read(3), layout = bits.read(3)
            if layout & 1 == 1, layout != 1 { _ = bits.read(2) }
            if layout & 4 != 0 { _ = bits.read(2) }
            if layout == 2 { _ = bits.read(2) }
            let config = pack([(rate, 2), (version, 5), (mode, 3), (layout, 3), (bits.read(1), 1), (size >> 1, 5), (0, 5)])
            return sound("ac-3", box("dac3", config), rate: rates[min(rate, 2)], channels: track.channels, length: 1536, codec: "ac-3")
        }
        var bits = Bits(bytes: frame, position: 21)
        let size = (bits.read(11) + 1) * 2
        let rate = bits.read(2)
        let blocks = rate == 3 ? 6 : [1, 2, 3, 6][bits.read(2)]
        if rate == 3 { _ = bits.read(2) }
        let layout = bits.read(3), bass = bits.read(1), version = bits.read(5)
        // A second frame in the same block carries the extra channels of 7.1.
        let hasMore = frame.count > size + 4 && frame[size] == 0x0B && frame[size + 1] == 0x77 && frame[size + 2] >> 6 == 1
        let hertz = rates[min(rate, 2)]
        let kilobits = frame.count * 8 * hertz / (blocks * 256) / 1000
        var fields = [(kilobits, 13), (0, 3), (min(rate, 2), 2), (version, 5), (0, 1), (0, 1), (0, 3), (layout, 3), (bass, 1), (0, 3), (hasMore ? 1 : 0, 4)]
        fields.append(hasMore ? (2, 9) : (0, 1))
        return sound("ec-3", box("dec3", pack(fields)), rate: hertz, channels: track.channels, length: blocks * 256, codec: "ec-3")
    }
}
