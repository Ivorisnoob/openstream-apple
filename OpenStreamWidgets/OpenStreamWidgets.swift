import ActivityKit
import AppIntents
import OpenStreamCore
import SwiftUI
import UIKit
import WidgetKit

@main
struct OpenStreamWidgets: WidgetBundle {
    var body: some Widget {
        PickWidget()
        SleepLiveActivity()
        TonightControl()
    }
}

// MARK: Tonight's pick

/// The widget finds its own films. An app group could share the library with it, but a sideloaded
/// copy often loses its group, and a widget that shows nothing is worse than one that shows less.
nonisolated struct PickEntry: TimelineEntry {
    struct Item: Identifiable, Sendable {
        var key: String
        var name: String
        var overview: String
        var poster: UIImage?
        var backdrop: UIImage?
        var id: String { key }
        var url: URL { URL(string: "openstream://title/\(key.replacingOccurrences(of: ":", with: "/"))")! }
    }

    var date: Date
    var items: [Item]
}

nonisolated struct PickProvider: TimelineProvider {
    func placeholder(in context: Context) -> PickEntry { PickEntry(date: .now, items: []) }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (PickEntry) -> Void) {
        let family = context.family
        Task { completion(await Self.entry(family)) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<PickEntry>) -> Void) {
        let family = context.family
        Task {
            let entry = await Self.entry(family)
            // Nothing found usually means no connection yet: ask again soon.
            completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(entry.items.isEmpty ? 900 : 4 * 3600))))
        }
    }

    private static func entry(_ family: WidgetFamily) async -> PickEntry {
        let key = Bundle.main.object(forInfoDictionaryKey: "TMDBAPIKey") as? String ?? ""
        // The app's choice can't be read from here (no app group), so the default is used.
        await EncryptedDNS.prepare(.adguard)
        let tmdb = TMDB(apiKey: key, cacheDirectory: nil)
        let titles = ((try? await tmdb.titles(.trending(nil))) ?? []).filter { $0.posterPath != nil && $0.backdropPath != nil }
        guard !titles.isEmpty else { return PickEntry(date: .now, items: []) }
        // A different one leads each part of the day.
        let start = Int(Date.now.timeIntervalSince1970 / (4 * 3600)) % min(titles.count, 10)
        let count = family == .systemMedium ? 4 : 1
        var items: [PickEntry.Item] = []
        for offset in 0..<min(count, titles.count) {
            let title = titles[(start + offset) % titles.count]
            let isWide = family == .systemLarge
            items.append(.init(key: title.ref.description, name: title.name, overview: title.overview,
                               poster: isWide ? nil : await image(title.posterPath, .poster, count == 1 ? 500 : 185),
                               backdrop: isWide ? await image(title.backdropPath, .backdrop, 780) : nil))
        }
        return PickEntry(date: .now, items: items)
    }

    private static func image(_ path: String?, _ kind: TMDBImage.Kind, _ pixels: CGFloat) async -> UIImage? {
        guard let url = TMDBImage.url(path, kind: kind, pixels: pixels), let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return UIImage(data: data)
    }
}

struct PickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "pick", provider: PickProvider()) { PickView(entry: $0) }
            .configurationDisplayName("On Now")
            .description("What everyone is watching, a new pick through the day.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
            .contentMarginsDisabled()
    }
}

private struct PickView: View {
    let entry: PickEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let first = entry.items.first {
            switch family {
            case .systemMedium:
                HStack(spacing: 8) {
                    ForEach(entry.items) { item in
                        Link(destination: item.url) {
                            Color.clear.aspectRatio(2 / 3, contentMode: .fit)
                                .overlay { picture(item.poster) }
                                .clipShape(.rect(cornerRadius: 12))
                        }
                        .accessibilityLabel(item.name)
                    }
                }
                .padding(12)
                .containerBackground(.background, for: .widget)
            case .accessoryRectangular:
                VStack(alignment: .leading) {
                    Label("On Now", systemImage: "play.tv").font(.caption2)
                    Text(first.name).font(.headline).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .widgetURL(first.url)
                .containerBackground(.clear, for: .widget)
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Spacer()
                    Text(first.name).font(family == .systemLarge ? .title2.bold() : .headline).lineLimit(2)
                    if family == .systemLarge { Text(first.overview).font(.footnote).lineLimit(3).opacity(0.85) }
                }
                .foregroundStyle(.white)
                .shadow(radius: 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .widgetURL(first.url)
                .containerBackground(for: .widget) {
                    picture(first.backdrop ?? first.poster)
                        .overlay { LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom) }
                }
            }
        } else {
            Label("OpenStream", systemImage: "play.circle.fill").font(.headline).containerBackground(.background, for: .widget)
        }
    }

    @ViewBuilder private func picture(_ image: UIImage?) -> some View {
        if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fill) } else { Rectangle().fill(.quaternary) }
    }
}

// MARK: Control Center

struct TonightControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "tonight") {
            ControlWidgetButton(action: OpenTonightIntent()) { Label("Tonight", systemImage: "moon.stars.fill") }
        }
        .displayName("Tonight")
        .description("Find something that fits the time you have.")
    }
}

// MARK: Sleep timer

struct SleepLiveActivity: Widget {
    private static let glow = Color(red: 0.72, green: 0.68, blue: 1)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SleepAttributes.self) { context in
            HStack(spacing: 16) {
                Image(systemName: "moon.zzz.fill").font(.title).foregroundStyle(Self.glow)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.title).font(.headline).lineLimit(1)
                    Text("Pausing at \(context.state.endsAt.formatted(date: .omitted, time: .shortened))").font(.subheadline).foregroundStyle(.secondary)
                    ProgressView(timerInterval: context.state.startedAt...max(context.state.startedAt, context.state.endsAt), countsDown: true) {} currentValueLabel: {}
                        .tint(Self.glow)
                }
                buttons
            }
            .padding(16)
            .activityBackgroundTint(Color(red: 0.07, green: 0.05, blue: 0.16).opacity(0.85))
            .activitySystemActionForegroundColor(.white)
            .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "moon.zzz.fill").font(.title2).foregroundStyle(Self.glow).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.center) {
                    VStack {
                        Text(context.attributes.title).font(.headline).lineLimit(1)
                        countdown(context.state).font(.title2.weight(.semibold))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) { buttons }
            } compactLeading: {
                Image(systemName: "moon.zzz.fill").foregroundStyle(Self.glow)
            } compactTrailing: {
                countdown(context.state).frame(width: 52)
            } minimal: {
                Image(systemName: "moon.zzz.fill").foregroundStyle(Self.glow)
            }
            .keylineTint(Self.glow)
        }
    }

    private var buttons: some View {
        HStack {
            Button(intent: ExtendSleepIntent()) { Text("+15").fontWeight(.semibold) }.accessibilityLabel("Add 15 minutes")
            Button(intent: CancelSleepIntent()) { Image(systemName: "xmark") }.accessibilityLabel("Turn off the sleep timer")
        }
        .tint(Self.glow)
    }

    private func countdown(_ state: SleepAttributes.ContentState) -> some View {
        Text(timerInterval: Date.now...max(.now, state.endsAt), countsDown: true).monospacedDigit().multilineTextAlignment(.center).foregroundStyle(Self.glow)
    }
}
