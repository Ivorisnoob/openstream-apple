import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import OpenStreamCore
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// A backdrop taken apart into what's in front and what's behind, so a title can stand between
/// the two, as the clock does on a Lock Screen.
nonisolated struct DepthScene: Sendable {
    /// The picture with the people taken out, and the gap filled from what's around it.
    let plate: CGImage
    /// Only the people, the rest transparent.
    let subject: CGImage
    let coverage: Coverage

    /// Where the subject is, on a coarse grid: enough to see how much of a title it would hide.
    struct Coverage: Sendable {
        static let columns = 64, rows = 36
        let cells: [UInt8]

        /// The covered share of a rectangle given in the picture's own unit coordinates.
        func share(of rect: CGRect) -> Double {
            let columns = Self.columns, rows = Self.rows
            let x0 = max(0, Int(rect.minX * CGFloat(columns))), x1 = min(columns, Int((rect.maxX * CGFloat(columns)).rounded(.up)))
            let y0 = max(0, Int(rect.minY * CGFloat(rows))), y1 = min(rows, Int((rect.maxY * CGFloat(rows)).rounded(.up)))
            guard x0 < x1, y0 < y1 else { return 0 }
            var sum = 0
            for y in y0..<y1 { for x in x0..<x1 { sum += Int(cells[y * columns + x]) } }
            return Double(sum) / Double((x1 - x0) * (y1 - y0) * 255)
        }
    }
}

/// Takes backdrops apart with Vision, on this device. Each takes about a second on an old Mac,
/// so one is done at a time and the result is kept on disk.
actor DepthStudio {
    static let shared = DepthStudio()

    private var running: [String: Task<DepthScene?, Never>] = [:]
    private var recent: [(path: String, scene: DepthScene?)] = []
    private let folder = URL.cachesDirectory.appending(path: "com.ivor.openstream/Depth")
    /// Vision blocks its thread, so it gets one of its own.
    private let queue = DispatchQueue(label: "openstream.depth", qos: .utility)
    private static let kept = 80

    /// Nil when nothing stands out from the background, or nearly everything does.
    func scene(_ path: String) async -> DepthScene? {
        if let known = recent.first(where: { $0.path == path }) { return known.scene }
        if let task = running[path] { return await task.value }
        let task = Task { await make(path) }
        running[path] = task
        let scene = await task.value
        running[path] = nil
        recent.append((path, scene))
        if recent.count > 8 { recent.removeFirst() }
        return scene
    }

    func clear() {
        recent = []
        try? FileManager.default.removeItem(at: folder)
    }

    private func make(_ path: String) async -> DepthScene? {
        let name = path.split(separator: "/").last.map { String($0.prefix { $0 != "." }) } ?? "picture"
        let folder = folder, queue = queue
        let files = (plate: folder.appending(path: "\(name).jpg"), subject: folder.appending(path: "\(name).png"),
                     none: folder.appending(path: "\(name).none"))
        if FileManager.default.fileExists(atPath: files.none.path) { return nil }
        if let plate = Self.read(files.plate), let subject = Self.read(files.subject) {
            return DepthScene(plate: plate, subject: subject, coverage: Self.coverage(subject))
        }
        guard let url = TMDBImage.url(path, kind: .backdrop, pixels: 1280),
              let image = await ImagePipeline.shared.image(url, pixels: 1280) else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                guard let scene = Self.separate(image) else {
                    try? Data().write(to: files.none)
                    continuation.resume(returning: nil)
                    return
                }
                Self.write(scene.plate, to: files.plate, as: .jpeg)
                Self.write(scene.subject, to: files.subject, as: .png)
                Self.trim(folder)
                continuation.resume(returning: scene)
            }
        }
    }

    private nonisolated static func separate(_ image: CGImage) -> DepthScene? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil, let found = request.results?.first,
              let buffer = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler)
        else { return nil }
        let picture = CIImage(cgImage: image), extent = picture.extent
        let mask = CIImage(cvPixelBuffer: buffer)
        let context = CIContext(options: [.cacheIntermediates: false])

        let cut = CIFilter.blendWithMask()
        cut.inputImage = picture
        cut.maskImage = mask
        cut.backgroundImage = CIImage.empty()
        guard let subjectImage = cut.outputImage?.cropped(to: extent),
              let subject = context.createCGImage(subjectImage, from: extent) else { return nil }
        let coverage = coverage(subject)
        let share = coverage.share(of: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard (0.03...0.62).contains(share) else { return nil }

        // A little wider than the subject, so none of its edge is left behind in the plate.
        let wide = CIFilter.morphologyMaximum()
        wide.inputImage = mask
        wide.radius = 7
        let around = CIFilter.blendWithMask()
        around.inputImage = CIImage.empty()
        around.maskImage = wide.outputImage
        around.backgroundImage = picture
        guard let background = around.outputImage?.cropped(to: extent) else { return nil }
        // Blurring a picture with a hole spreads its surroundings into the hole; each wider blur
        // sits under a finer one, so the filling is sharpest near the edge, where it shows.
        var plate = background
        for radius: Float in [6, 18, 54, 160] {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = background
            blur.radius = radius
            guard let spread = blur.outputImage?.cropped(to: extent) else { continue }
            // Both filters take the alpha out of the colours first and put it back after.
            let solid = spread.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 6),
            ]).applyingFilter("CIColorClamp")
            plate = plate.composited(over: solid)
        }
        plate = plate.composited(over: CIImage(color: .black).cropped(to: extent))
        guard let plateImage = context.createCGImage(plate, from: extent) else { return nil }
        return DepthScene(plate: plateImage, subject: subject, coverage: coverage)
    }

    private nonisolated static func coverage(_ subject: CGImage) -> DepthScene.Coverage {
        let columns = DepthScene.Coverage.columns, rows = DepthScene.Coverage.rows
        var cells = [UInt8](repeating: 0, count: columns * rows)
        cells.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(subject, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        }
        return DepthScene.Coverage(cells: cells)
    }

    private nonisolated static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private nonisolated static func write(_ image: CGImage, to url: URL, as type: UTType) {
        guard let target = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        CGImageDestinationFinalize(target)
    }

    /// Three files at most stand for a picture; the oldest go first.
    private nonisolated static func trim(_ folder: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        guard files.count > kept * 2 else { return }
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        for file in files.sorted(by: { date($0) < date($1) }).prefix(files.count - kept * 2) { try? FileManager.default.removeItem(at: file) }
    }
}

