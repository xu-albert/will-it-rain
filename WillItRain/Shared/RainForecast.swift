import Foundation

nonisolated enum PrecipitationType: String, Codable, Sendable {
    case rain = "Rain"
    case snow = "Snow"
    case hail = "Hail"
    case sleet = "Sleet"
    case mixed = "Mixed"
    case none = "None"

    var icon: String {
        switch self {
        case .rain: return "cloud.rain.fill"
        case .snow: return "cloud.snow.fill"
        case .hail: return "cloud.hail.fill"
        case .sleet: return "cloud.sleet.fill"
        case .mixed: return "cloud.sleet.fill"
        case .none: return "sun.max.fill"
        }
    }

    /// Everything with ice in it shares one Live Activity treatment.
    var isWintry: Bool {
        switch self {
        case .snow, .hail, .sleet, .mixed: return true
        case .rain, .none: return false
        }
    }
}

nonisolated enum PrecipitationIntensity: String, Comparable, Codable, Sendable {
    case none = "None"
    case light = "Light"
    case moderate = "Moderate"
    case heavy = "Heavy"

    var numericValue: Double {
        switch self {
        case .none: return 0
        case .light: return 1
        case .moderate: return 2
        case .heavy: return 3
        }
    }

    static func < (lhs: PrecipitationIntensity, rhs: PrecipitationIntensity) -> Bool {
        lhs.numericValue < rhs.numericValue
    }

    static func from(millimetersPerHour: Double) -> PrecipitationIntensity {
        switch millimetersPerHour {
        case ..<0.1: return .none
        case 0.1..<2.5: return .light
        case 2.5..<7.5: return .moderate
        default: return .heavy
        }
    }
}

nonisolated struct ChartDataPoint: Identifiable, Codable, Sendable {
    /// Which WeatherKit forecast a reading comes from, and how long a whole
    /// reading of it stands for.
    nonisolated enum Resolution: String, Codable, Sendable {
        case minute
        case hour

        var span: TimeInterval {
            switch self {
            case .minute: return 60
            case .hour: return 3600
            }
        }
    }

    private nonisolated enum CodingKeys: String, CodingKey {
        case date, probability, intensity, type, precipitationAmount, resolution, span
    }

    let id = UUID()
    let date: Date
    let probability: Double // 0–1
    let intensity: PrecipitationIntensity
    let type: PrecipitationType
    let precipitationAmount: Double // mm/hr
    /// A minute-forecast reading or an hourly one. The merged series mixes
    /// both; this is what tells the chart's two sections apart and what lets
    /// `PrecipitationPeriod.detect` tell an onset the nowcast saw from one
    /// sitting at its horizon.
    let resolution: Resolution
    /// How long this reading stands for, starting at `date`: its resolution's
    /// span, or what is left of its hour for the hourly reading that takes over
    /// where the minute data ends (see `ForecastMerge`). This is what makes
    /// "the hourly point that contains now" a well-defined thing.
    let span: TimeInterval

    init(
        date: Date,
        probability: Double,
        intensity: PrecipitationIntensity,
        type: PrecipitationType,
        precipitationAmount: Double,
        resolution: Resolution = .minute,
        span: TimeInterval? = nil
    ) {
        self.date = date
        self.probability = probability
        self.intensity = intensity
        self.type = type
        self.precipitationAmount = precipitationAmount
        self.resolution = resolution
        self.span = span ?? resolution.span
    }
}

