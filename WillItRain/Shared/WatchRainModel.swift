import Foundation

/// A single bucket in the watchOS compact precipitation intensity timeline.
///
/// Covers 5 minutes when minute-by-minute data is available (12 buckets = 60 min),
/// or 1 hour when falling back to hourly data (6 buckets = 6 hours).
nonisolated struct WatchTimelineBucket: Codable, Equatable, Sendable, Identifiable {
    let index: Int
    /// Normalized bar height in `0...1` (`0` when dry, `0.35` light, `0.68` moderate, `1.0` heavy).
    let intensityLevel: Double
    let isWet: Bool
    let isWintry: Bool

    var id: Int { index }
}

/// Pure, clock-evaluated snapshot that drives both the watchOS companion app
/// and every watchOS WidgetKit complication family (`accessoryCircular`,
/// `accessoryRectangular`, `accessoryInline`, `accessoryCorner`).
///
/// Built solely from `RainForecast` and `PrecipitationPeriod` so the watch
/// never duplicates forecast or wet-minute math.
nonisolated struct WatchRainSnapshot: Codable, Equatable, Sendable {
    nonisolated enum Phase: String, Codable, Equatable, Sendable {
        case precipitating
        case approachingSoon
        case approachingLater
        case dry
        case unavailable
    }

    let date: Date
    let fetchedAt: Date
    let phase: Phase
    let locationName: String
    let hasMinuteForecast: Bool

    // Watch app copy
    let headline: String
    let shortStatus: String
    let detailLine: String
    let windowSummary: String?

    // Complication copy
    let inlineText: String
    let circularValue: String
    let cornerText: String
    let rectangularFooter: String

    // Visual & gauge state
    let gaugeProgress: Double?
    let symbolName: String
    let isWintry: Bool

    // Compact timeline sparkline
    let buckets: [WatchTimelineBucket]
    let trackMidLabel: String
    let trackEndLabel: String

    /// Threshold (minutes) within which approaching precipitation shows a live
    /// minutes-to-rain countdown on the Watch hero and complications.
    static let approachingSoonWindowMinutes = 60

    // MARK: - Factory from RainForecast

    static func activeConfirmedPeriod(in forecast: RainForecast, at now: Date) -> PrecipitationPeriod? {
        forecast.currentConfirmedPrecipitationPeriod(at: now).flatMap { period in
            Self.hasObservedEnd(for: period, in: forecast) && period.end <= now ? nil : period
        }
    }

    static func from(
        forecast: RainForecast,
        at now: Date,
        timeZone: TimeZone = .current
    ) -> WatchRainSnapshot {
        let current = Self.activeConfirmedPeriod(in: forecast, at: now)
        let next = forecast.nextConfirmedPrecipitationPeriod(at: now)
        let maxChancePercent = Self.nextHourMaxChancePercent(in: forecast, at: now)
        let (buckets, midLabel, endLabel) = Self.buildBuckets(from: forecast, at: now)

        if let current {
            let hasObservedEnd = Self.hasObservedEnd(for: current, in: forecast)
            let remainingMinutes: Int? = hasObservedEnd
                ? max(0, Int(current.end.timeIntervalSince(now) / 60))
                : nil
            let verb = Self.presentVerb(for: current.type)
            let shortNoun = Self.shortNoun(for: current.type)
            let intensityWord = current.peakIntensity == .none ? "Light" : current.peakIntensity.rawValue
            let stopTimeStr = Self.shortTime(current.end, timeZone: timeZone)

            let headline: String
            let detailLine: String
            let windowSummary: String
            let inlineText: String
            let circularValue: String
            let cornerText: String
            let rectangularFooter: String
            let gaugeProgress: Double?

            if let remaining = remainingMinutes {
                if remaining == 0 {
                    headline = "\(verb) — clears soon"
                    inlineText = "\(shortNoun) · <1m"
                    circularValue = "<1m"
                    cornerText = "Clears soon"
                    gaugeProgress = 0.05
                } else {
                    let dur = RainForecast.formatDuration(minutes: remaining)
                    let compact = Self.compactDuration(minutes: remaining)
                    headline = "\(verb) — clears in \(dur)"
                    inlineText = "\(shortNoun) · clears \(compact)"
                    circularValue = compact
                    cornerText = "Clears in \(compact)"
                    gaugeProgress = remaining <= 60 ? max(0.05, Double(remaining) / 60.0) : 1.0
                }
                detailLine = "\(intensityWord) · stops ~\(stopTimeStr)"
                windowSummary = "Stops ~\(stopTimeStr) · \(intensityWord)"
                rectangularFooter = "Stops ~\(stopTimeStr) · \(intensityWord)"
            } else {
                headline = verb
                detailLine = "No break in next hour"
                windowSummary = "Steady · \(intensityWord)"
                inlineText = "\(shortNoun) now"
                circularValue = "NOW"
                cornerText = "\(verb) now"
                rectangularFooter = "No break · \(intensityWord)"
                gaugeProgress = 1.0
            }

            return WatchRainSnapshot(
                date: now,
                fetchedAt: forecast.fetchedAt,
                phase: .precipitating,
                locationName: forecast.locationName,
                hasMinuteForecast: forecast.hasMinuteForecast,
                headline: headline,
                shortStatus: verb,
                detailLine: detailLine,
                windowSummary: windowSummary,
                inlineText: inlineText,
                circularValue: circularValue,
                cornerText: cornerText,
                rectangularFooter: rectangularFooter,
                gaugeProgress: gaugeProgress,
                symbolName: current.type.icon,
                isWintry: current.type.isWintry,
                buckets: buckets,
                trackMidLabel: midLabel,
                trackEndLabel: endLabel
            )
        }

        if let next {
            let minutesUntil = max(0, Int(next.start.timeIntervalSince(now) / 60))
            let hasObservedEnd = Self.hasObservedEnd(for: next, in: forecast)
            let duration: Int? = hasObservedEnd
                ? max(1, Int(next.end.timeIntervalSince(next.start) / 60))
                : nil
            let noun = Self.noun(for: next.type)
            let shortNoun = Self.shortNoun(for: next.type)
            let intensityWord = next.peakIntensity == .none ? "Light" : next.peakIntensity.rawValue
            let startStr = Self.shortTime(next.start, timeZone: timeZone)
            let windowSummary: String
            if hasObservedEnd {
                let endStr = Self.shortTime(next.end, timeZone: timeZone)
                windowSummary = "\(startStr)–\(endStr) · \(intensityWord)"
            } else {
                windowSummary = "Starts ~\(startStr) · \(intensityWord)"
            }

            if minutesUntil <= Self.approachingSoonWindowMinutes {
                let startsStr = minutesUntil == 0 ? "soon" : "in \(RainForecast.formatDuration(minutes: minutesUntil))"
                let compactStarts = minutesUntil == 0 ? "<1m" : Self.compactDuration(minutes: minutesUntil)
                let headline = minutesUntil == 0
                    ? "\(noun) starting"
                    : "\(noun) \(startsStr)"
                let inlineText = minutesUntil == 0
                    ? "\(shortNoun) starting"
                    : "\(shortNoun) in \(compactStarts)"
                let progress = Double(Self.approachingSoonWindowMinutes - min(Self.approachingSoonWindowMinutes, minutesUntil))
                    / Double(Self.approachingSoonWindowMinutes)
                let detailLine = duration.map { "\(intensityWord) · lasts \(RainForecast.formatDuration(minutes: $0))" }
                    ?? intensityWord
                let rectangularFooter = duration.map { "\(intensityWord) · lasts \(Self.compactDuration(minutes: $0))" }
                    ?? intensityWord

                return WatchRainSnapshot(
                    date: now,
                    fetchedAt: forecast.fetchedAt,
                    phase: .approachingSoon,
                    locationName: forecast.locationName,
                    hasMinuteForecast: forecast.hasMinuteForecast,
                    headline: headline,
                    shortStatus: headline,
                    detailLine: detailLine,
                    windowSummary: windowSummary,
                    inlineText: inlineText,
                    circularValue: compactStarts,
                    cornerText: inlineText,
                    rectangularFooter: rectangularFooter,
                    gaugeProgress: max(0.05, progress),
                    symbolName: next.type.isWintry ? "snowflake" : "drop.fill",
                    isWintry: next.type.isWintry,
                    buckets: buckets,
                    trackMidLabel: midLabel,
                    trackEndLabel: endLabel
                )
            } else {
                let compactStarts = Self.compactDuration(minutes: minutesUntil)
                let formattedStarts = RainForecast.formatDuration(minutes: minutesUntil)
                let withinTwelveHours = minutesUntil <= 12 * 60
                let inlineText = withinTwelveHours
                    ? "Dry · \(shortNoun.lowercased()) \(compactStarts)"
                    : "Dry · \(maxChancePercent)%"
                let circularValue = withinTwelveHours ? compactStarts : "Dry"
                let cornerText = withinTwelveHours ? "\(shortNoun) in \(compactStarts)" : "Dry for now"
                let detailLine = duration.map { "\(noun) in \(formattedStarts) · lasts \(RainForecast.formatDuration(minutes: $0))" }
                    ?? "\(noun) in \(formattedStarts)"
                let rectangularFooter = duration.map { "\(shortNoun) in \(compactStarts) · \(Self.compactDuration(minutes: $0))" }
                    ?? "\(shortNoun) in \(compactStarts)"

                return WatchRainSnapshot(
                    date: now,
                    fetchedAt: forecast.fetchedAt,
                    phase: .approachingLater,
                    locationName: forecast.locationName,
                    hasMinuteForecast: forecast.hasMinuteForecast,
                    headline: "Dry for now",
                    shortStatus: "Dry for now",
                    detailLine: detailLine,
                    windowSummary: windowSummary,
                    inlineText: inlineText,
                    circularValue: circularValue,
                    cornerText: cornerText,
                    rectangularFooter: rectangularFooter,
                    gaugeProgress: nil,
                    symbolName: "umbrella.fill",
                    isWintry: next.type.isWintry,
                    buckets: buckets,
                    trackMidLabel: midLabel,
                    trackEndLabel: endLabel
                )
            }
        }

        // Dry across the available forecast
        let horizonText = Self.dryHorizonSummary(for: forecast, at: now)
        let drySymbol: String
        switch forecast.currentCondition {
        case .cloudy: drySymbol = "cloud.fill"
        case .night, .rainingNight, .snowingNight: drySymbol = "moon.stars.fill"
        case .clear, .raining, .snowing: drySymbol = "sun.max.fill"
        }

        return WatchRainSnapshot(
            date: now,
            fetchedAt: forecast.fetchedAt,
            phase: .dry,
            locationName: forecast.locationName,
            hasMinuteForecast: forecast.hasMinuteForecast,
            headline: "Dry for now",
            shortStatus: "Dry for now",
            detailLine: horizonText,
            windowSummary: nil,
            inlineText: "Dry · \(maxChancePercent)%",
            circularValue: "Dry",
            cornerText: "Dry for now",
            rectangularFooter: forecast.hasMinuteForecast
                ? "Next hour · \(maxChancePercent)%"
                : "Hourly · \(maxChancePercent)%",
            gaugeProgress: nil,
            symbolName: drySymbol,
            isWintry: false,
            buckets: buckets,
            trackMidLabel: midLabel,
            trackEndLabel: endLabel
        )
    }

    // MARK: - Placeholder & Unavailable Snapshots

    static func placeholder(at now: Date = Date()) -> WatchRainSnapshot {
        let sampleBuckets: [WatchTimelineBucket] = (0..<12).map { index in
            let wet = (3...7).contains(index)
            let level: Double = switch index {
            case 3, 7: 0.35
            case 4, 6: 0.68
            case 5: 1.0
            default: 0
            }
            return WatchTimelineBucket(
                index: index,
                intensityLevel: level,
                isWet: wet,
                isWintry: false
            )
        }
        return WatchRainSnapshot(
            date: now,
            fetchedAt: now,
            phase: .approachingSoon,
            locationName: "Nearby",
            hasMinuteForecast: true,
            headline: "Rain in 18 min",
            shortStatus: "Rain in 18 min",
            detailLine: "Moderate · lasts 25 min",
            windowSummary: "Moderate · 25 min",
            inlineText: "Rain in 18m",
            circularValue: "18m",
            cornerText: "Rain in 18m",
            rectangularFooter: "Moderate · lasts 25m",
            gaugeProgress: 0.7,
            symbolName: "drop.fill",
            isWintry: false,
            buckets: sampleBuckets,
            trackMidLabel: "+30m",
            trackEndLabel: "+60m"
        )
    }

    static func unavailable(at now: Date = Date(), reason: String = "Unable to update") -> WatchRainSnapshot {
        let emptyBuckets = (0..<12).map {
            WatchTimelineBucket(index: $0, intensityLevel: 0, isWet: false, isWintry: false)
        }
        return WatchRainSnapshot(
            date: now,
            fetchedAt: now,
            phase: .unavailable,
            locationName: "",
            hasMinuteForecast: true,
            headline: "Unavailable",
            shortStatus: "Gonna Rain?",
            detailLine: reason,
            windowSummary: nil,
            inlineText: "Gonna Rain?",
            circularValue: "--",
            cornerText: "Gonna Rain?",
            rectangularFooter: reason,
            gaugeProgress: nil,
            symbolName: "cloud.rain",
            isWintry: false,
            buckets: emptyBuckets,
            trackMidLabel: "+30m",
            trackEndLabel: "+60m"
        )
    }

    // MARK: - Private helpers

    private static func hasObservedEnd(for period: PrecipitationPeriod, in forecast: RainForecast) -> Bool {
        guard let last = forecast.dataPoints.last else { return true }
        if period.end < last.date { return true }
        return !PrecipitationPeriod.isWet(
            probability: last.probability,
            millimetersPerHour: last.precipitationAmount
        )
    }

    private static func confirmedDataPoints(in forecast: RainForecast) -> [ChartDataPoint] {
        let unconfirmed = forecast.precipitationPeriods.filter { !$0.isConfirmed }
        guard !unconfirmed.isEmpty else { return forecast.dataPoints }
        return forecast.dataPoints.filter { point in
            guard point.resolution == .hour,
                  PrecipitationPeriod.isWet(
                      probability: point.probability,
                      millimetersPerHour: point.precipitationAmount
                  ) else {
                return true
            }
            return !unconfirmed.contains { $0.contains(point.date) }
        }
    }

    private static func nextHourMaxChancePercent(in forecast: RainForecast, at now: Date) -> Int {
        let horizon = now.addingTimeInterval(3600)
        let relevant = Self.confirmedDataPoints(in: forecast).filter { point in
            let pointEnd = point.date.addingTimeInterval(point.span)
            return pointEnd > now && point.date < horizon
        }
        let maxProb = relevant.map(\.probability).max() ?? 0
        return min(100, max(0, Int((maxProb * 100).rounded())))
    }

    /// Builds 12 five-minute buckets (60 min) when minute data exists, or
    /// 6 one-hour buckets (6 hr) when falling back to hourly data.
    static func buildBuckets(
        from forecast: RainForecast,
        at now: Date
    ) -> (buckets: [WatchTimelineBucket], midLabel: String, endLabel: String) {
        let points = Self.confirmedDataPoints(in: forecast)
        let count = forecast.hasMinuteForecast ? 12 : 6
        let bucketSpan: TimeInterval = forecast.hasMinuteForecast ? 5 * 60 : 60 * 60
        let midLabel = forecast.hasMinuteForecast ? "+30m" : "+3h"
        let endLabel = forecast.hasMinuteForecast ? "+60m" : "+6h"

        let buckets: [WatchTimelineBucket] = (0..<count).map { idx in
            let start = now.addingTimeInterval(Double(idx) * bucketSpan)
            let end = start.addingTimeInterval(bucketSpan)
            // For hourly-only forecasts, sample the hourly reading containing each
            // bucket's start instant (`now`, `now+1h`, ...) so rain in the next hour
            // doesn't bleed backwards into the "Now" bucket just because `now` is past :00.
            let overlapping: [ChartDataPoint]
            if forecast.hasMinuteForecast {
                overlapping = points.filter { point in
                    let pointEnd = point.date.addingTimeInterval(point.span)
                    return pointEnd > start && point.date < end
                }
            } else {
                overlapping = points.filter { point in
                    let pointEnd = point.date.addingTimeInterval(point.span)
                    return point.date <= start && pointEnd > start
                }
            }

            var isWet = false
            var isWintry = false
            var peakIntensity: PrecipitationIntensity = .none

            for point in overlapping {
                let pointWet = PrecipitationPeriod.isWet(
                    probability: point.probability,
                    millimetersPerHour: point.precipitationAmount
                )
                if pointWet {
                    isWet = true
                    let intensity = point.intensity == .none ? .light : point.intensity
                    if intensity > peakIntensity { peakIntensity = intensity }
                    if point.type.isWintry { isWintry = true }
                }
            }

            let level: Double
            if !isWet {
                level = 0
            } else {
                switch peakIntensity {
                case .none, .light: level = 0.35
                case .moderate: level = 0.68
                case .heavy: level = 1.0
                }
            }

            return WatchTimelineBucket(
                index: idx,
                intensityLevel: level,
                isWet: isWet,
                isWintry: isWintry
            )
        }

        return (buckets, midLabel, endLabel)
    }

    private static func presentVerb(for type: PrecipitationType) -> String {
        switch type {
        case .rain, .none: return "Raining"
        case .snow: return "Snowing"
        case .hail: return "Hailing"
        case .sleet: return "Sleet"
        case .mixed: return "Wintry mix"
        }
    }

    private static func noun(for type: PrecipitationType) -> String {
        switch type {
        case .rain, .none: return "Rain"
        case .snow: return "Snow"
        case .hail: return "Hail"
        case .sleet: return "Sleet"
        case .mixed: return "Wintry mix"
        }
    }

    private static func shortNoun(for type: PrecipitationType) -> String {
        switch type {
        case .rain, .none: return "Rain"
        case .snow: return "Snow"
        case .hail: return "Hail"
        case .sleet: return "Sleet"
        case .mixed: return "Mix"
        }
    }

    private static func dryHorizonSummary(for forecast: RainForecast, at now: Date) -> String {
        let lastPoint = forecast.dataPoints.last?.date ?? now.addingTimeInterval(3600 * 12)
        let hours = max(1, Int(lastPoint.timeIntervalSince(now) / 3600))
        if hours >= 7 * 24 {
            return "No rain expected this week"
        } else if hours >= 48 {
            return "No rain for \(hours / 24) days"
        } else {
            return "No rain in next \(hours)h"
        }
    }

    static func compactDuration(minutes: Int) -> String {
        if minutes < 60 {
            return "\(minutes)m"
        }
        let totalHours = minutes / 60
        let remainder = minutes % 60
        if totalHours >= 24 {
            return "\(totalHours / 24)d"
        }
        if remainder == 0 || totalHours >= 6 {
            return "\(totalHours)h"
        }
        return "\(totalHours)h\(remainder)m"
    }

    private static func shortTime(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "h:mm"
        return f.string(from: date)
    }
}

