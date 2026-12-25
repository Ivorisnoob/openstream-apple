import OpenStreamCore
import SwiftUI

/// The tabs, with the player laid over them. The player is a layer of its own rather than a cover
/// so that it keeps its picture (and Picture in Picture) while it's put away.
struct RootScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Stage.self) private var stage
    @Environment(Screening.self) private var screening
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var app = app
        @Bindable var stage = stage
        ZStack {
            TabView(selection: $stage.tab) {
                Tab("Home", systemImage: "play.house.fill", value: AppTab.home) {
                    PlaceStack(tab: .home) { HomeScreen() }
                }
                Tab("Tonight", systemImage: "moon.stars.fill", value: AppTab.tonight) {
                    PlaceStack(tab: .tonight) { TonightScreen() }
                }
                Tab("Library", systemImage: "books.vertical.fill", value: AppTab.library) {
                    PlaceStack(tab: .library) { LibraryScreen() }
                }
                Tab(value: AppTab.search, role: .search) {
                    PlaceStack(tab: .search) { SearchScreen() }
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: app.playback.isActive && !screening.isExpanded) {
                NowPlayingBar()
            }
            .accessibilityHidden(screening.isExpanded)

            if app.playback.isActive {
                PlayerScreen()
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0.12), value: app.playback.isActive)
        .statusBarHidden(screening.isExpanded && screening.isCinema)
        .persistentSystemOverlays(screening.isExpanded && screening.isCinema && !screening.showsChrome ? .hidden : .automatic)
        .onChange(of: app.playback.windowRequests) { _, _ in screening.expand() }
        // A quick action or shortcut that launched the app may have pressed Play before this was on screen.
        .onAppear { if app.playback.isActive { screening.expand() } }
        // Early searches asked the sources that were on then.
        .onChange(of: app.sources.enabledCount) { _, _ in app.playback.search.forgetAll() }
        .onChange(of: app.playback.sleepTimer) { _, timer in SleepActivityController.shared.follow(timer, playback: app.playback) }
        .onChange(of: app.playback.isActive) { _, active in if !active { screening.ended() } }
        .sheet(item: $app.listNaming) { ListNameForm(naming: $0) }
        .alert("Something Went Wrong", isPresented: Binding { stage.message != nil } set: { if !$0 { stage.message = nil } }) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(stage.message ?? "")
        }
        // Re-indexed when what's in the library changes, not on every saved position.
        .task(id: app.library.watchlist.map(\.ref) + app.library.continueWatching.map(\.title.ref)) {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await Spotlight.index(app.library)
        }
    }
}

/// What's playing, resting on the tab bar: tap to bring the picture back.
private struct NowPlayingBar: View {
    @Environment(AppModel.self) private var app
    @Environment(Screening.self) private var screening
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        let playback = app.playback
        HStack(spacing: 12) {
            Button {
                screening.expand()
            } label: {
                HStack(spacing: 12) {
                    Artwork(path: playback.episode?.stillPath ?? playback.title?.backdropPath, kind: .still, width: 64)
                        .frame(width: 58, height: 33)
                        .clipShape(.rect(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(playback.title?.name ?? "").font(.subheadline.weight(.semibold))
                        if placement != .inline {
                            Text(line).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Now playing, \(playback.title?.name ?? "")")
            .accessibilityHint("Opens the player")
            Button { screening.toggle() } label: {
                Image(systemName: screening.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel(screening.isPlaying ? "Pause" : "Play")
            if placement != .inline {
                Button { playback.stop() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 34, height: 34)
                }
                .accessibilityLabel("Stop")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .overlay(alignment: .bottomLeading) {
            GeometryReader { proxy in
                Capsule().fill(.tint)
                    .frame(width: proxy.size.width * screening.fraction, height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .padding(.horizontal, 24)
            .accessibilityHidden(true)
        }
    }

    private var line: String {
        if case .failed = app.playback.phase { return "Couldn't play" }
        return app.playback.episodeLine ?? (screening.duration > 0 ? "\(Format.minutes(screening.remaining)) left" : "Getting it ready")
    }
}
