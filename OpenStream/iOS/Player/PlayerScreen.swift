import AVFoundation
import OpenStreamCore
import SwiftUI
import UIKit

/// The player. Upright, the picture sits over a page about what's playing, with the next episodes
/// under it; on its side it fills the screen. It is one view either way, so turning the phone
/// moves the picture instead of restarting it.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Screening.self) private var screening
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pull: CGFloat = 0
    @State private var panel: PlayerPanel.Kind?

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing, height: proxy.size.height + insets.top + insets.bottom)
            let cinema = full.width > full.height
            let pictureHeight = cinema ? full.height : min(full.width * 9 / 16, full.height * 0.55)
            ZStack(alignment: .top) {
                Backlight(colors: screening.glow, dim: cinema)
                VStack(spacing: 0) {
                    if !cinema { Color.clear.frame(height: insets.top) }
                    PictureArea(isCinema: cinema, insets: cinema ? insets : EdgeInsets(), pull: $pull, panel: $panel)
                        .frame(width: full.width, height: pictureHeight)
                        .zIndex(1)
                    if !cinema {
                        WatchPage(panel: $panel, bottom: insets.bottom)
                            .opacity(1 - min(1, pull / 200))
                    }
                }
                if cinema, let kind = panel {
                    PanelDrawer(kind: kind, insets: insets) { withAnimation(.smooth) { panel = nil } }
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                }
            }
            .frame(width: full.width, height: full.height)
            .clipShape(.rect(cornerRadius: pull > 0 ? 40 : 0))
            .scaleEffect(1 - min(0.12, pull / 2400))
            .offset(y: screening.isExpanded ? pull : full.height + 60)
            .ignoresSafeArea()
            .sheet(item: Binding { cinema ? nil : panel } set: { panel = $0 }) { kind in
                NavigationStack {
                    PlayerPanel(kind: kind).navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { panel = nil } } }
                }
                .presentationDetents([.medium, .large])
                .environment(app)
                .environment(screening)
            }
            .onChange(of: cinema, initial: true) { _, now in screening.isCinema = now }
        }
        .environment(\.colorScheme, .dark)
        .tint(Color(.brand))
        .allowsHitTesting(screening.isExpanded)
        .accessibilityHidden(!screening.isExpanded)
        .onChange(of: screening.isExpanded) { _, open in if !open { panel = nil; pull = 0 } }
        .accessibilityAction(.escape) { screening.collapse() }
    }
}

/// The light the film throws on the wall behind it, taken from the frame on screen.
private struct Backlight: View {
    let colors: [Color]
    let dim: Bool

    var body: some View {
        Color.black
            .overlay {
                if colors.count == 9 {
                    MeshGradient(width: 3, height: 3, points: [
                        [0, 0], [0.5, 0], [1, 0], [0, 0.4], [0.5, 0.45], [1, 0.4], [0, 1], [0.5, 1], [1, 1],
                    ], colors: colors)
                    .saturation(1.35)
                    .opacity(dim ? 0.35 : 0.55)
                    .blur(radius: 40)
                    .transition(.opacity)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

// MARK: The picture

private struct PictureArea: View {
    let isCinema: Bool
    let insets: EdgeInsets
    @Binding var pull: CGFloat
    @Binding var panel: PlayerPanel.Kind?
    @Environment(AppModel.self) private var app
    @Environment(Screening.self) private var screening
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    @State private var burst: Burst?
    @State private var burstTask: Task<Void, Never>?
    @State private var level: Level?
    @State private var levelStart: Double?
    @State private var dragMode: DragMode?
    @GestureState private var isHolding = false
    @State private var hideTask: Task<Void, Never>?
    @State private var isScrubbing = false

    struct Burst: Equatable { var forward: Bool; var count: Int }
    struct Level: Equatable { var isVolume: Bool; var value: Double }
    enum DragMode { case brightness, volume, pull, ignored }

    private var playback: PlaybackModel { app.playback }
    private var hasPicture: Bool { playback.phase == .playing }
    // With VoiceOver on there is no picture to tap, so the controls never hide.
    private var chromeVisible: Bool { screening.showsChrome || voiceOver || !hasPicture }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                PictureSurface(view: screening.picture, fills: screening.fills && isCinema)
                    .opacity(hasPicture ? 1 : 0)
                if hasPicture { Captions(size: proxy.size, raised: chromeVisible && isCinema) }
                touchLayer(proxy.size)
                // Above the touch layer, or its buttons couldn't be pressed.
                if !hasPicture { Waiting(isCinema: isCinema, panel: $panel) }
                feedback
                if screening.isInPiP {
                    Label("Playing in Picture in Picture", systemImage: "pip").font(.callout).foregroundStyle(.secondary)
                }
                if chromeVisible {
                    PlayerChrome(isCinema: isCinema, insets: insets, panel: $panel, isScrubbing: $isScrubbing)
                        .transition(.opacity)
                }
                Offers(isCinema: isCinema, raised: chromeVisible, insets: insets)
                if playback.isBuffering { Stalled() }
            }
        }
        .animation(.easeInOut(duration: 0.22), value: chromeVisible)
        .animation(.easeInOut(duration: 0.3), value: hasPicture)
        .onChange(of: isHolding) { _, held in screening.hold(held) }
        .onChange(of: screening.showsChrome) { scheduleHide() }
        .onChange(of: screening.isPlaying) { scheduleHide() }
        .onChange(of: isScrubbing) { scheduleHide() }
        .onChange(of: hasPicture) { scheduleHide() }
        .sensoryFeedback(.impact(weight: .light), trigger: burst)
        .sensoryFeedback(.impact(flexibility: .rigid), trigger: isHolding)
        .sensoryFeedback(.impact(weight: .medium), trigger: screening.fills)
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard screening.showsChrome, screening.isPlaying, hasPicture, !isScrubbing else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            screening.showsChrome = false
        }
    }

