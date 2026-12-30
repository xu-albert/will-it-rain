import ActivityKit
import Foundation

/// Starts, updates, and ends the rain Live Activity from the same forecast
/// evaluations that drive notifications (foreground refresh + BGAppRefreshTask).
final class LiveActivityService {
    static let shared = LiveActivityService()

    /// Show the activity once rain is this close (minutes), even if the user's
    /// notification lead time is shorter.
    private let showLeadMinutes = 60
    /// How far ahead the track can look.
    private let horizonMinutes = 240
    /// Lead time before `countdownTarget` at which `staleDate` fires so
    /// `liveactivitiesd` and `chronod` swap out the live timer before it hits 0:00.
    static let staleLeadInterval: TimeInterval = 15
    /// Minimum remaining time for a fresh `countdownTarget`: iOS `liveactivitiesd`
    /// clamps `staleDate` to a 120-second floor, so targets shorter than 120s +
    /// `staleLeadInterval` cannot fire stale ahead of 0:00.
    static let minimumLiveCountdownInterval: TimeInterval = 120 + staleLeadInterval

    private var tokenObservers: [String: Task<Void, Never>] = [:]
    private let areActivitiesEnabled: () -> Bool
    private let endActivities: (ActivityUIDismissalPolicy) -> [String]
    private let startOrUpdateActivityOverride: ((String, ActivityContent<RainActivityAttributes.ContentState>) -> Void)?
    private let clearPendingActivityToken: @MainActor () -> Void
    private let unregisterRemoteActivity: @MainActor () async -> Void
    private let registerRemoteActivityToken: @MainActor (String) async -> Void
    private let isLiveActivitiesEnabled: @MainActor () -> Bool
    private let now: () -> Date

    init(
        areActivitiesEnabled: (() -> Bool)? = nil,
        endActivities: ((ActivityUIDismissalPolicy) -> [String])? = nil,
        startOrUpdateActivity: ((String, ActivityContent<RainActivityAttributes.ContentState>) -> Void)? = nil,
        clearPendingActivityToken: (@MainActor () -> Void)? = nil,
        unregisterRemoteActivity: (@MainActor () async -> Void)? = nil,
        registerRemoteActivityToken: (@MainActor (String) async -> Void)? = nil,
        isLiveActivitiesEnabled: (@MainActor () -> Bool)? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.areActivitiesEnabled = areActivitiesEnabled ?? {
            ActivityAuthorizationInfo().areActivitiesEnabled
        }
        self.endActivities = endActivities ?? { dismissalPolicy in
            let activities = Activity<RainActivityAttributes>.activities
            for activity in activities {
                Task { await activity.end(nil, dismissalPolicy: dismissalPolicy) }
            }
            return activities.map(\.id)
        }
        self.startOrUpdateActivityOverride = startOrUpdateActivity
        self.clearPendingActivityToken = clearPendingActivityToken ?? {
            PushRegistrationService.shared.clearPendingActivityToken()
        }
        self.unregisterRemoteActivity = unregisterRemoteActivity ?? {
            await PushRegistrationService.shared.unregisterLiveActivity()
        }
        self.registerRemoteActivityToken = registerRemoteActivityToken ?? { token in
            await PushRegistrationService.shared.registerLiveActivityToken(token)
        }
        self.isLiveActivitiesEnabled = isLiveActivitiesEnabled ?? {
            NotificationSettings().liveActivitiesEnabled
        }
        self.now = now
    }

    func sync(forecast: RainForecast, settings: NotificationSettings) {
        // Any future ActivityKit push-to-start feature must also gate
        // `pushToStartToken` registration on `settings.liveActivitiesEnabled`
        // and clear it on opt-out so the server cannot start a Live Activity
        // while disabled.
        guard settings.liveActivitiesEnabled else {
            endAll(dismissalPolicy: .immediate)
            return
        }
        guard areActivitiesEnabled() else { return }

        let now = self.now()
        let horizon = now.addingTimeInterval(TimeInterval(horizonMinutes * 60))
        let periods = forecast.confirmedPeriods
            .filter { $0.end > now && $0.start < horizon }
            .sorted { $0.start < $1.start }
        let current = periods.first { $0.contains(now) }

        let lead = max(settings.leadTime, showLeadMinutes)
        let shouldShow = current != nil
            || periods.first.map { $0.start.timeIntervalSince(now) <= TimeInterval(lead * 60) } == true

        guard shouldShow, let state = makeState(now: now, periods: periods, current: current, forecast: forecast) else {
            endAll()
            return
        }

        let content = ActivityContent(state: state, staleDate: makeStaleDate(now: now, state: state))
        if let startOrUpdateActivityOverride {
            startOrUpdateActivityOverride(forecast.locationName, content)
            return
        }
        if let activity = Activity<RainActivityAttributes>.activities.first {
            // ActivityKit activities survive an app relaunch. Reattach the
            // token observer before updating so the Worker receives the
            // activity token again after the process that created it is gone.
            observePushToken(for: activity)
            Task { await activity.update(content) }
        } else {
            do {
                let activity = try Activity.request(
                    attributes: RainActivityAttributes(locationName: forecast.locationName),
                    content: content,
                    pushType: .token
                )
                observePushToken(for: activity)
                AppLogger.activity.info("Started Live Activity \(activity.id)")
            } catch {
                AppLogger.activity.error("Live Activity start failed: \(error.localizedDescription)")
            }
        }
    }

