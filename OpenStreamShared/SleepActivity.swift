import ActivityKit
import AppIntents
import Foundation

/// The sleep timer on the Lock Screen and in the Dynamic Island. Playback itself already has the
/// system's Now Playing there, so this shows only what that can't: when the film will stop.
nonisolated struct SleepAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var startedAt: Date
        var endsAt: Date
    }

    var title: String
    var episode: String?
}

/// What the activity's buttons and the Control Center button do. The app fills these in at launch;
/// live activity intents run in the app's process, so they are always set by then.
enum AppHooks {
    static var extendSleep: (() -> Void)?
    static var cancelSleep: (() -> Void)?
    static var openTonight: ((Int?) -> Void)?
}

nonisolated struct ExtendSleepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Add 15 Minutes to the Sleep Timer"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        AppHooks.extendSleep?()
        return .result()
    }
}

nonisolated struct CancelSleepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Turn Off the Sleep Timer"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        AppHooks.cancelSleep?()
        return .result()
    }
}

nonisolated struct OpenTonightIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Tonight"
    static let description = IntentDescription("Pick something that fits the time you have.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        AppHooks.openTonight?(nil)
        return .result()
    }
}
