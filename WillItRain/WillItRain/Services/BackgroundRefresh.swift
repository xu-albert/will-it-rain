import BackgroundTasks
import Foundation

/// The app's one BGAppRefreshTask. It polls the weather and replays a
/// registration the Worker deferred or throttled, so it is requested for
/// whichever of the two is due first.
enum BackgroundRefresh {
    static let identifier = "com.willitrain.refresh"

    /// Shortens the background refresh interval when an active Live Activity's
    /// countdown ends sooner than the default 15-minute cadence, returning 0
    /// when a countdown target has already passed so `schedule(at:)` clamps to
    /// the 2-minute minimum instead of waiting 15 minutes.
    static func backgroundInterval(
        defaultInterval: TimeInterval = 15 * 60,
        countdownTarget: Date?,
        now: Date = Date()
    ) -> TimeInterval {
        guard let target = countdownTarget else {
            return defaultInterval
        }
        guard target > now else {
            return 0
        }
        return min(defaultInterval, target.timeIntervalSince(now))
    }

    /// The next weather poll, brought forward to a waiting registration's retry
    /// time when that comes sooner.
    static func schedule(after interval: TimeInterval) {
        var date = Date(timeIntervalSinceNow: interval)
        if let retryAt = PushRegistrationService.shared.pendingRetryDate, retryAt > Date() {
            date = min(date, retryAt)
        }
        schedule(at: date)
    }

    static func schedule(at date: Date) {
        let clamped = min(max(date.timeIntervalSinceNow, 2 * 60), 60 * 60)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: clamped)
        do {
            try BGTaskScheduler.shared.submit(request)
            AppLogger.background.info("Scheduled background refresh in \(Int(clamped))s")
        } catch {
            AppLogger.background.error("Background task scheduling failed: \(error.localizedDescription)")
        }
    }
}
