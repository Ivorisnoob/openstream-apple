import OpenStreamCore
import SwiftUI

/// Tonight on the Mac: the dial beside a hand of posters, lit by the one in front.
struct TonightView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @AppStorage("openstream.tonight.minutes") private var minutes = 100
    @AppStorage("openstream.tonight.kind") private var kind = TonightModel.Kind.films
    @FocusState private var dialFocused: Bool

    private var model: TonightModel { app.tonight }

    var body: some View {
        @Bindable var model = app.tonight
        // A title hidden from its menu leaves the hand as it leaves every shelf.
        let hand = app.library.visible(model.hand)
        let title = hand.first { $0.ref == model.front } ?? hand.first
        let tint = Tints.shared[title?.posterPath] ?? .neutral
        GeometryReader { page in
            let isWide = page.size.width >= 860
            let card = isWide ? min(216, max(170, page.size.height * 0.27)) : 164
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 36)) : AnyLayout(VStackLayout(spacing: 24))
            ScrollView {
                layout {
                    dial(tint.accent(scheme))
                        .frame(width: isWide ? 290 : 220, height: isWide ? 290 : 220)
                    VStack(spacing: 22) {
                        deck(hand, card: card, front: $model.front)
                            .frame(height: card * 1.5 + 44)
                        if let title, model.isDealt {
                            TonightCaption(title: title, facts: facts(title), tint: tint)
                                .id(title.ref)
                                .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .animation(.easeOut(duration: 0.2), value: title?.ref)
                    // The hand on the table while another is found.
                    .opacity(model.isLoading && model.isDealt ? 0.5 : 1)
                    .animation(.easeOut(duration: 0.25), value: model.isLoading)
                }
                .padding(.horizontal, Layout.gutter)
                .padding(.vertical, 24)
                .frame(maxWidth: 1280)
                .frame(maxWidth: .infinity, minHeight: page.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .filmLit(title?.backdropPath ?? title?.posterPath)
        .navigationTitle("Tonight")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $kind) {
                    ForEach(TonightModel.Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItem {
                Button("Deal Again", systemImage: "shuffle") { model.dealAgain(app: app) }
                    .help("Deal Again (⌘R)")
            }
        }
        .onChange(of: minutes) { deal() }
        .onChange(of: kind) { deal() }
        .task { if model.hand.isEmpty { deal() } }
        .task(id: title?.posterPath) { await Tints.shared.load(title?.posterPath) }
    }

    private func deal() {
        model.deal(minutes: minutes, kind: kind, app: app, animated: !reduceMotion)
    }

    private func dial(_ accent: Color) -> some View {
        TimeDial(minutes: $minutes, length: Self.length(minutes), accent: accent)
            .simultaneousGesture(TapGesture().onEnded { dialFocused = true })
            .focusable(interactions: .edit)
            .focused($dialFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .rightArrow, .downArrow, .leftArrow]) { press in
                let later = press.key == .upArrow || press.key == .rightArrow
                minutes = TimeDial.clamped(minutes + (later ? 5 : -5))
                return .handled
            }
            .pointerStyle(.grabIdle)
            .help("Turn the dial to the time you have")
    }

    @ViewBuilder
    private func deck(_ hand: [TitleSummary], card: CGFloat, front: Binding<TitleRef?>) -> some View {
        if let error = model.error {
            LoadFailedView(message: error) { deal() }
        } else if hand.isEmpty, !model.isLoading, model.dealt > 0 {
            ContentUnavailableView(kind == .unfinished ? "Nothing to Finish" : "Nothing That Short", systemImage: "hourglass",
                                   description: Text(kind == .unfinished ? "Nothing you've started ends in this time."
                                       : "Give yourself a little longer."))
        } else if hand.isEmpty {
            ProgressView()
        } else {
            CardFan(titles: hand, isDealt: model.isDealt, card: card, front: front)
        }
    }

    /// "2024 · 1 hr, 38 min · 12 min to spare · ★ 7.4"; what's to spare follows the dial.
    private func facts(_ title: TitleSummary) -> String {
        var parts: [String] = []
        if let year = title.year { parts.append(String(year)) }
        if let runtime = model.runtimes[title.ref], runtime > 0 {
            let length = Self.length(runtime)
            switch model.kind {
            case .unfinished:
                parts.append("\(length) left")
            case .episodes where minutes / runtime > 1:
                parts += ["\(length) each", "time for \(minutes / runtime)"]
            default:
                parts.append(length)
                if minutes > runtime { parts.append("\(Self.length(minutes - runtime)) to spare") }
            }
        }
        if title.rating > 0 { parts.append("★ " + title.rating.formatted(.number.precision(.fractionLength(1)))) }
        return parts.joined(separator: " · ")
    }

    private static func length(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

/// The front card's name, how it fits, and what to do with it.
private struct TonightCaption: View {
    let title: TitleSummary
    let facts: String
    let tint: Tint
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 8) {
            Text(title.name)
                .font(.title.bold())
                .lineLimit(1)
            Text(facts)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text(title.overview)
                .lineLimit(3, reservesSpace: true)
                .frame(maxWidth: 520)
            HStack(spacing: 12) {
                Button { app.playback.play(title) } label: {
                    Label("Play", systemImage: "play.fill")
                        .font(.headline)
                        .frame(minWidth: 110, minHeight: 22)
                }
                .buttonStyle(.glassProminent)
                .tint(tint.fill)
                .controlSize(.large)
                WatchlistButton(title: title)
                NavigationLink(value: Route.title(title)) {
                    Label("Details", systemImage: "info.circle")
                        .labelStyle(.iconOnly)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .help("Details")
            }
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
    }
}

/// Posters held like a hand of cards. Drag them, swipe on a trackpad or use the arrow keys to
/// riffle through; click one to bring it forward, and the front one to open it.
private struct CardFan: View {
    let titles: [TitleSummary]
    let isDealt: Bool
    let card: CGFloat
    @Binding var front: TitleRef?
    /// Where the hand is while it's moved, in cards; at rest it's the front card's place.
    @State private var moving: Moving?
    @FocusState private var focused: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Moving { var from: Double, position: Double }

    private var step: CGFloat { card * 0.55 }
    private var frontIndex: Int { titles.firstIndex { $0.ref == front } ?? 0 }
    private var position: Double { moving?.position ?? Double(frontIndex) }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                // The gaps between the cards can be dragged too.
                Color.clear.contentShape(.rect).zIndex(-100)
                ForEach(Array(titles.enumerated()), id: \.element.ref) { index, title in
                    poster(title, index: index, distance: Double(index) - position, width: proxy.size.width)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        // Takes over from the card under the pointer once it moves, so letting go isn't a click.
        .highPriorityGesture(DragGesture(minimumDistance: 5)
            .onChanged { move($0.translation.width) }
            .onEnded { settle($0.predictedEndTranslation.width) })
        .background { SidewaysScroll(moved: move, ended: settle) }
        .pointerStyle(moving == nil ? nil : .grabActive)
        .focusable(interactions: .edit)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            bring(frontIndex + (press.key == .rightArrow ? 1 : -1))
            return .handled
        }
        .onKeyPress(.return) {
            app.open(.title(titles[frontIndex]))
            return .handled
        }
    }

    private func poster(_ title: TitleSummary, index: Int, distance: Double, width: CGFloat) -> some View {
        // Cards sit on a wide circle, as they would pivot in a hand, and go before they'd reach the dial.
        let angle = Angle.degrees(isDealt ? distance * 8 : 0), radius = card * 3.25
        let reach = min(3.4, (width - card) / 2 / step)
        return Button {
            focused = true
            if index == frontIndex { app.open(.title(title)) } else { bring(index) }
        } label: {
            CardArtwork(aspectRatio: 2 / 3, cornerRadius: 16) {
                Artwork(path: title.posterPath, kind: .poster, width: card, placeholderSymbol: "film")
            }
            .frame(width: card)
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu { TitleMenuItems(title: title) }
        .help(title.name)
        .accessibilityLabel(title.name)
        .scaleEffect(isDealt ? 1 - min(3, abs(distance)) * 0.07 : 0.7)
        .rotationEffect(angle)
        .offset(x: sin(angle.radians) * radius, y: isDealt ? (1 - cos(angle.radians)) * radius : card * 0.5)
        .opacity(isDealt ? min(1, max(0, (reach + 0.6 - abs(distance)) / 0.6)) : 0)
        .zIndex(-abs(distance))
        .animation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.25).delay(isDealt ? Double(index) * 0.035 : 0), value: isDealt)
    }

    /// Follows the hand; the card nearest the middle is the front one all the while.
    private func move(_ translation: CGFloat) {
        let from = moving?.from ?? Double(frontIndex)
        let position = min(Double(titles.count) - 0.6, max(-0.4, from - translation / step))
        moving = Moving(from: from, position: position)
        let nearest = titles[min(titles.count - 1, max(0, Int(position.rounded())))].ref
        if nearest != front { front = nearest }
    }

    /// Lets go, carried on by as much as it was thrown.
    private func settle(_ translation: CGFloat) {
        guard let from = moving?.from else { return }
        bring(Int((from - translation / step).rounded()))
    }

    private func bring(_ index: Int) {
        guard !titles.isEmpty else { return }
        withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.15)) {
            front = titles[min(titles.count - 1, max(0, index))].ref
            moving = nil
        }
    }
}

