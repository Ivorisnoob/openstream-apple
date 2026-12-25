import ActivityKit
import Foundation
import OpenStreamCore

/// Keeps the sleep timer's Live Activity in step with the timer. When the viewer has Live
/// Activities off, or the sideloaded copy has no widget extension, the timer simply works without it.
final class SleepActivityController {
    static let shared = SleepActivityController()
    private var id: String?
    private var startedAt = Date.now

    func follow(_ timer: PlaybackModel.SleepTimer?, playback: PlaybackModel) {
        guard case .at(let end) = timer else {
            guard let id else { return }
            self.id = nil
            Task { await Self.end(id) }
            return
        }
        if let id {
            let state = SleepAttributes.ContentState(startedAt: startedAt, endsAt: end)
            Task { await Self.update(id, to: state) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            startedAt = .now
            let content = ActivityContent(state: SleepAttributes.ContentState(startedAt: startedAt, endsAt: end), staleDate: end)
            id = try? Activity.request(attributes: SleepAttributes(title: playback.title?.name ?? "OpenStream", episode: playback.episodeLine),
                                       content: content).id
        }
    }

    /// One left over from a run that was closed counts down to nothing.
    func clearLeftovers() {
        Task { await Self.end(nil) }
    }

    // Activities can't cross from the main actor, so each is found again by its id.
    private nonisolated static func update(_ id: String, to state: SleepAttributes.ContentState) async {
        for activity in Activity<SleepAttributes>.activities where activity.id == id {
            await activity.update(ActivityContent(state: state, staleDate: state.endsAt))
        }
    }

    private nonisolated static func end(_ id: String?) async {
        for activity in Activity<SleepAttributes>.activities where id == nil || activity.id == id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
