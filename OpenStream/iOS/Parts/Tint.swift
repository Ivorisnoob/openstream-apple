import CoreGraphics
import CoreMotion
import Observation
import OpenStreamCore
import Foundation
import SwiftUI

/// The colour of a piece of artwork, and how pages wear it in light and dark.
nonisolated struct Tint: Equatable, Sendable {
    var hue: Double
    var saturation: Double

    static let neutral = Tint(hue: 0.94, saturation: 0.25)

    /// The wash behind a page: deep in the dark, pale in the light, so text stays readable on it.
    func wash(_ scheme: ColorScheme) -> Color { color(washShade(scheme)) }

    /// For icons, lines and lettering on the wash or on the system background. Starts from the
    /// artwork's colour and moves only as far as it takes to be read: 4.5 to 1, the usual measure
    /// for text. Yellow, pale and grey posters all need the move; most others don't.
    func accent(_ scheme: ColorScheme) -> Color {
        let wash = Self.luminance(washShade(scheme))
        if scheme == .dark {
            var shade = Shade(hue: hue, saturation: min(0.7, saturation), brightness: 1)
            while shade.saturation > 0, Self.contrast(Self.luminance(shade), wash) < 4.5 { shade.saturation -= 0.04 }
            return color(shade)
        }
        var shade = Shade(hue: hue, saturation: min(0.9, saturation * 1.2), brightness: 0.7)
        while shade.brightness > 0.05, Self.contrast(Self.luminance(shade), wash) < 4.5 { shade.brightness -= 0.03 }
        return color(shade)
    }

    /// Behind the white lettering of a prominent button, in light and dark alike.
    var fill: Color {
        var shade = Shade(hue: hue, saturation: min(0.9, saturation * 1.2), brightness: 0.85)
        while Self.contrast(1, Self.luminance(shade)) < 4.8 { shade.brightness -= 0.03 }
        return color(shade)
    }

    private struct Shade { var hue: Double, saturation: Double, brightness: Double }

    private func washShade(_ scheme: ColorScheme) -> Shade {
        scheme == .dark ? Shade(hue: hue, saturation: min(0.75, saturation), brightness: 0.28)
            : Shade(hue: hue, saturation: min(0.2, saturation * 0.4), brightness: 0.96)
    }

    private func color(_ shade: Shade) -> Color {
        Color(hue: shade.hue, saturation: max(0, shade.saturation), brightness: shade.brightness)
    }

    private static func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    /// How bright a colour looks (WCAG relative luminance): green counts for far more than blue.
    private static func luminance(_ shade: Shade) -> Double {
        func channel(_ offset: Double) -> Double {
            let k = (offset + shade.hue * 6).truncatingRemainder(dividingBy: 6)
            let value = shade.brightness * (1 - max(0, shade.saturation) * max(0, min(k, 4 - k, 1)))
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(5) + 0.7152 * channel(3) + 0.0722 * channel(1)
    }
}

extension View {
    /// The one main action on a page: white on the artwork's colour, or on the app's.
    func mainButton(_ tint: Tint? = nil) -> some View {
        buttonStyle(.glassProminent).tint(tint?.fill ?? Color(.brandFill)).foregroundStyle(.white)
    }

    /// Every other glass button. Its label is plain text colour, not the highlight: glass shows
    /// whatever is behind it, and a coloured label is lost against half of that.
    func quietButton() -> some View {
        buttonStyle(.glass).tint(.primary)
    }
}

/// Reads each picture's colour once, from its smallest rendition.
@Observable
final class Tints {
    static let shared = Tints()
    private var known: [String: Tint] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    subscript(path: String?) -> Tint? { path.flatMap { known[$0] } }

    func load(_ path: String?, kind: TMDBImage.Kind = .poster) async {
        guard let path, known[path] == nil, asked.insert(path).inserted else { return }
        guard let url = TMDBImage.url(path, kind: kind, pixels: 92),
              let image = await ImagePipeline.shared.image(url, pixels: 64)
        else { asked.remove(path); return }
        let tint = await Task.detached(priority: .utility) { Self.read(image) }.value
        withAnimation(.easeInOut(duration: 0.6)) { known[path] = tint }
    }

    /// The hue most of the picture's colourful pixels share. An average would turn every poster brown.
    private nonisolated static func read(_ image: CGImage) -> Tint {
        let side = 28
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return .neutral }
        var weight = [Double](repeating: 0, count: 24), strength = weight, hues = weight
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[index]) / 255, g = Double(pixels[index + 1]) / 255, b = Double(pixels[index + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b), spread = high - low
            guard high > 0.12, spread > 0.06 else { continue }
            var hue = high == r ? (g - b) / spread : high == g ? 2 + (b - r) / spread : 4 + (r - g) / spread
            hue = (hue < 0 ? hue + 6 : hue) / 6
            let bin = min(23, Int(hue * 24)), saturation = spread / high, w = saturation * high
            weight[bin] += w
            strength[bin] += saturation * w
            hues[bin] += hue * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 1 else {
            return Tint(hue: 0.62, saturation: 0.12)
        }
        return Tint(hue: hues[best] / weight[best], saturation: strength[best] / weight[best])
    }
}