nonisolated struct PrecipitationPeriod: Identifiable, Codable, Sendable {
    private nonisolated enum CodingKeys: String, CodingKey {
        case start, end, type, peakIntensity, isConfirmed
    }

    let id = UUID()
    let start: Date
    let end: Date
    let type: PrecipitationType
    let peakIntensity: PrecipitationIntensity
    /// Whether this period's onset is one the data has actually placed. False
    /// only for a period that begins on the hourly reading right after a
    /// minute-by-minute nowcast (looking through a sliver of the hour the
    /// nowcast's lag left uncovered, see `nowcastLagTolerance`): the merge
    /// dates that onset at the nowcast's horizon, which moves with every poll,
    /// so it is no event to alert on — a wet hour the nowcast never reached
    /// would be announced afresh each time the horizon moved. The hero line and
    /// the charts still show it; the alert gate and the Live Activity read
    /// `RainForecast.confirmedPeriods`. A wet hour further out begins on a
    /// whole hourly reading with a stable date and stays confirmed, as does
    /// every period where there is no nowcast at all.
    var isConfirmed: Bool = true

    /// How far behind the fetch the nowcast's first reading may be stamped.
    /// The hourly reading clipped to follow the nowcast can then be a sliver
    /// shorter than this: the tail of the hour the lag left uncovered, not an
    /// hour the nowcast has yet to reach. `detect` looks through such a sliver
    /// when judging whether a period begins right after the nowcast.
    static let nowcastLagTolerance: TimeInterval = 5 * 60

    func contains(_ date: Date) -> Bool {
        date >= start && date <= end
    }

    /// A point counts as precipitation when at least 0.1 mm/h is predicted
    /// OR when rain is more likely than not (`probability >= 0.5`). Keying off amount alone made the
    /// app show "Clear" when WeatherKit reported a high chance but a low probability-weighted amount —
    /// the "says nothing's happening when it's going to rain" bug. Adding the chance gate only *adds*
    /// detections (never removes), and 0.5 keeps marginal <50% forecasts from crying wolf. The Worker's
    /// `isWet` (backend/src/index.ts) uses the same two inclusive boundaries; change them together.
    static let likelyRainProbability = 0.5
    static let minimumWetMillimetersPerHour = 0.1

    static func isWet(probability: Double, millimetersPerHour: Double) -> Bool {
        millimetersPerHour >= minimumWetMillimetersPerHour || probability >= likelyRainProbability
    }

    /// Collapses a time-ordered series of points into contiguous wet stretches.
    ///
    /// This is the one seam everything downstream reads — the hero status, the alert
    /// gate, the Live Activity and the poll interval all derive from these periods.
    /// A period takes the type of its first wet point (a `.none` type on a wet reading
    /// is called rain) and its peak intensity across the stretch (a wet reading whose
    /// amount rounds to `.none` counts as light). It ends at the first dry point after
    /// it, or at the last point in the series when the rain outlasts the data.
    static func detect(in dataPoints: [ChartDataPoint]) -> [PrecipitationPeriod] {
        var periods: [PrecipitationPeriod] = []
        var periodStart: Date?
        var periodType: PrecipitationType = .none
        var peakIntensity: PrecipitationIntensity = .none
        var periodIsConfirmed = true

        for (index, point) in dataPoints.enumerated() {
            let isWet = Self.isWet(
                probability: point.probability,
                millimetersPerHour: point.precipitationAmount
            )
            if isWet {
                let intensity = point.intensity == .none ? .light : point.intensity
                if periodStart == nil {
                    periodStart = point.date
                    periodType = point.type == .none ? .rain : point.type
                    peakIntensity = intensity
                    periodIsConfirmed = !(point.resolution == .hour && followsTheNowcast(dataPoints, at: index))
                } else if intensity > peakIntensity {
                    peakIntensity = intensity
                }
            } else if let start = periodStart {
                periods.append(PrecipitationPeriod(
                    start: start,
                    end: point.date,
                    type: periodType,
                    peakIntensity: peakIntensity,
                    isConfirmed: periodIsConfirmed
                ))
                periodStart = nil
                peakIntensity = .none
            }
        }

        // Close any open period
        if let start = periodStart, let lastDate = dataPoints.last?.date {
            periods.append(PrecipitationPeriod(
                start: start,
                end: lastDate,
                type: periodType,
                peakIntensity: peakIntensity,
                isConfirmed: periodIsConfirmed
            ))
        }

        return periods
    }

    /// Whether the reading before `index` is a minute reading, looking through
    /// one hourly sliver shorter than `nowcastLagTolerance`.
    private static func followsTheNowcast(_ dataPoints: [ChartDataPoint], at index: Int) -> Bool {
        var i = index - 1
        if i >= 0, dataPoints[i].resolution == .hour, dataPoints[i].span < nowcastLagTolerance { i -= 1 }
        return i >= 0 && dataPoints[i].resolution == .minute
    }
}

