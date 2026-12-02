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
    let probability: Double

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
    let phase: Phase
    let precipType: PrecipitationType
    let condition: WeatherCondition
    let locationName: String
    let hasMinuteForecast: Bool

    /// Minutes until precipitation starts (when approaching) or clears (when
    /// precipitating with an observed end in the forecast window).
    let minutesUntilChange: Int?
    let durationMinutes: Int?
    let peakIntensity: PrecipitationIntensity
    let nextHourMaxChancePercent: Int
    let windowStart: Date?
    let windowEnd: Date?

    // Watch app copy
    let headline: String
    let shortStatus: String
    let detailLine: String
    let windowSummary: String?

    // Complication copy
    let inlineText: String
    let circularValue: String
    let circularLabel: String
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

    static func from(
        forecast: RainForecast,
        at now: Date,
        timeZone: TimeZone = .current
    ) -> WatchRainSnapshot {
        // Match LiveActivityService's `$0.end > now` boundary: `PrecipitationPeriod.detect`
        // stamps `end` at the first dry reading, so once `now` reaches an observed `end`
        // the shower has cleared rather than remaining stuck at "<1m".
        let current = forecast.currentPrecipitationPeriod(at: now).flatMap { period in
            Self.hasObservedEnd(for: period, in: forecast) && period.end <= now ? nil : period
        }
        let next = forecast.nextPrecipitationPeriod(at: now)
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
            let circularLabel: String
            let cornerText: String
            let rectangularFooter: String
            let gaugeProgress: Double?

            if let remaining = remainingMinutes {
                if remaining == 0 {
                    headline = "\(verb) — clears soon"
                    detailLine = "Clears soon"
                    inlineText = "\(shortNoun) · <1m"
                    circularValue = "<1m"
                    cornerText = "Clears soon"
                    gaugeProgress = 0.05
                } else {
                    let dur = Self.formatDuration(minutes: remaining)
                    let compact = Self.compactDuration(minutes: remaining)
                    headline = "\(verb) — clears in \(dur)"
                    detailLine = "Clears in \(dur)"
                    inlineText = "\(shortNoun) · clears \(compact)"
                    circularValue = compact
                    cornerText = "Clears in \(compact)"
                    gaugeProgress = remaining <= 60 ? max(0.05, Double(remaining) / 60.0) : 1.0
                }
                circularLabel = "END"
                windowSummary = "Stops ~\(stopTimeStr) · \(intensityWord)"
                rectangularFooter = "Stops ~\(stopTimeStr) · \(intensityWord)"
            } else {
                headline = verb
                detailLine = "No break in next hour"
                windowSummary = "Steady · \(intensityWord)"
                inlineText = "\(shortNoun) now"
                circularValue = "NOW"
                circularLabel = shortNoun.uppercased()
                cornerText = "\(verb) now"
                rectangularFooter = "No break · \(intensityWord)"
                gaugeProgress = 1.0
            }

            return WatchRainSnapshot(
                date: now,
                phase: .precipitating,
                precipType: current.type,
                condition: forecast.currentCondition,
                locationName: forecast.locationName,
                hasMinuteForecast: forecast.hasMinuteForecast,
                minutesUntilChange: remainingMinutes,
                durationMinutes: remainingMinutes,
                peakIntensity: current.peakIntensity,
                nextHourMaxChancePercent: maxChancePercent,
                windowStart: current.start,
                windowEnd: hasObservedEnd ? current.end : nil,
                headline: headline,
                shortStatus: verb,
                detailLine: detailLine,
                windowSummary: windowSummary,
                inlineText: inlineText,
                circularValue: circularValue,
                circularLabel: circularLabel,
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
            let duration = max(1, Int(next.end.timeIntervalSince(next.start) / 60))
            let noun = Self.noun(for: next.type)
            let shortNoun = Self.shortNoun(for: next.type)
            let intensityWord = next.peakIntensity == .none ? "Light" : next.peakIntensity.rawValue
            let startStr = Self.shortTime(next.start, timeZone: timeZone)
            let endStr = Self.shortTime(next.end, timeZone: timeZone)
            let durationStr = Self.formatDuration(minutes: duration)
            let compactDur = Self.compactDuration(minutes: duration)

            if minutesUntil <= Self.approachingSoonWindowMinutes {
                let startsStr = minutesUntil == 0 ? "soon" : "in \(Self.formatDuration(minutes: minutesUntil))"
                let compactStarts = minutesUntil == 0 ? "<1m" : Self.compactDuration(minutes: minutesUntil)
                let headline = minutesUntil == 0
                    ? "\(noun) starting"
                    : "\(noun) \(startsStr)"
                let inlineText = minutesUntil == 0
                    ? "\(shortNoun) starting"
                    : "\(shortNoun) in \(compactStarts)"
                let progress = Double(Self.approachingSoonWindowMinutes - min(Self.approachingSoonWindowMinutes, minutesUntil))
                    / Double(Self.approachingSoonWindowMinutes)

                return WatchRainSnapshot(
                    date: now,
                    phase: .approachingSoon,
                    precipType: next.type,
                    condition: forecast.currentCondition,
                    locationName: forecast.locationName,
                    hasMinuteForecast: forecast.hasMinuteForecast,
                    minutesUntilChange: minutesUntil,
                    durationMinutes: duration,
                    peakIntensity: next.peakIntensity,
                    nextHourMaxChancePercent: maxChancePercent,
                    windowStart: next.start,
                    windowEnd: next.end,
                    headline: headline,
                    shortStatus: headline,
                    detailLine: "\(intensityWord) · lasts \(durationStr)",
                    windowSummary: "\(startStr)–\(endStr) · \(intensityWord)",
                    inlineText: inlineText,
                    circularValue: compactStarts,
                    circularLabel: "IN",
                    cornerText: inlineText,
                    rectangularFooter: "\(intensityWord) · lasts \(compactDur)",
                    gaugeProgress: max(0.05, progress),
                    symbolName: next.type.isWintry ? "snowflake" : "drop.fill",
                    isWintry: next.type.isWintry,
                    buckets: buckets,
                    trackMidLabel: midLabel,
                    trackEndLabel: endLabel
                )
            } else {
                let compactStarts = Self.compactDuration(minutes: minutesUntil)
                let formattedStarts = Self.formatDuration(minutes: minutesUntil)
                let withinTwelveHours = minutesUntil <= 12 * 60
                let inlineText = withinTwelveHours
                    ? "Dry · \(shortNoun.lowercased()) \(compactStarts)"
                    : "Dry · \(maxChancePercent)%"
                let circularValue = withinTwelveHours ? compactStarts : "Dry"
                let circularLabel = withinTwelveHours ? shortNoun.uppercased() : "\(maxChancePercent)%"
                let cornerText = withinTwelveHours ? "\(shortNoun) in \(compactStarts)" : "Dry for now"
                let detailLine = "\(noun) in \(formattedStarts) · lasts \(durationStr)"

                return WatchRainSnapshot(
                    date: now,
                    phase: .approachingLater,
                    precipType: next.type,
                    condition: forecast.currentCondition,
                    locationName: forecast.locationName,
                    hasMinuteForecast: forecast.hasMinuteForecast,
                    minutesUntilChange: minutesUntil,
                    durationMinutes: duration,
                    peakIntensity: next.peakIntensity,
                    nextHourMaxChancePercent: maxChancePercent,
                    windowStart: next.start,
                    windowEnd: next.end,
                    headline: "Dry for now",
                    shortStatus: "Dry for now",
                    detailLine: detailLine,
                    windowSummary: "\(startStr)–\(endStr) · \(intensityWord)",
                    inlineText: inlineText,
                    circularValue: circularValue,
                    circularLabel: circularLabel,
                    cornerText: cornerText,
                    rectangularFooter: "\(shortNoun) in \(compactStarts) · \(compactDur)",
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
        case .night: drySymbol = "moon.stars.fill"
        default: drySymbol = "sun.max.fill"
        }

        return WatchRainSnapshot(
            date: now,
            phase: .dry,
            precipType: .none,
            condition: forecast.currentCondition,
            locationName: forecast.locationName,
            hasMinuteForecast: forecast.hasMinuteForecast,
            minutesUntilChange: nil,
            durationMinutes: nil,
            peakIntensity: .none,
            nextHourMaxChancePercent: maxChancePercent,
            windowStart: nil,
            windowEnd: nil,
            headline: "Dry for now",
            shortStatus: "Dry for now",
            detailLine: horizonText,
            windowSummary: nil,
            inlineText: "Dry · \(maxChancePercent)%",
            circularValue: "Dry",
            circularLabel: "\(maxChancePercent)%",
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
                isWintry: false,
                probability: wet ? 0.8 : 0.05
            )
        }
        return WatchRainSnapshot(
            date: now,
            phase: .approachingSoon,
            precipType: .rain,
            condition: .cloudy,
            locationName: "Nearby",
            hasMinuteForecast: true,
            minutesUntilChange: 18,
            durationMinutes: 25,
            peakIntensity: .moderate,
            nextHourMaxChancePercent: 80,
            windowStart: now.addingTimeInterval(18 * 60),
            windowEnd: now.addingTimeInterval(43 * 60),
            headline: "Rain in 18 min",
            shortStatus: "Rain in 18 min",
            detailLine: "Moderate · lasts 25 min",
            windowSummary: "Moderate · 25 min",
            inlineText: "Rain in 18m",
            circularValue: "18m",
            circularLabel: "IN",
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

    static func unavailable(at now: Date = Date(), reason: String = "Open app to update") -> WatchRainSnapshot {
        let emptyBuckets = (0..<12).map {
            WatchTimelineBucket(index: $0, intensityLevel: 0, isWet: false, isWintry: false, probability: 0)
        }
        return WatchRainSnapshot(
            date: now,
            phase: .unavailable,
            precipType: .none,
            condition: .clear,
            locationName: "",
            hasMinuteForecast: true,
            minutesUntilChange: nil,
            durationMinutes: nil,
            peakIntensity: .none,
            nextHourMaxChancePercent: 0,
            windowStart: nil,
            windowEnd: nil,
            headline: "Unavailable",
            shortStatus: "Gonna Rain?",
            detailLine: reason,
            windowSummary: nil,
            inlineText: "Gonna Rain?",
            circularValue: "--",
            circularLabel: "RAIN",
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

    private static func nextHourMaxChancePercent(in forecast: RainForecast, at now: Date) -> Int {
        let horizon = now.addingTimeInterval(3600)
        let relevant = forecast.dataPoints.filter { point in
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
                overlapping = forecast.dataPoints.filter { point in
                    let pointEnd = point.date.addingTimeInterval(point.span)
                    return pointEnd > start && point.date < end
                }
            } else {
                overlapping = forecast.dataPoints.filter { point in
                    let pointEnd = point.date.addingTimeInterval(point.span)
                    return point.date <= start && pointEnd > start
                }
            }

            var isWet = false
            var isWintry = false
            var peakIntensity: PrecipitationIntensity = .none
            var maxProb: Double = 0

            for point in overlapping {
                if point.probability > maxProb { maxProb = point.probability }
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
                isWintry: isWintry,
                probability: maxProb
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

    static func formatDuration(minutes: Int) -> String {
        if minutes < 60 {
            return "\(minutes) min"
        }
        let totalHours = minutes / 60
        let remainder = minutes % 60
        if totalHours >= 48 {
            let days = totalHours / 24
            let remHours = totalHours % 24
            return remHours == 0 ? "\(days)d" : "\(days)d \(remHours)h"
        }
        return remainder == 0 ? "\(totalHours)h" : "\(totalHours)h \(remainder)m"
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

/// Generates clock-injected complication timeline entries and reload policies
/// from a single `RainForecast`, so countdowns tick every minute on the watch
/// face without extra WeatherKit calls.
nonisolated enum WatchComplicationTimelineBuilder {
    struct Plan: Equatable, Sendable {
        let entries: [WatchRainSnapshot]
        let nextRefreshDate: Date
    }

    /// Minimum and maximum reload intervals to stay friendly to watchOS
    /// WidgetKit budget (~40–70 reloads/day).
    static let minimumRefreshInterval: TimeInterval = 10 * 60
    static let maximumRefreshInterval: TimeInterval = 60 * 60

    static func buildPlan(
        from forecast: RainForecast,
        at now: Date,
        timeZone: TimeZone = .current
    ) -> Plan {
        let current = forecast.currentPrecipitationPeriod(at: now)
        let next = forecast.nextPrecipitationPeriod(at: now)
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
}

// MARK: - Lightweight Snapshot Cache

/// Persists the most recent `WatchRainSnapshot` to an injected `UserDefaults`
/// so the watch app and complications can degrade gracefully when offline.
nonisolated final class WatchSnapshotStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "watch_rain_snapshot_v1") {
        self.defaults = defaults
        self.key = key
    }

    func save(_ snapshot: WatchRainSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
    }

    func load(maxAge: TimeInterval = 60 * 60, at now: Date = Date()) -> WatchRainSnapshot? {
        guard let data = defaults.data(forKey: key),
              let snapshot = try? JSONDecoder().decode(WatchRainSnapshot.self, from: data) else {
            return nil
        }
        guard now.timeIntervalSince(snapshot.date) <= maxAge else { return nil }
        return snapshot
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