    func endAll(
        dismissalPolicy: ActivityUIDismissalPolicy = .default,
        forceUnregister: Bool = false
    ) {
        let endedIDs = endActivities(dismissalPolicy)
        let hadObservers = !tokenObservers.isEmpty
        for observer in tokenObservers.values {
            observer.cancel()
        }
        tokenObservers.removeAll()
        guard forceUnregister || !endedIDs.isEmpty || hadObservers else { return }
        AppLogger.activity.info("Ended \(endedIDs.count) Live Activity instance(s)")
        Task { await unregisterRemoteActivity() }
    }

    /// Explicit user opt-out: synchronously clears any queued activity token,
    /// immediately dismisses Dynamic Island and Lock Screen cards, cancels
    /// token observers, and unregisters `activity:<token>` on the Worker
    /// without touching ordinary rain alerts.
    @MainActor
    func disableAll() {
        clearPendingActivityToken()
        endAll(dismissalPolicy: .immediate, forceUnregister: true)
    }

    // Not private: the DEBUG scenario harness starts its own activities and must
    // register their push tokens too, or the server has no way to reach an
    // activity that a test started.
    func observePushToken(
        for activity: Activity<RainActivityAttributes>,
        ignoreUserOptOut: Bool = false
    ) {
        let updates = AsyncStream<Data> { continuation in
            let forwarder = Task {
                for await tokenData in activity.pushTokenUpdates {
                    continuation.yield(tokenData)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in forwarder.cancel() }
        }
        observePushToken(
            id: activity.id,
            updates: updates,
            ignoreUserOptOut: ignoreUserOptOut
        )
    }

    func observePushToken(
        id: String,
        updates: AsyncStream<Data>,
        ignoreUserOptOut: Bool = false
    ) {
        tokenObservers[id]?.cancel()
        tokenObservers[id] = Task { @MainActor [isLiveActivitiesEnabled, registerRemoteActivityToken] in
            for await tokenData in updates {
                guard !Task.isCancelled else { return }
                guard ignoreUserOptOut || isLiveActivitiesEnabled() else { return }
                let hex = tokenData.map { String(format: "%02x", $0) }.joined()
                AppLogger.activity.info("Live Activity push token received")
                await registerRemoteActivityToken(hex)
            }
        }
    }

    func makeStaleDate(now: Date, state: RainActivityAttributes.ContentState) -> Date {
        let defaultStale = now.addingTimeInterval(45 * 60)
        guard let target = state.countdownTarget else {
            return defaultStale
        }
        return min(max(target.addingTimeInterval(-Self.staleLeadInterval), now), defaultStale)
    }

    func hasExpiredOrStaleActivity(now: Date = Date()) -> Bool {
        Activity<RainActivityAttributes>.activities.contains { activity in
            if let staleDate = activity.content.staleDate, staleDate <= now {
                return true
            }
            if let target = activity.content.state.countdownTarget, target <= now {
                return true
            }
            return false
        }
    }

    // MARK: - Content state

    // Internal, not private: pure over its inputs, so the tests pin which
    // `precip` each period type resolves to without ActivityKit in the loop.
    func makeState(
        now: Date,
        periods: [PrecipitationPeriod],
        current: PrecipitationPeriod?,
        forecast: RainForecast
    ) -> RainActivityAttributes.ContentState? {
        guard let last = periods.last else { return nil }

        let windowMinutes = windowMinutes(now: now, lastEnd: last.end)
        let window = TimeInterval(windowMinutes * 60)
        let segments = periods.map { p in
            RainActivityAttributes.ContentState.Segment(
                start: max(0, p.start.timeIntervalSince(now) / window),
                end: min(1, p.end.timeIntervalSince(now) / window)
            )
        }.filter { $0.end > $0.start }
        let (mid, end) = trackLabels(windowMinutes: windowMinutes)

        // State C — intermittent: several distinct bursts ahead, not raining now.
        if current == nil, periods.count >= 2, let next = periods.first {
            let minutes = max(1, Int(next.start.timeIntervalSince(now) / 60))
            let hero: String
            switch next.type {
            case .snow: hero = "Flurries"
            case .sleet, .mixed, .hail: hero = "Wintry mix"
            case .rain, .none: hero = "Showers"
            }
            return .init(
                statusText: "On & off",
                countdownTarget: nil,
                heroText: hero,
                subBold: "next burst in \(minutes) min",
                subRest: "On & off · ",
                boldFirst: false,
                rightText: "until \(shortTime(last.end))",
                segments: segments,
                windowMinutes: windowMinutes,
                midLabel: mid,
                endLabel: end,
                flagText: nil,
                flagPosition: nil,
                precip: next.type.isWintry ? .wintry : .rain,
                phase: .intermittent
            )
        }

        // State B — raining now: countdown to when it stops.
        if let current {
            let statusWord: String
            let verb: String
            switch current.type {
            case .snow: statusWord = "Snowing now"; verb = "Snowing"
            case .hail: statusWord = "Hailing now"; verb = "Hailing"
            case .sleet: statusWord = "Sleet now"; verb = "Sleet"
            case .mixed: statusWord = "Wintry mix now"; verb = "Wintry mix"
            case .rain, .none: statusWord = "Raining now"; verb = "Raining"
            }
            let hasLiveCountdown = current.end.timeIntervalSince(now) >= Self.minimumLiveCountdownInterval
            return .init(
                statusText: statusWord,
                countdownTarget: hasLiveCountdown ? current.end : nil,
                heroText: hasLiveCountdown ? nil : "Ending",
                subBold: "stops around \(shortTime(current.end))",
                subRest: "\(verb) · ",
                boldFirst: false,
                rightText: current.peakIntensity.rawValue,
                segments: segments,
                windowMinutes: windowMinutes,
                midLabel: mid,
                endLabel: end,
                flagText: shortTime(current.end),
                flagPosition: segments.first?.end,
                precip: current.type.isWintry ? .wintry : .rain,
                phase: .stopping
            )
        }

        // State A — approaching: countdown to the first drop.
        guard let next = periods.first else { return nil }
        let duration = max(1, Int(next.end.timeIntervalSince(next.start) / 60))
        let typeWord: String
        switch next.type {
        case .snow: typeWord = "snow"
        case .hail: typeWord = "hail"
        case .sleet: typeWord = "sleet"
        case .mixed: typeWord = "wintry mix"
        case .rain, .none: typeWord = "rain"
        }
        let intensity = next.peakIntensity == .none ? "Light" : next.peakIntensity.rawValue
        // Sentence case, not `.capitalized`: that would title-case "wintry mix"
        // into "Wintry Mix incoming", unlike "Wintry mix now" one state over.
        let statusWord = typeWord.prefix(1).uppercased() + typeWord.dropFirst()
        let hasLiveCountdown = next.start.timeIntervalSince(now) >= Self.minimumLiveCountdownInterval
        return .init(
            statusText: "\(statusWord) incoming",
            countdownTarget: hasLiveCountdown ? next.start : nil,
            heroText: hasLiveCountdown ? nil : "Soon",
            subBold: "\(intensity) \(typeWord)",
            subRest: " · lasts about \(formatDuration(minutes: duration))",
            boldFirst: true,
            rightText: forecast.locationName,
            segments: segments,
            windowMinutes: windowMinutes,
            midLabel: mid,
            endLabel: end,
            flagText: shortTime(next.start),
            flagPosition: segments.first?.start,
            precip: next.type.isWintry ? .wintry : .rain,
            phase: .starting
        )
    }

    /// Snap the track span to one of the design's windows: 90 min, 2 h, or 4 h.
    private func windowMinutes(now: Date, lastEnd: Date) -> Int {
        let needed = Int(lastEnd.timeIntervalSince(now) / 60) + 20
        if needed <= 90 { return 90 }
        if needed <= 120 { return 120 }
        return horizonMinutes
    }

    private func trackLabels(windowMinutes: Int) -> (mid: String, end: String) {
        if windowMinutes == 90 { return ("+45 min", "+90 min") }
        let hours = windowMinutes / 60
        let midHours = Double(hours) / 2
        let mid = midHours == floor(midHours)
            ? "+\(Int(midHours)) hr"
            : "+\(Int(windowMinutes / 2)) min"
        return (mid, "+\(hours) hr")
    }

    private func shortTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        return f.string(from: date)
    }

    private func formatDuration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60
        let m = minutes % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }
}