nonisolated enum WeatherCondition: String, CaseIterable, Codable, Sendable {
    case clear
    case cloudy
    case raining
    case rainingNight
    case snowing
    case snowingNight
    case night

    var debugLabel: String {
        switch self {
        case .clear: return "Clear"
        case .cloudy: return "Cloudy"
        case .raining: return "Rain"
        case .rainingNight: return "Rain Night"
        case .snowing: return "Snow"
        case .snowingNight: return "Snow Night"
        case .night: return "Night"
        }
    }

    var gradientColors: (top: String, bottom: String) {
        switch self {
        case .clear: return ("LightBlueTop", "WhiteBottom")
        case .cloudy: return ("GrayBlueTop", "SlateBottom")
        case .raining: return ("DarkBlueGrayTop", "DeepNavyBottom")
        case .rainingNight: return ("DarkBlueGrayTop", "DeepNavyBottom")
        case .snowing: return ("CoolWhiteTop", "LightGrayBlueBottom")
        case .snowingNight: return ("DarkSlateTop", "DeepGrayBottom")
        case .night: return ("DarkIndigoTop", "NearBlackBottom")
        }
    }
}

nonisolated struct DaySummary: Identifiable, Codable, Sendable {
    private nonisolated enum CodingKeys: String, CodingKey {
        case date, precipChance, type, highTemp, lowTemp, timeZone
    }

    let id = UUID()
    let date: Date
    let precipChance: Double // 0–1
    let type: PrecipitationType
    let highTemp: Double? // Celsius
    let lowTemp: Double? // Celsius
    /// The forecast location's zone. `date` is midnight there, so read in the
    /// device's zone it can fall on the day before.
    var timeZone: TimeZone = .current

    init(
        date: Date,
        precipChance: Double,
        type: PrecipitationType,
        highTemp: Double?,
        lowTemp: Double?,
        timeZone: TimeZone = .current
    ) {
        self.date = date
        self.precipChance = precipChance
        self.type = type
        self.highTemp = highTemp
        self.lowTemp = lowTemp
        self.timeZone = timeZone
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decode(Date.self, forKey: .date)
        precipChance = try container.decode(Double.self, forKey: .precipChance)
        type = try container.decode(PrecipitationType.self, forKey: .type)
        highTemp = try container.decodeIfPresent(Double.self, forKey: .highTemp)
        lowTemp = try container.decodeIfPresent(Double.self, forKey: .lowTemp)
        // Older App Group cache payloads predate `timeZone`; fall back to `.current`
        // rather than discarding the cached forecast.
        timeZone = try container.decodeIfPresent(TimeZone.self, forKey: .timeZone) ?? .current
    }

    var dayName: String {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        return dayAbbreviation
    }

    var dayAbbreviation: String {
        let f = DateFormatter()
        f.timeZone = timeZone
        f.dateFormat = "EEE"
        return f.string(from: date)
    }
}

