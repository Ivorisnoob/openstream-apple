import AppKit
import AVFoundation
import OpenStreamCore
import SwiftUI

/// The player's window, for what SwiftUI has no word for: a small window above every other.
@Observable
final class PlayerWindowControl {
    @ObservationIgnored weak var window: NSWindow?
    private(set) var isSmall = false
    @ObservationIgnored private var before: NSRect?

    func toggleSmall() { isSmall ? leaveSmall() : enterSmall() }

    private func enterSmall() {
        guard let window, let screen = window.screen, !window.styleMask.contains(.fullScreen) else { return }
        before = window.frame
        isSmall = true
        window.level = .floating
        window.collectionBehavior.insert(.canJoinAllSpaces)
        // The smaller minimum size has to reach the window before its new frame does.
        DispatchQueue.main.async {
            let area = screen.visibleFrame, size = NSSize(width: 480, height: 270)
            window.setFrame(NSRect(x: area.maxX - size.width - 20, y: area.minY + 20, width: size.width, height: size.height),
                            display: true, animate: true)
        }
    }

    func leaveSmall() {
        guard isSmall else { return }
        isSmall = false
        window?.level = .normal
        window?.collectionBehavior.remove(.canJoinAllSpaces)
        if let before { window?.setFrame(before, display: true, animate: true) }
    }
}

struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = Finder()
        view.found = found
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        var found: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { found?(window) }
    }
}

/// What a key just did, shown for a moment in the middle of the picture.
struct Flash: Equatable {
    let id = UUID()
    let symbol: String
    let text: String
}

struct FlashView: View {
    let flash: Flash?
    @State private var shown: Flash?

    var body: some View {
        ZStack {
            if let shown {
                Label(shown.text, systemImage: shown.symbol)
                    .font(.title3.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: shown)
        .task(id: flash) {
            guard let flash else { return }
            shown = flash
            try? await Task.sleep(for: .seconds(0.9))
            if !Task.isCancelled { shown = nil }
        }
    }
}

/// One key for each thing done often, as video players have them.
struct PlayerKeys: View {
    let window: PlayerWindowControl
    let flash: (_ symbol: String, _ text: String) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let playback = app.playback, player = playback.player
        ZStack {
            key(.space) {
                if player.timeControlStatus == .paused { player.play(); flash("play.fill", "Play") } else { player.pause(); flash("pause.fill", "Pause") }
            }
            key("j") { playback.jump(-10); flash("gobackward.10", "10 seconds back") }
            key("l") { playback.jump(10); flash("goforward.10", "10 seconds on") }
            key(.leftArrow) { playback.jump(-10); flash("gobackward.10", "10 seconds back") }
            key(.rightArrow) { playback.jump(10); flash("goforward.10", "10 seconds on") }
            key(.upArrow) { volume(0.1) }
            key(.downArrow) { volume(-0.1) }
            key("m") {
                player.isMuted.toggle()
                flash(player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", player.isMuted ? "Muted" : "Sound on")
            }
            key("n") { if let next = playback.nextEpisode { flash("forward.end.fill", next.name); playback.playNextEpisode() } }
            key("c") { let on = playback.toggleSubtitles(); flash(on ? "captions.bubble.fill" : "captions.bubble", on ? "Subtitles on" : "Subtitles off") }
            key("p") { window.toggleSmall() }
            key("f") { window.leaveSmall(); window.window?.toggleFullScreen(nil) }
        }
        .disabled(playback.phase != .playing)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func key(_ key: KeyEquivalent, _ action: @escaping () -> Void) -> some View {
        Button("", action: action).keyboardShortcut(key, modifiers: [])
    }

    private func volume(_ change: Float) {
        let player = app.playback.player
        player.isMuted = false
        player.volume = min(1, max(0, player.volume + change))
        flash(player.volume == 0 ? "speaker.fill" : "speaker.wave.2.fill", "Volume \(Int((player.volume * 100).rounded()))%")
    }
}
