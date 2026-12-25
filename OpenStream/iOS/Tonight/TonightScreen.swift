import Observation
import OpenStreamCore
import SwiftUI
import UIKit

/// Tonight: say how long you have by turning a dial, and be dealt a hand of things that fit.
///
/// Choosing by time is the question people really ask ("it's half past ten, what can we finish?")
/// and a poster wall can't answer it.
@Observable
final class TonightModel {
    enum Kind: String, CaseIterable, Identifiable {
        case films = "Films", episodes = "Episodes", unfinished = "Unfinished"
        var id: Self { self }
    }

    private(set) var hand: [TitleSummary] = []
    private(set) var runtimes: [TitleRef: Int] = [:]
    private(set) var isDealt = false
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var dealt = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func deal(minutes: Int, kind: Kind, app: AppModel, shuffled: Bool = false, animated: Bool) {
        task?.cancel()
        task = Task {
            // The dial passes many values on its way; only the one it rests on is looked up.
            try? await Task.sleep(for: .milliseconds(shuffled ? 0 : 320))
            guard !Task.isCancelled else { return }
            withAnimation(animated ? .spring(duration: 0.35) : nil) { isDealt = false }
            isLoading = true
            error = nil
            // Unfinished keeps what's left here, the others the whole length.
            runtimes = [:]
            do {
                let found = try await find(minutes: minutes, kind: kind, app: app, shuffled: shuffled)
                if animated { try await Task.sleep(for: .milliseconds(260)) }
                try Task.checkCancellation()
                hand = Array(found.prefix(11))
                isLoading = false
                withAnimation(animated ? .spring(duration: 0.6, bounce: 0.25) : nil) { isDealt = true }
                dealt += 1
                await readRuntimes(app.tmdb)
            } catch is CancellationError {
            } catch let failure {
                guard !Task.isCancelled else { return }
                hand = []
                isLoading = false
                error = failure.friendlyMessage
            }
        }
    }

    private func find(minutes: Int, kind: Kind, app: AppModel, shuffled: Bool) async throws -> [TitleSummary] {
        let library = app.library
        if kind == .unfinished {
            let items = library.continueWatching.filter { item in
                item.position.duration > 0 && (item.position.duration - item.position.seconds) / 60 <= Double(minutes)
            }
            for item in items { runtimes[item.title.ref] = Int((item.position.duration - item.position.seconds) / 60) }
            return shuffled ? items.map(\.title).shuffled() : items.map(\.title)
        }
        let media: MediaKind = kind == .films ? .movie : .tv
        // Close to the time there is: a short film in a long evening isn't what was asked for.
        let floor = kind == .films ? max(60, minutes - 30) : max(5, min(minutes, 60) - 25)
        let filters = ["with_runtime.lte": String(max(minutes, floor)), "with_runtime.gte": String(floor), "sort_by": "popularity.desc",
                       "vote_count.gte": kind == .films ? "400" : "150", "vote_average.gte": "6.3"]
        let page = shuffled ? Int.random(in: 1...5) : 1
        var titles = try await app.tmdb.titles(.discover(media, filters), page: page)
        if titles.isEmpty, page > 1 { titles = try await app.tmdb.titles(.discover(media, filters)) }
        let fresh = library.visible(titles).filter { $0.posterPath != nil && !library.isWatched($0.ref) }
        return shuffled ? fresh.shuffled() : fresh
    }

    private func readRuntimes(_ tmdb: TMDB) async {
        for title in hand where runtimes[title.ref] == nil {
            guard !Task.isCancelled else { return }
            if let runtime = try? await tmdb.details(title.ref).runtime { runtimes[title.ref] = runtime }
        }
    }
}

