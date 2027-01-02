import CoreMotion
import Foundation
import Observation
import SwiftUI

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