    // MARK: Touch

    private func touchLayer(_ size: CGSize) -> some View {
        Color.clear
            .contentShape(.rect)
            .gesture(SpatialTapGesture(count: 2).onEnded { jump(at: $0.location.x, width: size.width) }
                .exclusively(before: SpatialTapGesture().onEnded { tap in
                    // Once a run of taps has begun, each one more is ten seconds more.
                    if burst != nil { jump(at: tap.location.x, width: size.width) } else { screening.showsChrome.toggle() }
                }))
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.35, maximumDistance: 12).sequenced(before: DragGesture(minimumDistance: 0))
                .updating($isHolding) { value, held, _ in if case .second(true, _) = value { held = true } })
            .simultaneousGesture(MagnifyGesture().onEnded { value in
                guard isCinema else { return }
                withAnimation(.smooth) { screening.fills = value.magnification > 1 }
            })
            .simultaneousGesture(DragGesture(minimumDistance: 16).onChanged { drag($0, in: size) }.onEnded { finish($0) })
            .accessibilityHidden(true)
    }

    private func jump(at x: CGFloat, width: CGFloat) {
        guard hasPicture else { return }
        // The middle is left alone: a double tap there means neither way.
        guard x < width * 0.4 || x > width * 0.6 else { screening.toggle(); return }
        let forward = x > width / 2
        screening.skip(forward ? 10 : -10)
        withAnimation(.snappy(duration: 0.2)) {
            burst = Burst(forward: forward, count: burst?.forward == forward ? (burst?.count ?? 0) + 1 : 1)
        }
        burstTask?.cancel()
        burstTask = Task {
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { burst = nil }
        }
    }

    private func drag(_ value: DragGesture.Value, in size: CGSize) {
        guard !isHolding else { return }
        if dragMode == nil {
            let vertical = abs(value.translation.height) > abs(value.translation.width) * 1.3
            // The very top and bottom belong to Notification Centre and the Home gesture.
            let clear = !isCinema || (value.startLocation.y > 30 && value.startLocation.y < size.height - 30)
            if !vertical || !clear { dragMode = .ignored }
            else if !isCinema || (value.startLocation.x > size.width * 0.33 && value.startLocation.x < size.width * 0.67) {
                dragMode = value.translation.height > 0 ? .pull : .ignored
            } else {
                dragMode = value.startLocation.x < size.width / 2 ? .brightness : .volume
                levelStart = dragMode == .volume ? screening.volume : screening.brightness
            }
        }
        switch dragMode {
        case .pull: pull = max(0, value.translation.height)
        case .brightness, .volume:
            let next = min(1, max(0, (levelStart ?? 0.5) - value.translation.height / (size.height * 0.8)))
            if dragMode == .volume { screening.volume = next } else { screening.brightness = next }
            level = Level(isVolume: dragMode == .volume, value: next)
        default: break
        }
    }

    private func finish(_ value: DragGesture.Value) {
        if dragMode == .pull {
            if value.translation.height > 110 || value.predictedEndTranslation.height > 320 {
                screening.collapse()
            } else {
                withAnimation(.spring(duration: 0.35, bounce: 0.2)) { pull = 0 }
            }
        }
        dragMode = nil
        withAnimation(.easeOut(duration: 0.3).delay(0.3)) { level = nil }
    }

    @ViewBuilder private var feedback: some View {
        if let burst {
            HStack {
                if burst.forward { Spacer() }
                VStack(spacing: 6) {
                    Image(systemName: burst.forward ? "forward.fill" : "backward.fill").symbolEffect(.bounce, value: burst.count)
                    Text("\(burst.count * 10) seconds").contentTransition(.numericText(value: Double(burst.count)))
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .padding(22)
                .glassEffect(.regular, in: .rect(cornerRadius: 30))
                .padding(.horizontal, isCinema ? 90 : 26)
                if !burst.forward { Spacer() }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
            .allowsHitTesting(false)
        }
        if let level {
            HStack(spacing: 12) {
                Image(systemName: level.isVolume ? "speaker.wave.3.fill" : "sun.max.fill", variableValue: level.value)
                ProgressView(value: level.value).frame(width: 130).tint(.white)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .capsule)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 26)
            .allowsHitTesting(false)
        }
        if isHolding {
            Label("2x", systemImage: "forward.fill")
                .font(.callout.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: .capsule)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 26)
                .allowsHitTesting(false)
        }
    }
}

