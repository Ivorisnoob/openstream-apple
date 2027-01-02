import OpenStreamCore
import SwiftUI
import UIKit

struct TonightScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Stage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.colorScheme) private var scheme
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
                    TimeDial(minutes: $minutes, length: Format.minutes(Double(minutes) * 60),
                             accent: (Tints.shared[frontTitle?.posterPath] ?? .neutral).accent(scheme))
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
            minutes = TimeDial.clamped(asked)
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
        if model.kind == .unfinished { return "\(length) left to watch" }
        if model.kind == .episodes, runtime > 0, minutes / runtime > 1 { return "\(length) each, time for \(minutes / runtime)" }
        return left > 0 ? "\(length), with \(left) min to spare" : length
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