struct TonightScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Stage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("openstream.tonight.minutes") private var minutes = 100
    @AppStorage("openstream.tonight.kind") private var kind = TonightModel.Kind.films
    @State private var model = TonightModel()
    @State private var front = 0

    private var frontTitle: TitleSummary? { model.hand.indices.contains(front) ? model.hand[front] : nil }

    var body: some View {
        ScrollView {
            let layout = sizeClass == .regular ? AnyLayout(HStackLayout(spacing: 40)) : AnyLayout(VStackLayout(spacing: 18))
            VStack(spacing: 18) {
                Picker("Kind", selection: $kind) {
                    ForEach(TonightModel.Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
                layout {
                    TimeDial(minutes: $minutes, tint: Tints.shared[frontTitle?.posterPath])
                        .frame(width: 250, height: 250)
                    VStack(spacing: 12) {
                        deck.frame(height: 292)
                        caption
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, Metrics.margin)
            .padding(.vertical, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollClipDisabled()
        .background { TintWash(tint: Tints.shared[frontTitle?.posterPath], height: 1) }
        .navigationTitle("Tonight")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Deal Again", systemImage: "shuffle") { deal(shuffled: true) }
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: model.dealt)
        .onChange(of: minutes) { deal() }
        .onChange(of: kind) { deal() }
        .onChange(of: model.dealt) { front = 0 }
        .onChange(of: stage.tonightMinutes, initial: true) { _, asked in
            guard let asked else { return }
            minutes = min(240, max(20, asked))
            stage.tonightMinutes = nil
        }
        .task { if model.hand.isEmpty { deal() } }
        .task(id: frontTitle?.posterPath) { await Tints.shared.load(frontTitle?.posterPath) }
    }

    private func deal(shuffled: Bool = false) {
        model.deal(minutes: minutes, kind: kind, app: app, shuffled: shuffled, animated: !reduceMotion)
    }

    @ViewBuilder private var deck: some View {
        if let error = model.error {
            LoadFailedView(message: error) { deal() }
        } else if model.hand.isEmpty, !model.isLoading, model.dealt > 0 {
            ContentUnavailableView(kind == .unfinished ? "Nothing to Finish" : "Nothing That Short", systemImage: "hourglass",
                                   description: Text(kind == .unfinished ? "Nothing you've started ends in this time." : "Give yourself a little longer."))
        } else {
            CardFan(titles: model.hand, isDealt: model.isDealt, front: $front)
        }
    }

    @ViewBuilder private var caption: some View {
        if let title = frontTitle, model.isDealt {
            VStack(spacing: 12) {
                VStack(spacing: 3) {
                    Text(title.name).font(.title3.bold()).lineLimit(1)
                    Text(spare(title)).font(.footnote).foregroundStyle(.secondary).contentTransition(.numericText())
                }
                Button { app.playback.play(title) } label: {
                    Label("Play", systemImage: "play.fill").font(.headline).frame(width: 150, height: 28)
                }
                .mainButton(Tints.shared[title.posterPath])
            }
            .multilineTextAlignment(.center)
            .transition(.opacity)
            .id(title.ref)
        }
    }

    private func spare(_ title: TitleSummary) -> String {
        guard let runtime = model.runtimes[title.ref] else { return title.facts }
        let length = Format.minutes(Double(runtime) * 60)
        let left = minutes - runtime
        if kind == .unfinished { return "\(length) left to watch" }
        if kind == .episodes, runtime > 0, minutes / runtime > 1 { return "\(length) each, time for \(minutes / runtime)" }
        return left > 0 ? "\(length), with \(left) min to spare" : length
    }
}

/// A 270-degree dial from 20 minutes to four hours, ticking every five. It says when you'd be done.
private struct TimeDial: View {
    @Binding var minutes: Int
    let tint: Tint?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let range = 20...240
    private var fraction: Double { Double(minutes - 20) / 220 }

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height), radius = side / 2 - 16
            let accent = (tint ?? .neutral).accent(scheme)
            ZStack {
                ticks(radius: radius - 24, accent: accent)
                Circle().inset(by: 16).trim(from: 0, to: 0.75)
                    .stroke(.primary.opacity(0.1), style: StrokeStyle(lineWidth: 24, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().inset(by: 16).trim(from: 0, to: max(0.001, 0.75 * fraction))
                    .stroke(AngularGradient(colors: [accent.opacity(0.35), accent], center: .center, startAngle: .zero, endAngle: .degrees(270 * max(0.05, fraction))),
                            style: StrokeStyle(lineWidth: 24, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle().fill(.white).frame(width: 34, height: 34)
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                    .offset(x: radius)
                    .rotationEffect(.degrees(135 + 270 * fraction))
                VStack(spacing: 2) {
                    Text("I have").font(.footnote).foregroundStyle(.secondary)
                    Text(Format.minutes(Double(minutes) * 60))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .contentTransition(.numericText(value: Double(minutes)))
                        .minimumScaleFactor(0.6)
                    // The end moves with the clock even when the dial doesn't.
                    TimelineView(.everyMinute) { context in
                        Text("done by \(context.date.addingTimeInterval(Double(minutes) * 60).formatted(date: .omitted, time: .shortened))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .lineLimit(1)
                .frame(width: side * 0.58)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Circle())
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { turn($0.location, in: proxy.size) })
        }
        .animation(.snappy(duration: 0.2), value: minutes)
        .sensoryFeedback(.selection, trigger: minutes)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Time you have")
        .accessibilityValue(Format.minutes(Double(minutes) * 60))
        .accessibilityAdjustableAction { direction in
            minutes = min(240, max(20, minutes + (direction == .increment ? 10 : -10)))
        }
    }

    private func ticks(radius: CGFloat, accent: Color) -> some View {
        ForEach(0..<45, id: \.self) { index in
            let isHour = (20 + index * 5) % 60 == 0
            Capsule()
                .fill(Double(index) / 44 <= fraction ? AnyShapeStyle(accent) : AnyShapeStyle(.primary.opacity(0.2)))
                .frame(width: isHour ? 10 : 5, height: 2)
                .offset(x: radius)
                .rotationEffect(.degrees(135 + 270 * Double(index) / 44))
        }
    }

    private func turn(_ point: CGPoint, in size: CGSize) {
        let dx = point.x - size.width / 2, dy = point.y - size.height / 2
        guard hypot(dx, dy) > 34 else { return }
        var degrees = atan2(dy, dx) * 180 / .pi - 135
        while degrees < 0 { degrees += 360 }
        // In the gap at the foot, the nearer end is meant.
        let share = degrees > 270 ? (degrees > 315 ? 0 : 1) : degrees / 270
        let value = 20 + Int((share * 44).rounded()) * 5
        // Crossing the gap would leap from four hours to twenty minutes under the finger.
        guard abs(value - minutes) < 150 else { return }
        if value != minutes { minutes = value }
    }
}

/// Posters held like a hand of cards: slide to riffle through them, tap the front one to open it.
private struct CardFan: View {
    let titles: [TitleSummary]
    let isDealt: Bool
    @Binding var front: Int
    @Environment(AppModel.self) private var app
    @Environment(Stage.self) private var stage
    @Environment(\.zoomSpace) private var space
    @State private var drag: CGFloat = 0

    var body: some View {
        let position = max(-0.4, min(Double(max(titles.count, 1)) - 0.6, Double(front) - drag / 95))
        ZStack {
            ForEach(Array(titles.enumerated()), id: \.element.id) { index, title in
                card(title, index: index, distance: Double(index) - position)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .gesture(SidewaysPan(changed: { drag = $0 }, ended: { translation, velocity in
            let moved = Int((-(translation + velocity * 0.15) / 95).rounded())
            withAnimation(.spring(duration: 0.4, bounce: 0.2)) {
                front = max(0, min(titles.count - 1, front + moved))
                drag = 0
            }
        }))
        .animation(.interactiveSpring, value: drag)
        .sensoryFeedback(.selection, trigger: Int(position.rounded()))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(titles.indices.contains(front) ? titles[front].name : "No titles")
        .accessibilityHint("Swipe up or down for another title")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(front) }
        .accessibilityAdjustableAction { front = max(0, min(titles.count - 1, front + ($0 == .increment ? 1 : -1))) }
    }

    private func card(_ title: TitleSummary, index: Int, distance: Double) -> some View {
        let angle = isDealt ? distance * 8 : 0
        let radians = angle * .pi / 180
        return Artwork(path: title.posterPath, kind: .poster, width: 180)
            .frame(width: 172, height: 258)
            .clipShape(.rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.2), lineWidth: 0.5) }
            .zoomSource("tonight-\(title.ref)", in: space, radius: 20)
            .glossy(index == front)
            .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
            .scaleEffect(isDealt ? 1 - min(3, abs(distance)) * 0.07 : 0.7)
            .rotationEffect(.degrees(angle))
            // Cards sit on a wide circle, as they would pivot in a hand.
            .offset(x: isDealt ? sin(radians) * 560 : 0, y: isDealt ? (1 - cos(radians)) * 560 : 340)
            .opacity(isDealt ? (abs(distance) > 3.4 ? 0 : 1) : 0)
            .zIndex(-abs(distance))
            .animation(.spring(duration: 0.55, bounce: 0.25).delay(isDealt ? Double(index) * 0.035 : 0), value: isDealt)
            .onTapGesture { index == front ? open(index) : withAnimation(.spring(duration: 0.4, bounce: 0.2)) { front = index } }
            .contextMenu { TitleActions(title: title) } preview: { TitlePreview(title: title).environment(app) }
    }

    private func open(_ index: Int) {
        guard titles.indices.contains(index) else { return }
        stage.push(.title(titles[index], source: "tonight-\(titles[index].ref)"))
    }
}

/// A pan that begins only when it's going sideways, so a finger moving up or down over the cards
/// scrolls the page. SwiftUI's own drag would take both.
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed: changed(translation)
        case .ended: ended(translation, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }
}
