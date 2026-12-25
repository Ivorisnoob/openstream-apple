import AVFoundation
import OpenStreamCore
import SwiftUI

/// Sound and subtitles, streams, or episodes: a sheet when the phone is upright, a drawer over
/// the picture when it's on its side.
struct PlayerPanel: View {
    enum Kind: String, Identifiable {
        case sound, streams, episodes
        var id: Self { self }
        var title: String {
            switch self {
            case .sound: "Sound & Subtitles"
            case .streams: "Quality"
            case .episodes: "Episodes"
            }
        }
    }

    let kind: Kind
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            switch kind {
            case .sound: SoundRows()
            case .streams: StreamRows()
            case .episodes:
                ForEach(app.playback.seasonEpisodes) { UpcomingEpisodeRow(episode: $0) }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

struct PanelDrawer: View {
    let kind: PlayerPanel.Kind
    let insets: EdgeInsets
    let close: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.001).onTapGesture(perform: close).accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack {
                    Text(kind.title).font(.headline)
                    Spacer()
                    Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).quietButton()
                }
                .padding(16)
                PlayerPanel(kind: kind)
            }
            .frame(width: 370)
            .glassEffect(.regular, in: .rect(cornerRadius: 32))
            .padding(.vertical, 14)
            .padding(.trailing, max(14, insets.trailing))
        }
        .accessibilityAddTraits(.isModal)
    }
}

private struct ChoiceRow: View {
    let title: String
    var detail: String?
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer()
                if isChosen { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .listRowBackground(Color.primary.opacity(0.07))
    }
}

private struct SoundRows: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let playback = app.playback
        Section("Sound") {
            if playback.audioTracks.count > 1 {
                ForEach(playback.audioTracks, id: \.self) { track in
                    ChoiceRow(title: track.displayName, isChosen: playback.selectedAudioTrack == track) { playback.selectAudioTrack(track) }
                }
            } else {
                ChoiceRow(title: playback.currentLanguages.isEmpty ? "Original" : playback.currentLanguages.map(AudioLanguages.name).joined(separator: ", "),
                          isChosen: true) {}
            }
            ForEach(playback.otherLanguageStreams, id: \.source.id) { language, source in
                ChoiceRow(title: AudioLanguages.name(language), detail: "Another copy, at the same moment", isChosen: false) {
                    playback.playLanguage(language, from: source)
                }
            }
            if playback.isLookingForMore {
                HStack { Text("Looking for other languages").foregroundStyle(.secondary); Spacer(); ProgressView() }.listRowBackground(Color.primary.opacity(0.07))
            } else if playback.canLookForMore {
                Button("Look for Other Languages") { playback.lookForMoreStreams() }.listRowBackground(Color.primary.opacity(0.07))
            }
        }
        Section {
            ChoiceRow(title: "Off", isChosen: playback.selectedSubtitle == nil && playback.selectedEmbeddedSubtitle == nil) { playback.selectSubtitle(nil) }
            // The file's own come first: they were made for it, so they're always in time.
            ForEach(playback.embeddedSubtitles, id: \.self) { option in
                ChoiceRow(title: option.displayName, detail: "In the film", isChosen: playback.selectedEmbeddedSubtitle == option) {
                    playback.selectEmbeddedSubtitle(option)
                }
            }
            ForEach(playback.subtitleOptions) { option in
                ChoiceRow(title: option.label, detail: [option.origin, option.release].compactMap { $0 }.joined(separator: ", "),
                          isChosen: playback.selectedSubtitle?.id == option.id) { playback.selectSubtitle(option) }
            }
        } header: {
            HStack { Text("Subtitles"); if playback.isLoadingSubtitle { ProgressView().controlSize(.mini) } }
        } footer: {
            if let error = playback.subtitleError { Text(error) }
        }
    }
}

private struct StreamRows: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let playback = app.playback
        if !playback.qualities.isEmpty {
            Section("Picture") {
                ChoiceRow(title: "Automatic", detail: playback.chosenQuality == nil ? playback.current?.quality.label : nil,
                          isChosen: playback.chosenQuality == nil) { playback.setQuality(nil) }
                ForEach(playback.qualities, id: \.self) { quality in
                    ChoiceRow(title: quality.label, isChosen: playback.chosenQuality == quality) { playback.setQuality(quality) }
                }
            }
        }
        Section {
            ForEach(playback.sources) { source in
                ChoiceRow(title: "\(source.quality.label)  \(source.providerName)",
                          detail: playback.failedSources.contains(source.id) ? "Didn't play" : source.name,
                          isChosen: playback.current?.id == source.id) { playback.choose(source) }
                    .opacity(source.isLikelyPlayable ? 1 : 0.5)
            }
            if playback.sources.isEmpty { Text("Nothing found yet").foregroundStyle(.secondary).listRowBackground(Color.primary.opacity(0.07)) }
        } header: {
            Text("Copies")
        } footer: {
            Text("The best copy is picked for you. Changing it keeps your place.")
        }
    }
}