nonisolated struct RainForecast: Codable, Sendable {
    let dataPoints: [ChartDataPoint]
    let precipitationPeriods: [PrecipitationPeriod]
    let dailySummaries: [DaySummary]
    let currentCondition: WeatherCondition
    let currentType: PrecipitationType
    let locationName: String
    let fetchedAt: Date
    /// False where WeatherKit has no minute-by-minute forecast (it is regional).
    /// The data points then start at the hourly reading that contains `fetchedAt`
    /// instead of at the current minute, so the next hour is covered coarsely
    /// rather than not at all; see `ForecastMerge`. The UI says so.
    var hasMinuteForecast: Bool = true

    // Every time-dependent reading below takes the instant it is evaluated at, so
    // the same forecast can be asked what it means "now" and what it will mean in
    // ten minutes, and so the answers are testable. The argument-less forms read
    // the clock.

    var isCurrentlyPrecipitating: Bool { isPrecipitating(at: Date()) }

    func isPrecipitating(at now: Date) -> Bool {
        precipitationPeriods.contains { $0.contains(now) }
    }

    var currentPrecipitationPeriod: PrecipitationPeriod? { currentPrecipitationPeriod(at: Date()) }

    func currentPrecipitationPeriod(at now: Date) -> PrecipitationPeriod? {
        precipitationPeriods.first { $0.contains(now) }
    }

    var nextPrecipitationPeriod: PrecipitationPeriod? { nextPrecipitationPeriod(at: Date()) }

    func nextPrecipitationPeriod(at now: Date) -> PrecipitationPeriod? {
        precipitationPeriods.first { $0.start > now }
    }

    /// The periods the alert gate and the Live Activity act on; see
    /// `PrecipitationPeriod.isConfirmed` for the ones left to the hero line
    /// and the charts.
    var confirmedPeriods: [PrecipitationPeriod] { precipitationPeriods.filter(\.isConfirmed) }

    func currentConfirmedPrecipitationPeriod(at now: Date) -> PrecipitationPeriod? {
        confirmedPeriods.first { $0.contains(now) }
    }

    func nextConfirmedPrecipitationPeriod(at now: Date) -> PrecipitationPeriod? {
        confirmedPeriods.first { $0.start > now }
    }

    var heroStatus: (title: String, subtitle: String) {
        heroStatus(for: .clear)
    }

    func heroStatus(for condition: WeatherCondition, at now: Date = Date()) -> (title: String, subtitle: String) {
        // Currently precipitating
        if let current = currentPrecipitationPeriod(at: now) {
            let remaining = Int(current.end.timeIntervalSince(now) / 60)
            let stopsIn = Self.formatDuration(minutes: remaining)
            switch current.type {
            case .rain: return ("Raining", "Stops in \(stopsIn)")
            case .snow: return ("Snowing", "Stops in \(stopsIn)")
            case .hail: return ("Hailing", "Stops in \(stopsIn)")
            case .sleet: return ("Sleet", "Stops in \(stopsIn)")
            case .mixed: return ("Wintry mix", "Stops in \(stopsIn)")
            case .none: return ("Raining", "Stops in \(stopsIn)")
            }
        }

        // Precipitation coming
        if let next = nextPrecipitationPeriod(at: now) {
            let minutes = Int(next.start.timeIntervalSince(now) / 60)
            let timeStr = Self.formatDuration(minutes: minutes)
            let duration = Int(next.end.timeIntervalSince(next.start) / 60)
            let durationStr = "Will last \(Self.formatDuration(minutes: duration))"
            switch next.type {
            case .rain: return ("Rains in \(timeStr)", durationStr)
            case .snow: return ("Snows in \(timeStr)", durationStr)
            case .hail: return ("Hails in \(timeStr)", durationStr)
            case .sleet: return ("Sleet in \(timeStr)", durationStr)
            case .mixed: return ("Wintry mix in \(timeStr)", durationStr)
            case .none: return ("Rains in \(timeStr)", durationStr)
            }
        }

        // No precipitation — use condition for title
        let lastPoint = dataPoints.last?.date ?? now.addingTimeInterval(3600 * 12)
        let hours = max(1, Int(lastPoint.timeIntervalSince(now) / 3600))
        let title = condition == .cloudy ? "Cloudy" : "Clear"
        if hours >= 7 * 24 {
            return (title, "No rain expected this week")
        } else if hours >= 48 {
            let days = hours / 24
            return (title, "No rain for the next \(days) days")
        } else {
            return (title, "Chance of rain within 48 hours")
        }
    }

    /// Returns the adaptive poll interval in seconds based on current forecast conditions.
    func nextPollInterval(leadTimeMinutes: Int = 20, at now: Date = Date()) -> TimeInterval {
        // Currently raining
        if let current = currentPrecipitationPeriod(at: now) {
            let minsUntilEnd = current.end.timeIntervalSince(now) / 60
            if minsUntilEnd <= 10 { return 2 * 60 }
            if minsUntilEnd <= 30 { return 5 * 60 }
            return 15 * 60
        }

        // Rain coming
        if let next = nextPrecipitationPeriod(at: now) {
            let minsUntilStart = next.start.timeIntervalSince(now) / 60
            if minsUntilStart <= Double(leadTimeMinutes + 20) { return 5 * 60 }
            let hoursUntilStart = minsUntilStart / 60
            if hoursUntilStart <= 6 { return 30 * 60 }
        }

        // Clear 6+ hours or no rain
        return 60 * 60
    }

    static func formatDuration(minutes: Int) -> String {
        if minutes < 60 {
            return "\(minutes) min"
        }
        let totalHours = minutes / 60
        let m = minutes % 60
        if totalHours >= 48 {
            let d = totalHours / 24
            let h = totalHours % 24
            if h == 0 { return "\(d)d" }
            return "\(d)d \(h)h"
        }
        if m == 0 {
            return "\(totalHours)h"
        }
        return "\(totalHours)h \(m)m"
    }
}