/// Sideways swipes over a view, from a trackpad, a Magic Mouse or a wheel with Shift. SwiftUI only
/// gives those to scroll views, and up and down has to go on scrolling the page.
private struct SidewaysScroll: NSViewRepresentable {
    let moved: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) {
        view.moved = moved
        view.ended = ended
    }

    final class Catcher: NSView {
        var moved: (CGFloat) -> Void = { _ in }
        var ended: (CGFloat) -> Void = { _ in }
        private var monitor: Any?
        private var total = CGSize.zero
        /// The last movement before the fingers lifted; the event that says so carries none.
        private var speed: CGFloat = 0
        /// Whether the swipe under way is ours, once it has gone far enough to tell.
        private var isSideways: Bool?

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.takes(event) == true ? nil : event
            }
        }

        private func takes(_ event: NSEvent) -> Bool {
            // What a swipe leaves behind belongs to whoever had the swipe.
            if event.momentumPhase != [] { return isSideways == true }
            let isOver = event.window === window && bounds.contains(convert(event.locationInWindow, from: nil))
            if event.phase == [] {
                // A wheel: one card a notch.
                guard isOver, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return false }
                moved(0)
                ended(event.scrollingDeltaX > 0 ? 100 : -100)
                return true
            }
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                total = .zero
                speed = 0
                isSideways = isOver ? nil : false
            }
            guard isSideways != false else { return false }
            total.width += event.scrollingDeltaX
            total.height += event.scrollingDeltaY
            if isSideways == nil, hypot(total.width, total.height) > 4 { isSideways = abs(total.width) > abs(total.height) }
            guard isSideways == true else { return false }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                ended(total.width + speed * 8)
            } else {
                speed = event.scrollingDeltaX
                moved(total.width)
            }
            return true
        }
    }
}