// MARK: Before and between pictures

/// While the film is found: its own artwork, and words only once the wait is long enough to need
/// them. Which source is being asked is nobody's concern unless it fails.
private struct Waiting: View {
    let isCinema: Bool
    @Binding var panel: PlayerPanel.Kind?
    @Environment(AppModel.self) private var app
    @State private var since = Date.now

    var body: some View {
        let playback = app.playback
        ZStack {
            Artwork(path: playback.episode?.stillPath ?? playback.title?.backdropPath, kind: .backdrop, width: 800)
                .overlay(.black.opacity(0.55))
                .blur(radius: 10, opaque: true)
                .allowsHitTesting(false)
            VStack(spacing: 14) {
                if isCinema, let title = playback.title { Lettering(name: title.name, details: playback.details) }
                if case .failed(let message) = playback.phase {
                    Text(message).font(.subheadline).multilineTextAlignment(.center)
                    HStack {
                        Button("Try Again") { playback.searchAgain() }
                        if !playback.sources.isEmpty { Button("Choose a Stream") { panel = .streams } }
                    }
                    .quietButton()
                } else if !app.settings.startsAutomatically, !playback.sources.isEmpty {
                    Button("Choose a Stream") { panel = .streams }.mainButton()
                } else {
                    ProgressView().controlSize(.large).tint(.white)
                    TimelineView(.periodic(from: since, by: 1)) { context in
                        let waited = context.date.timeIntervalSince(since)
                        Text(waited < 4 ? " " : waited < 15 ? "Getting it ready" : "Almost there. This one is taking a little longer.")
                            .font(.footnote).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 40)
        }
        .clipped()
        .onChange(of: playback.windowRequests) { since = .now }
    }
}

private struct Stalled: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let since = app.playback.bufferingSince {
            TimelineView(.periodic(from: since, by: 1)) { context in
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(.white)
                    if context.date.timeIntervalSince(since) >= 10 {
                        Button("Try Another Stream") { app.playback.tryAnotherStream() }.quietButton()
                    }
                }
                .padding(18)
                .glassEffect(.regular, in: .rect(cornerRadius: 28))
            }
        }
    }
}

private struct Captions: View {
    let size: CGSize
    let raised: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        if let text = app.playback.cueText {
            CaptionLine(text: text, height: size.height)
                .padding(.horizontal, 24)
                .padding(.bottom, raised ? 104 : size.height * 0.06)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .animation(.smooth(duration: 0.3), value: raised)
                .allowsHitTesting(false)
        }
    }
}

struct CaptionLine: View {
    let text: String
    let height: CGFloat
    @Environment(AppModel.self) private var app

    var body: some View {
        let settings = app.settings
        Text(text)
            .font(.system(size: max(13, height * settings.subtitleSize.fraction * 1.25), weight: .semibold))
            .foregroundStyle(settings.subtitleColor.color)
            .multilineTextAlignment(.center)
            .shadow(color: .black.opacity(settings.subtitleBackground == .none ? 0.9 : 0), radius: 2, y: 1)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(.black.opacity(settings.subtitleBackground.opacity), in: .rect(cornerRadius: 7))
    }
}

/// Skip Intro, and the next episode as this one ends.
private struct Offers: View {
    let isCinema: Bool
    let raised: Bool
    let insets: EdgeInsets
    @Environment(AppModel.self) private var app