/// Nine colours of a picture, three across and three down, for a glow that matches it.
nonisolated struct PictureLight: Equatable, Sendable {
    var colors: [Color]

    static let dark = PictureLight(colors: Array(repeating: .black, count: 9))

    init(colors: [Color]) { self.colors = colors }

    init?(_ image: CGImage) {
        let width = 48, height = 27
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height) { x, y in
            let i = (y * width + x) * 4
            return (pixels[i], pixels[i + 1], pixels[i + 2])
        }
    }

    /// The outer rows are left out: many films carry black bars inside the picture itself.
    init(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        let top = height * 15 / 100, tall = height - top * 2
        colors = (0..<9).map { cell in
            let x0 = cell % 3 * width / 3, x1 = (cell % 3 + 1) * width / 3
            let y0 = top + cell / 3 * tall / 3, y1 = top + (cell / 3 + 1) * tall / 3
            var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let (r, g, b) = pixel(x, y)
                    let high = Double(max(r, g, b)), low = Double(min(r, g, b))
                    // Vivid pixels count for more, or every average ends up grey.
                    let w = 0.15 + (high > 0 ? (high - low) / high : 0) * high / 255
                    red += Double(r) * w; green += Double(g) * w; blue += Double(b) * w; weight += w
                }
            }
            let scale = max(weight, 0.001) * 255
            return Color(.sRGB, red: red / scale, green: green / scale, blue: blue / scale)
        }
    }
}

/// Nine colours melted into one another.
struct LightField: View {
    let light: PictureLight

    var body: some View {
        MeshGradient(width: 3, height: 3,
                     points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.5, 0.5], [1, 0.5], [0, 1], [0.5, 1], [1, 1]],
                     colors: light.colors)
    }
}
