import AVFoundation
import SwiftUI

/// The colours of the moment on screen, read from the film itself a few times a second.
@Observable
final class FilmLight {
    private(set) var light = PictureLight.dark
    /// The picture's shape, to know where the black bars are.
    private(set) var aspect: CGFloat = 0

    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private weak var item: AVPlayerItem?

    /// Runs until cancelled. The system hands over a tiny copy of the frame, so this costs next
    /// to nothing beside decoding the film.
    func follow(_ player: AVPlayer) async {
        defer { detach() }
        while !Task.isCancelled {
            if player.currentItem !== item { attach(player.currentItem) }
            if let item, let output {
                if item.presentationSize.height > 0 { aspect = item.presentationSize.width / item.presentationSize.height }
                let time = item.currentTime()
                if player.rate != 0, output.hasNewPixelBuffer(forItemTime: time),
                   let frame = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil), let found = Self.read(frame) {
                    withAnimation(.linear(duration: 0.4)) { light = found }
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    private func attach(_ next: AVPlayerItem?) {
        detach()
        item = next
        guard let next else { return }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 48, kCVPixelBufferHeightKey as String: 27,
        ])
        next.add(output)
        self.output = output
    }

    private func detach() {
        if let output { item?.remove(output) }
        output = nil
        item = nil
    }

    private static func read(_ frame: CVPixelBuffer) -> PictureLight? {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(frame)
        return PictureLight(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame)) { x, y in
            let i = y * row + x * 4
            return (base[i + 2], base[i + 1], base[i])
        }
    }
}

/// The black bars around the film, glowing with it: brightest beside the picture, dark at the
/// screen's edge.
struct GlowingBars: View {
    let film: FilmLight

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let picture = film.aspect > 0 ? fitted(in: size) : size
            let bar = CGSize(width: (size.width - picture.width) / 2, height: (size.height - picture.height) / 2)
            if bar.width > 6 || bar.height > 6 {
                LightField(light: film.light)
                    .mask {
                        if bar.height > 6 {
                            VStack(spacing: 0) {
                                fade(.bottom, .top).frame(height: bar.height)
                                Color.clear
                                fade(.top, .bottom).frame(height: bar.height)
                            }
                        } else {
                            HStack(spacing: 0) {
                                fade(.trailing, .leading).frame(width: bar.width)
                                Color.clear
                                fade(.leading, .trailing).frame(width: bar.width)
                            }
                        }
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func fitted(in size: CGSize) -> CGSize {
        size.width / size.height > film.aspect ? CGSize(width: size.height * film.aspect, height: size.height)
            : CGSize(width: size.width, height: size.width / film.aspect)
    }

    private func fade(_ start: UnitPoint, _ end: UnitPoint) -> some View {
        LinearGradient(colors: [.black.opacity(0.75), .black.opacity(0.12)], startPoint: start, endPoint: end)
    }
}