/// A page's background: the artwork's colour falling away into the system's own background.
struct TintWash: View {
    let tint: Tint?
    var height: CGFloat = 0.75
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let color = (tint ?? .neutral).wash(scheme)
        LinearGradient(stops: [.init(color: color, location: 0), .init(color: color.opacity(0.75), location: height * 0.55),
                               .init(color: Color(.systemBackground), location: height)],
                       startPoint: .top, endPoint: .bottom)
            .background(Color(.systemBackground))
            .animation(.easeInOut(duration: 0.7), value: tint)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// How the phone is being held, for posters that catch the light as it moves. Runs only while
/// something on screen uses it.
@Observable
final class Tilt {
    static let shared = Tilt()
    private(set) var x: Double = 0
    private(set) var y: Double = 0
    @ObservationIgnored private let manager = CMMotionManager()
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var rest: (x: Double, y: Double)?
    @ObservationIgnored private var loop: Task<Void, Never>?

    func begin() {
        users += 1
        guard users == 1, manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1 / 30
        manager.startDeviceMotionUpdates()
        // Polled rather than pushed, so nothing runs off the main actor.
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                self?.read()
            }
        }
    }

    func end() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        loop?.cancel()
        manager.stopDeviceMotionUpdates()
        rest = nil
        x = 0
        y = 0
    }

    private func read() {
        // Nothing behind the player can be seen, so nothing there needs redrawing.
        guard !Main.screening.isExpanded, let gravity = manager.deviceMotion?.gravity else { return }
        // Level is however the viewer is holding it: the resting pose drifts after the hand.
        let base = rest ?? (gravity.x, gravity.y)
        rest = (base.x + (gravity.x - base.x) * 0.03, base.y + (gravity.y - base.y) * 0.03)
        let nextX = max(-1, min(1, (gravity.x - base.x) * 3)), nextY = max(-1, min(1, (gravity.y - base.y) * 3))
        // Small tremors aren't worth redrawing for.
        guard abs(nextX - x) > 0.01 || abs(nextY - y) > 0.01 else { return }
        x += (nextX - x) * 0.25
        y += (nextY - y) * 0.25
    }
}

/// Leans artwork with the phone and moves a soft highlight across it, like a glossy print.
private struct Glossy: ViewModifier {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let active = isOn && !reduceMotion
        let tilt = Tilt.shared
        let x = active ? tilt.x : 0, y = active ? tilt.y : 0
        content
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: .white.opacity(0.22), location: 0.5),
                                       .init(color: .clear, location: 0.75)],
                               startPoint: UnitPoint(x: x - 0.4, y: y - 0.4), endPoint: UnitPoint(x: x + 1.4, y: y + 1.4))
                    .blendMode(.plusLighter)
                    .opacity(active ? min(1, abs(x) + abs(y)) : 0)
                    .clipShape(.rect(cornerRadius: 26))
                    .allowsHitTesting(false)
            }
            .rotation3DEffect(.degrees(x * 7), axis: (0, 1, 0), perspective: 0.5)
            .rotation3DEffect(.degrees(-y * 6), axis: (1, 0, 0), perspective: 0.5)
            .onAppear { if !reduceMotion { tilt.begin() } }
            .onDisappear { if !reduceMotion { tilt.end() } }
    }
}

extension View {
    func glossy(_ isOn: Bool = true) -> some View { modifier(Glossy(isOn: isOn)) }
}