// MARK: - Deterministic WidgetKit Timeline Builder

nonisolated enum WatchComplicationFetchError: Error, Equatable, Sendable {
    case unauthorized
}

/// Generates clock-injected complication timeline entries and reload policies
/// from a single `RainForecast`, so countdowns tick every minute on the watch
/// face without extra WeatherKit calls.
nonisolated enum WatchComplicationTimelineBuilder {
    struct Plan: Equatable, Sendable {
        let entries: [WatchRainSnapshot]
        let nextRefreshDate: Date
    }

    struct TimelineResolution: Equatable, Sendable {
        enum Source: Equatable, Sendable {
            case freshCache
            case liveFetch
            case offlineCacheFallback
            case unavailableOffline
            case unauthorized
        }

        let source: Source
        let plan: Plan
    }

    /// Minimum and maximum reload intervals to stay friendly to watchOS
    /// WidgetKit budget (~40–70 reloads/day).
    static let minimumRefreshInterval: TimeInterval = 10 * 60
    static let maximumRefreshInterval: TimeInterval = 60 * 60

    /// Maximum age for reusing a shared-cache forecast in `getTimeline`
    /// (for example right after `WillItRainWatch` fetches and reloads timelines)
    /// without triggering a redundant CoreLocation + WeatherKit request.
    ///
    /// Kept strictly shorter than `minimumRefreshInterval` so scheduled
    /// WidgetKit reloads miss the fresh cache and fetch updated data on time.
    static let freshCacheMaxAge: TimeInterval = 5 * 60

    /// Maximum age for serving a cached forecast when live fetch fails.
    static let offlineFallbackMaxAge: TimeInterval = 2 * 60 * 60

    /// Retry interval after an offline fallback or unavailable timeline.
    static let offlineRetryInterval: TimeInterval = 15 * 60

    /// Refresh interval while location permission is unauthorized.
    static let unauthorizedRefreshInterval: TimeInterval = 30 * 60

    static func buildPlan(
        from forecast: RainForecast,
        at now: Date,
        timeZone: TimeZone = .current
    ) -> Plan {
        let current = WatchRainSnapshot.activeConfirmedPeriod(in: forecast, at: now)
        let next = forecast.nextConfirmedPrecipitationPeriod(at: now)
        let imminentThreshold: TimeInterval = 75 * 60

        let isImminent = current != nil
            || next.map { $0.start.timeIntervalSince(now) <= imminentThreshold } == true

        let offsetsMinutes: [Int]
        if isImminent {
            // Minute-by-minute ticks across the next hour so minutes-to-rain
            // and clearing countdowns update smoothly every minute.
            offsetsMinutes = Array(0...60)
        } else if let next, next.start.timeIntervalSince(now) <= 6 * 3600 {
            // 15-minute cadence across the next 2 hours while rain is hours out.
            offsetsMinutes = stride(from: 0, through: 120, by: 15).map { $0 }
        } else {
            // Dry sky: 30-minute cadence across 2 hours.
            offsetsMinutes = stride(from: 0, through: 120, by: 30).map { $0 }
        }

        let entries = offsetsMinutes.map { minuteOffset in
            let instant = now.addingTimeInterval(TimeInterval(minuteOffset * 60))
            return WatchRainSnapshot.from(forecast: forecast, at: instant, timeZone: timeZone)
        }

        let rawPoll = forecast.nextPollInterval(at: now)
        let clampedPoll = min(maximumRefreshInterval, max(minimumRefreshInterval, rawPoll))
        return Plan(
            entries: entries,
            nextRefreshDate: now.addingTimeInterval(clampedPoll)
        )
    }

    /// Builds a timeline plan from a fresh cached forecast, anchoring the next
    /// refresh date to `forecast.fetchedAt` so WidgetKit wakes on schedule
    /// relative to when the forecast was actually fetched.
    static func buildCachedPlan(
        from forecast: RainForecast,
        at now: Date,
        timeZone: TimeZone = .current
    ) -> Plan {
        let basePlan = buildPlan(from: forecast, at: now, timeZone: timeZone)
        let rawPoll = forecast.nextPollInterval(at: now)
        let clampedPoll = min(maximumRefreshInterval, max(minimumRefreshInterval, rawPoll))
        let anchoredRefresh = forecast.fetchedAt.addingTimeInterval(clampedPoll)
        let boundedRefresh = min(
            now.addingTimeInterval(clampedPoll),
            max(now.addingTimeInterval(60), anchoredRefresh)
        )
        return Plan(entries: basePlan.entries, nextRefreshDate: boundedRefresh)
    }

    static func unauthorizedPlan(at now: Date) -> Plan {
        let fallback = WatchRainSnapshot.unavailable(at: now, reason: "Enable Location")
        return Plan(
            entries: [fallback],
            nextRefreshDate: now.addingTimeInterval(unauthorizedRefreshInterval)
        )
    }

    static func resolveSnapshot(
        isAuthorized: Bool,
        store: WatchSnapshotStore,
        at now: Date,
        timeZone: TimeZone = .current,
        maxAge: TimeInterval = 60 * 60
    ) -> WatchRainSnapshot {
        guard isAuthorized else {
            store.clear()
            return WatchRainSnapshot.unavailable(at: now, reason: "Enable Location")
        }
        return store.loadForecast(maxAge: maxAge, at: now)
            .map { WatchRainSnapshot.from(forecast: $0, at: now, timeZone: timeZone) }
            ?? WatchRainSnapshot.placeholder(at: now)
    }

    /// Resolves a complication timeline by checking the shared App Group cache
    /// first when fresh, falling back to live WeatherKit fetch when the cache is
    /// empty/corrupt/stale, and falling back to an older cached forecast if the
    /// live fetch fails.
    static func resolveTimeline(
        isAuthorized: Bool,
        store: WatchSnapshotStore,
        clock: () -> Date = Date.init,
        timeZone: TimeZone = .current,
        freshCacheMaxAge: TimeInterval = WatchComplicationTimelineBuilder.freshCacheMaxAge,
        offlineFallbackMaxAge: TimeInterval = WatchComplicationTimelineBuilder.offlineFallbackMaxAge,
        fetchLive: () async throws -> RainForecast,
        isStillAuthorized: () -> Bool = { true }
    ) async -> TimelineResolution {
        let now = clock()
        guard isAuthorized else {
            store.clear()
            return TimelineResolution(source: .unauthorized, plan: unauthorizedPlan(at: now))
        }

        if let cached = store.loadForecast(maxAge: freshCacheMaxAge, at: now) {
            let plan = buildCachedPlan(from: cached, at: now, timeZone: timeZone)
            return TimelineResolution(source: .freshCache, plan: plan)
        }

        do {
            let forecast = try await fetchLive()
            guard isStillAuthorized() else {
                store.clear()
                return TimelineResolution(source: .unauthorized, plan: unauthorizedPlan(at: clock()))
            }
            store.save(forecast)
            let plan = buildPlan(from: forecast, at: forecast.fetchedAt, timeZone: timeZone)
            return TimelineResolution(source: .liveFetch, plan: plan)
        } catch WatchComplicationFetchError.unauthorized {
            store.clear()
            return TimelineResolution(source: .unauthorized, plan: unauthorizedPlan(at: clock()))
        } catch {
            let failureNow = clock()
            guard isStillAuthorized() else {
                store.clear()
                return TimelineResolution(source: .unauthorized, plan: unauthorizedPlan(at: failureNow))
            }
            if let cached = store.loadForecast(maxAge: offlineFallbackMaxAge, at: failureNow) {
                let fallback = buildPlan(from: cached, at: failureNow, timeZone: timeZone)
                let retryPlan = Plan(
                    entries: fallback.entries,
                    nextRefreshDate: failureNow.addingTimeInterval(offlineRetryInterval)
                )
                return TimelineResolution(source: .offlineCacheFallback, plan: retryPlan)
            } else {
                let unavailable = WatchRainSnapshot.unavailable(at: failureNow, reason: "Offline")
                return TimelineResolution(
                    source: .unavailableOffline,
                    plan: Plan(
                        entries: [unavailable],
                        nextRefreshDate: failureNow.addingTimeInterval(offlineRetryInterval)
                    )
                )
            }
        }
    }
}