struct UpcomingEpisodeRow: View {
    let episode: Episode
    @Environment(AppModel.self) private var app

    var body: some View {
        let playback = app.playback
        let isCurrent = playback.episode?.id == episode.id
        Button { playback.play(episode: episode) } label: {
            HStack(spacing: 12) {
                Artwork(path: episode.stillPath, kind: .still, width: 116, placeholderSymbol: "tv")
                    .frame(width: 112, height: 63)
                    .overlay { if isCurrent { Image(systemName: "waveform").symbolEffect(.variableColor).padding(8).glassEffect(.regular, in: .circle) } }
                    .clipShape(.rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(episode.number). \(episode.name)").font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(episode.hasAired ? episode.runtime.map { "\($0) min" } ?? "" : Format.day(episode.airDate) ?? "Not out yet")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let ref = playback.title?.ref, app.library.isWatched(ref, season: episode.season, episode: episode.number) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).accessibilityLabel("Watched")
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isCurrent || !episode.hasAired)
        .listRowBackground(Color.primary.opacity(isCurrent ? 0.16 : 0.07))
        .accessibilityValue(isCurrent ? "Playing" : "")
    }
}

/// Under the picture when the phone is upright: what this is, what's next, and who's in it.
struct WatchPage: View {
    @Binding var panel: PlayerPanel.Kind?
    let bottom: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(Stage.self) private var stage
    @Environment(Screening.self) private var screening

    var body: some View {
        let playback = app.playback
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(playback.title?.name ?? "").font(.title2.bold())
                    if let line = playback.episodeLine { Text(line).font(.subheadline).foregroundStyle(.secondary) }
                    if screening.duration > 0 {
                        Text("\(Format.minutes(screening.remaining)) left, ends at \(Date.now.addingTimeInterval(screening.remaining / Double(max(0.5, screening.speed))).formatted(date: .omitted, time: .shortened))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, Metrics.margin)
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        tool("Sound", "captions.bubble") { panel = .sound }
                        tool("Quality", "slider.horizontal.3") { panel = .streams }
                        if let title = playback.title {
                            let saved = app.library.isInWatchlist(title.ref)
                            tool(saved ? "Saved" : "Watchlist", saved ? "bookmark.fill" : "bookmark") { app.library.toggleWatchlist(title) }
                            tool("Details", "info.circle") {
                                screening.collapse()
                                stage.push(.title(title, source: "player-\(title.ref)"))
                            }
                        }
                    }
                }
                .padding(.horizontal, Metrics.margin)
                if let overview = playback.episode?.overview ?? playback.title?.overview, !overview.isEmpty {
                    Text(overview).font(.callout).foregroundStyle(.white.opacity(0.85)).padding(.horizontal, Metrics.margin)
                }
                if playback.title?.kind == .tv {
                    let later = playback.seasonEpisodes.filter { $0.number > (playback.episode?.number ?? 0) }
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(later.isEmpty ? "Season Complete" : "Up Next").font(.title3.bold())
                            Spacer()
                            Button("All Episodes") { panel = .episodes }.font(.subheadline)
                        }
                        ForEach(later.prefix(8)) { UpcomingEpisodeRow(episode: $0) }
                    }
                    .padding(.horizontal, Metrics.margin)
                }
                if let cast = playback.details?.cast, !cast.isEmpty {
                    Shelf(title: "In This") {
                        ForEach(cast.prefix(20)) { person in
                            PersonTile(id: person.id, name: person.name, detail: person.role, path: person.profilePath) {
                                screening.collapse()
                                stage.push(.person(id: person.id, name: person.name))
                            }
                        }
                    }
                }
            }
            .padding(.top, 18)
            .padding(.bottom, bottom + 24)
        }
        .foregroundStyle(.white)
    }

    private func tool(_ text: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).contentTransition(.symbolEffect(.replace))
                Text(text).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .quietButton()
    }
}