    var body: some View {
        let playback = app.playback
        Group {
            if let next = playback.nextEpisode, playback.countdown != nil || playback.showsUpNext {
                HStack(spacing: 12) {
                    if isCinema {
                        Artwork(path: next.stillPath, kind: .still, width: 110).frame(width: 104, height: 58).clipShape(.rect(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playback.countdown.map { "Next in \($0)" } ?? "Up next").font(.caption).foregroundStyle(.secondary)
                            .contentTransition(.numericText(countsDown: true))
                        Text("E\(next.number)  \(next.name)").font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                    Button("Play", systemImage: "play.fill") { playback.playNextEpisode() }.labelStyle(.iconOnly).mainButton()
                    if playback.countdown != nil {
                        Button("Cancel", systemImage: "xmark") { playback.cancelCountdown() }.labelStyle(.iconOnly).quietButton()
                    }
                }
                .padding(10)
                .frame(maxWidth: 380)
                .fixedSize(horizontal: true, vertical: true)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
            } else if let segment = playback.activeSkip {
                Button { playback.skip(segment) } label: {
                    Label(segment.kind == .intro ? "Skip Intro" : segment.kind == .recap ? "Skip Recap" : "Skip Credits", systemImage: "forward.end.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .quietButton()
            }
        }
        .foregroundStyle(.white)
        .padding(.trailing, max(16, insets.trailing))
        .padding(.bottom, raised ? (isCinema ? 118 : 62) : 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(.smooth, value: raised)
        .animation(.smooth, value: playback.activeSkip)
        .animation(.smooth, value: playback.showsUpNext)
    }
}

// MARK: Controls

private struct PlayerChrome: View {
    let isCinema: Bool
    let insets: EdgeInsets
    @Binding var panel: PlayerPanel.Kind?
    @Binding var isScrubbing: Bool
    @Environment(AppModel.self) private var app
    @Environment(Screening.self) private var screening

    var body: some View {
        let playback = app.playback
        ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.6), location: 0), .init(color: .black.opacity(0.12), location: 0.35),
                                   .init(color: .black.opacity(0.12), location: 0.6), .init(color: .black.opacity(0.7), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack {
                top
                Spacer()
                bottom
            }
            .padding(.leading, max(12, insets.leading))
            .padding(.trailing, max(12, insets.trailing))
            .padding(.top, isCinema ? max(14, insets.top) : 8)
            .padding(.bottom, isCinema ? max(14, insets.bottom) : 4)
            if playback.phase == .playing, !isScrubbing {
                GlassEffectContainer(spacing: 20) {
                    HStack(spacing: isCinema ? 44 : 28) {
                        round("gobackward.10", "Back 10 seconds", size: isCinema ? 54 : 44) { screening.skip(-10) }
                        round(screening.isPlaying ? "pause.fill" : "play.fill", screening.isPlaying ? "Pause" : "Play", size: isCinema ? 76 : 58) { screening.toggle() }
                        round("goforward.10", "Ahead 10 seconds", size: isCinema ? 54 : 44) { screening.skip(10) }
                    }
                }
                .opacity(playback.isBuffering ? 0 : 1)
            }
        }
        .foregroundStyle(.white)
    }

    private func round(_ symbol: String, _ label: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.clear.interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    private var top: some View {
        HStack(spacing: 10) {
            round("chevron.down", "Put away", size: 40) { screening.collapse() }
            if isCinema {
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.playback.title?.name ?? "").font(.headline)
                    if let line = app.playback.episodeLine { Text(line).font(.caption).foregroundStyle(.white.opacity(0.75)) }
                }
                .lineLimit(1)
            }
            Spacer()
            AirPlayButton().frame(width: 40, height: 40).glassEffect(.clear.interactive(), in: .circle).accessibilityLabel("AirPlay")
            if screening.canPiP { round("pip.enter", "Picture in Picture", size: 40) { screening.togglePiP() } }
            PlayerMenu(panel: $panel)
        }
    }

    private var bottom: some View {
        VStack(spacing: isCinema ? 10 : 2) {
            HStack(spacing: 10) {
                Scrubber(isScrubbing: $isScrubbing)
                if !isCinema, UIDevice.current.userInterfaceIdiom == .phone { round("arrow.up.left.and.arrow.down.right", "Full screen", size: 36) { screening.toggleRotation() } }
            }
            if isCinema {
                HStack(spacing: 10) {
                    chip("Sound & Subtitles", "captions.bubble") { panel = .sound }
                    chip("Quality", "slider.horizontal.3") { panel = .streams }
                    if app.playback.title?.kind == .tv { chip("Episodes", "rectangle.stack") { panel = .episodes } }
                    Spacer()
                    if app.playback.nextEpisode != nil { chip("Next", "forward.end.fill") { app.playback.playNextEpisode() } }
                    if UIDevice.current.userInterfaceIdiom == .phone {
                        round("arrow.down.right.and.arrow.up.left", "Leave full screen", size: 38) { screening.toggleRotation() }
                    }
                }
            }
        }
    }

    private func chip(_ text: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.smooth, action) } label: {
            Label(text, systemImage: symbol).font(.footnote.weight(.semibold)).padding(.horizontal, 14).frame(height: 38)
        }
        .buttonStyle(.plain)
        .glassEffect(.clear.interactive(), in: .capsule)
    }
}