// MARK: - Shared App Group Forecast Cache

/// Persists the most recent `RainForecast` in the shared Watch App Group
/// container (`group.com.willitrain.WillItRain`) so `WillItRainWatch` and
/// `WillItRainWatchWidgets` share fresh forecasts across processes and offline
/// fallbacks can re-evaluate live countdowns at `now`.
///
/// Falls back safely to `UserDefaults.standard` (or an injected fallback) when
/// the App Group container is unavailable, such as in unit-test host processes
/// or unsigned builds without the entitlement.
nonisolated final class WatchSnapshotStore: @unchecked Sendable {
    static let appGroupIdentifier = "group.com.willitrain.WillItRain"
    static let defaultKey = "watch_rain_forecast_v1"
    /// Small tolerance for minor backward clock adjustments while rejecting
    /// corrupt or far-future `fetchedAt` timestamps.
    static let maxFutureClockSkew: TimeInterval = 60

    private let defaults: UserDefaults
    private let key: String
    /// `true` when backed by the shared App Group `UserDefaults` suite rather
    /// than a process-local fallback store.
    let usesAppGroup: Bool

    init(
        defaults: UserDefaults = .standard,
        key: String = WatchSnapshotStore.defaultKey,
        usesAppGroup: Bool = false
    ) {
        self.defaults = defaults
        self.key = key
        self.usesAppGroup = usesAppGroup
    }

    /// Returns a store backed by the shared Watch App Group `UserDefaults`
    /// suite when the container is accessible, falling back safely to
    /// `fallback` when the container or suite is unavailable.
    static func shared(
        appGroupIdentifier: String = WatchSnapshotStore.appGroupIdentifier,
        key: String = WatchSnapshotStore.defaultKey,
        containerURL: (String) -> URL? = {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        },
        suiteFactory: (String) -> UserDefaults? = { UserDefaults(suiteName: $0) },
        fallback: UserDefaults = .standard
    ) -> WatchSnapshotStore {
        guard !appGroupIdentifier.isEmpty,
              containerURL(appGroupIdentifier) != nil,
              let sharedDefaults = suiteFactory(appGroupIdentifier) else {
            return WatchSnapshotStore(defaults: fallback, key: key, usesAppGroup: false)
        }
        return WatchSnapshotStore(defaults: sharedDefaults, key: key, usesAppGroup: true)
    }

    var hasStoredForecast: Bool {
        defaults.object(forKey: key) != nil
    }

    func save(_ forecast: RainForecast) {
        guard let data = try? JSONEncoder().encode(forecast) else { return }
        defaults.set(data, forKey: key)
    }

    func loadForecast(maxAge: TimeInterval = 60 * 60, at now: Date = Date()) -> RainForecast? {
        guard maxAge >= 0,
              let data = defaults.data(forKey: key),
              let forecast = try? JSONDecoder().decode(RainForecast.self, from: data) else {
            return nil
        }
        let age = now.timeIntervalSince(forecast.fetchedAt)
        guard age >= -Self.maxFutureClockSkew, age <= maxAge else { return nil }
        return forecast
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