private struct PlayerMenu: View {
    @Binding var panel: PlayerPanel.Kind?
    @Environment(AppModel.self) private var app
    @Environment(Screening.self) private var screening

    var body: some View {
        let playback = app.playback
        Menu {
            Picker("Speed", systemImage: "gauge.with.needle", selection: Binding { screening.speed } set: { screening.setSpeed($0) }) {
                ForEach([0.5, 0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { Text($0 == 1 ? "Normal" : "\($0.formatted())x").tag($0) }
            }
            .pickerStyle(.menu)
            Menu("Sleep Timer", systemImage: playback.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill") {
                ForEach(PlaybackModel.sleepMinutes, id: \.self) { minutes in Button("\(minutes) Minutes") { playback.sleep(after: minutes) } }
                Button(playback.title?.kind == .tv ? "End of Episode" : "End of Film") { playback.sleepAtEnd() }
                if playback.sleepTimer != nil { Button("Turn Off", role: .destructive) { playback.cancelSleepTimer() } }
            }
            Divider()
            Button("Try Another Stream", systemImage: "arrow.triangle.2.circlepath") { playback.tryAnotherStream() }.disabled(playback.current == nil)
            Button("Search Again", systemImage: "magnifyingglass") { playback.searchAgain() }
            Button("Stop", systemImage: "stop.fill", role: .destructive) { playback.stop() }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 40, height: 40).contentShape(.circle)
        }
        .glassEffect(.clear.interactive(), in: .circle)
        .accessibilityLabel("More")
    }
}

/// The timeline. Sliding the finger up and away from it slows it down, for finding one moment in
/// a three-hour film with a thumb.
private struct Scrubber: View {
    @Binding var isScrubbing: Bool
    @Environment(Screening.self) private var screening
    @State private var target: Double = 0
    @State private var lastX: CGFloat = 0
    @State private var pace: Double = 1

    var body: some View {
        let shown = isScrubbing ? target : screening.seconds
        let duration = max(screening.duration, 1)
        VStack(spacing: 5) {
            if isScrubbing {
                Text(pace == 1 ? "Slide up for finer control" : pace == 0.5 ? "Half speed" : pace == 0.25 ? "Quarter speed" : "Fine")
                    .font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.7))
            }
            HStack(spacing: 10) {
                Text(Format.clock(shown))
                GeometryReader { proxy in
                    let width = proxy.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        Capsule().fill(.white.opacity(0.28)).frame(width: width * min(1, screening.buffered / duration))
                        Capsule().fill(.white).frame(width: width * min(1, shown / duration))
                    }
                    .frame(height: isScrubbing ? 12 : 6)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect.inset(by: -12))
                    .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value in
                        if !isScrubbing {
                            isScrubbing = true
                            target = screening.seconds
                            lastX = value.startLocation.x
                        }
                        let away = -value.location.y
                        pace = away < 50 ? 1 : away < 110 ? 0.5 : away < 170 ? 0.25 : 0.1
                        target = min(duration, max(0, target + (value.location.x - lastX) / width * duration * pace))
                        lastX = value.location.x
                    }.onEnded { value in
                        // A tap, rather than a drag, goes to where it landed.
                        if abs(value.translation.width) < 3, abs(value.translation.height) < 3 { target = value.location.x / width * duration }
                        screening.seek(to: target)
                        isScrubbing = false
                    })
                }
                .frame(height: 26)
                Text("-" + Format.clock(duration - shown))
            }
            .font(.caption.weight(.medium).monospacedDigit())
        }
        .animation(.snappy(duration: 0.2), value: isScrubbing)
        .sensoryFeedback(.selection, trigger: pace)
        .sensoryFeedback(.impact(weight: .light), trigger: isScrubbing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(Format.clock(shown)) of \(Format.clock(duration))")
        .accessibilityAdjustableAction { screening.skip($0 == .increment ? 30 : -30) }
    }
}
