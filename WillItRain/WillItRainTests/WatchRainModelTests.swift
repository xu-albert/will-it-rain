import XCTest
@testable import WillItRain

/// Deterministic, clock-injected tests for the watchOS companion app and
/// WidgetKit complication presentation/timeline logic in `Shared/WatchRainModel.swift`.
final class WatchRainModelTests: XCTestCase {

    /// 2023-11-14 22:00:00 UTC — on the top of an hour for clean arithmetic.
    private let now = Date(timeIntervalSince1970: 1_699_999_200)
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func minute(_ m: Int) -> Date {
        now.addingTimeInterval(TimeInterval(m * 60))
    }

    private func makeForecast(
        minuteWet: [Int: (prob: Double, mm: Double, type: PrecipitationType)] = [:],
        hourlyWet: [Int: (prob: Double, mm: Double, type: PrecipitationType)] = [:],
        includeMinuteForecast: Bool = true,
        hours: Int = 12,
        condition: WeatherCondition = .clear,
        defaultMinuteProb: Double = 0
    ) -> RainForecast {
        let minutePoints: [ChartDataPoint]? = includeMinuteForecast
            ? (0..<60).map { m in
                let spec = minuteWet[m]
                let mm = spec?.mm ?? 0
                let prob = spec?.prob ?? defaultMinuteProb
                let type = spec?.type ?? .none
                return ChartDataPoint(
                    date: minute(m),
                    probability: prob,
                    intensity: PrecipitationIntensity.from(millimetersPerHour: mm),
                    type: type,
                    precipitationAmount: mm,
                    resolution: .minute
                )
            }
            : nil

        let hourlyPoints: [ChartDataPoint] = (0..<hours).map { h in
            let spec = hourlyWet[h]
            let mm = spec?.mm ?? 0
            let prob = spec?.prob ?? 0
            let type = spec?.type ?? .none
            return ChartDataPoint(
                date: now.addingTimeInterval(TimeInterval(h * 3600)),
                probability: prob,
                intensity: PrecipitationIntensity.from(millimetersPerHour: mm),
                type: type,
                precipitationAmount: mm,
                resolution: .hour
            )
        }

        let merged = ForecastMerge.merge(minute: minutePoints, hourly: hourlyPoints, now: now)
        let periods = PrecipitationPeriod.detect(in: merged.dataPoints)
        return RainForecast(
            dataPoints: merged.dataPoints,
            precipitationPeriods: periods,
            dailySummaries: [],
            currentCondition: condition,
            currentType: periods.first { $0.contains(now) }?.type ?? .none,
            locationName: "Seattle",
            fetchedAt: now,
            hasMinuteForecast: merged.hasMinuteForecast
        )
    }

    // MARK: - Dry states

    func testDrySnapshotShowsDryForNowAndZeroPercentChance() {
        let forecast = makeForecast(condition: .clear)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .dry)
        XCTAssertEqual(snap.headline, "Dry for now")
        XCTAssertEqual(snap.shortStatus, "Dry for now")
        XCTAssertEqual(snap.inlineText, "Dry · 0%")
        XCTAssertEqual(snap.circularValue, "Dry")
        XCTAssertEqual(snap.cornerText, "Dry for now")
        XCTAssertNil(snap.windowSummary)
        XCTAssertNil(snap.gaugeProgress)
        XCTAssertEqual(snap.symbolName, "sun.max.fill")
        XCTAssertFalse(snap.isWintry)
        XCTAssertEqual(snap.buckets.count, 12)
        XCTAssertTrue(snap.buckets.allSatisfy { !$0.isWet && $0.intensityLevel == 0 })
    }

    func testDrySnapshotCarriesPeakNextHourProbabilityAndConditionSymbol() {
        let forecast = makeForecast(condition: .cloudy, defaultMinuteProb: 0.2)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .dry)
        XCTAssertEqual(snap.inlineText, "Dry · 20%")
        XCTAssertEqual(snap.rectangularFooter, "Next hour · 20%")
        XCTAssertEqual(snap.symbolName, "cloud.fill")
    }

    // MARK: - Approaching soon (minutes-to-rain)

    func testApproachingRainWithinHourProducesMinutesToRainCopyAndGauge() {
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 18..<43 {
            wet[m] = (0.85, 3.2, .rain) // moderate rain for 25 min
        }
        let forecast = makeForecast(minuteWet: wet, condition: .cloudy)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .approachingSoon)
        XCTAssertEqual(snap.headline, "Rain in 18 min")
        XCTAssertEqual(snap.shortStatus, "Rain in 18 min")
        XCTAssertEqual(snap.detailLine, "Moderate · lasts 25 min")
        XCTAssertEqual(snap.inlineText, "Rain in 18m")
        XCTAssertEqual(snap.circularValue, "18m")
        XCTAssertEqual(snap.cornerText, "Rain in 18m")
        XCTAssertEqual(snap.rectangularFooter, "Moderate · lasts 25m")
        XCTAssertEqual(snap.windowSummary, "10:18–10:43 · Moderate")
        XCTAssertEqual(snap.symbolName, "drop.fill")
        XCTAssertFalse(snap.isWintry)
        XCTAssertEqual(snap.gaugeProgress ?? 0, 42.0 / 60.0, accuracy: 0.001)

        // Closer to rain onset fills the countdown gauge further
        let closer = WatchRainSnapshot.from(forecast: forecast, at: minute(13), timeZone: utc)
        XCTAssertEqual(closer.headline, "Rain in 5 min")
        XCTAssertEqual(closer.inlineText, "Rain in 5m")
        XCTAssertEqual(closer.date, minute(13))
        XCTAssertEqual(closer.fetchedAt, now)
        XCTAssertGreaterThan(closer.gaugeProgress ?? 0, snap.gaugeProgress ?? 0)
    }

    func testApproachingSnowUsesWintryTreatmentAndSnowflake() {
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 12..<32 {
            wet[m] = (0.75, 1.2, .snow)
        }
        let forecast = makeForecast(minuteWet: wet)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .approachingSoon)
        XCTAssertTrue(snap.isWintry)
        XCTAssertEqual(snap.headline, "Snow in 12 min")
        XCTAssertEqual(snap.inlineText, "Snow in 12m")
        XCTAssertEqual(snap.symbolName, "snowflake")
        XCTAssertTrue(snap.buckets.contains { $0.isWet && $0.isWintry })
    }

    // MARK: - Currently precipitating

    func testCurrentlyRainingWithClearEndShowsClearingCountdown() {
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 0..<22 {
            wet[m] = (0.9, 8.0, .rain) // heavy rain clearing in 22 min
        }
        let forecast = makeForecast(minuteWet: wet, condition: .raining)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .precipitating)
        XCTAssertEqual(snap.headline, "Raining — clears in 22 min")
        XCTAssertEqual(snap.shortStatus, "Raining")
        XCTAssertEqual(snap.detailLine, "Heavy · stops ~10:22")
        XCTAssertEqual(snap.inlineText, "Rain · clears 22m")
        XCTAssertEqual(snap.circularValue, "22m")
        XCTAssertEqual(snap.cornerText, "Clears in 22m")
        XCTAssertEqual(snap.windowSummary, "Stops ~10:22 · Heavy")
        XCTAssertEqual(snap.symbolName, "cloud.rain.fill")
        XCTAssertEqual(snap.gaugeProgress ?? 0, 22.0 / 60.0, accuracy: 0.001)

        // Sub-minute clearing still pairs headline with intensity + approximate stop time
        let almostClear = WatchRainSnapshot.from(
            forecast: forecast,
            at: minute(21).addingTimeInterval(30),
            timeZone: utc
        )
        XCTAssertEqual(almostClear.phase, .precipitating)
        XCTAssertEqual(almostClear.headline, "Raining — clears soon")
        XCTAssertEqual(almostClear.detailLine, "Heavy · stops ~10:22")
        XCTAssertEqual(almostClear.circularValue, "<1m")
    }

    func testCurrentlySnowingWithClearEndFormatsDistinctDetailLine() {
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 0..<35 {
            wet[m] = (0.85, 3.2, .snow) // moderate snow clearing in 35 min
        }
        let forecast = makeForecast(minuteWet: wet, condition: .snowing)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .precipitating)
        XCTAssertTrue(snap.isWintry)
        XCTAssertEqual(snap.headline, "Snowing — clears in 35 min")
        XCTAssertEqual(snap.shortStatus, "Snowing")
        XCTAssertEqual(snap.detailLine, "Moderate · stops ~10:35")
        XCTAssertEqual(snap.inlineText, "Snow · clears 35m")
        XCTAssertEqual(snap.circularValue, "35m")
        XCTAssertEqual(snap.cornerText, "Clears in 35m")
        XCTAssertEqual(snap.windowSummary, "Stops ~10:35 · Moderate")
        XCTAssertEqual(snap.symbolName, "cloud.snow.fill")
        XCTAssertEqual(snap.gaugeProgress ?? 0, 35.0 / 60.0, accuracy: 0.001)
    }

    func testSteadyRainWithNoBreakInForecastShowsNoBreakCopy() {
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 0..<60 {
            wet[m] = (0.9, 2.0, .rain)
        }
        var hourly: [Int: (Double, Double, PrecipitationType)] = [:]
        for h in 0..<12 {
            hourly[h] = (0.9, 2.0, .rain)
        }
        let forecast = makeForecast(minuteWet: wet, hourlyWet: hourly, condition: .raining)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .precipitating)
        XCTAssertEqual(snap.headline, "Raining")
        XCTAssertEqual(snap.detailLine, "No break in next hour")
        XCTAssertEqual(snap.inlineText, "Rain now")
        XCTAssertEqual(snap.circularValue, "NOW")
        XCTAssertEqual(snap.cornerText, "Raining now")
    }

    func testNighttimePrecipitationClearingShowsMoonIcon() {
        var rainWet: [Int: (Double, Double, PrecipitationType)] = [:]
        var snowWet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 0..<15 {
            rainWet[m] = (0.9, 2.0, .rain)
            snowWet[m] = (0.9, 1.5, .snow)
        }

        let rainForecast = makeForecast(minuteWet: rainWet, condition: .rainingNight)
        let clearedRain = WatchRainSnapshot.from(forecast: rainForecast, at: minute(20), timeZone: utc)
        XCTAssertEqual(clearedRain.phase, .dry)
        XCTAssertEqual(clearedRain.symbolName, "moon.stars.fill")

        let snowForecast = makeForecast(minuteWet: snowWet, condition: .snowingNight)
        let clearedSnow = WatchRainSnapshot.from(forecast: snowForecast, at: minute(20), timeZone: utc)
        XCTAssertEqual(clearedSnow.phase, .dry)
        XCTAssertEqual(clearedSnow.symbolName, "moon.stars.fill")
    }

    // MARK: - Approaching later (> 60 min)

    func testRainThreeHoursOutShowsDryForNowWithUpcomingWindow() {
        let forecast = makeForecast(hourlyWet: [3: (0.8, 1.5, .rain)])
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .approachingLater)
        XCTAssertEqual(snap.headline, "Dry for now")
        XCTAssertEqual(snap.detailLine, "Rain in 3h · lasts 1h")
        XCTAssertEqual(snap.inlineText, "Dry · rain 3h")
        XCTAssertEqual(snap.circularValue, "3h")
        XCTAssertEqual(snap.cornerText, "Rain in 3h")
        XCTAssertEqual(snap.windowSummary, "1:00–2:00 · Light")
        XCTAssertNil(snap.gaugeProgress)
    }

    func testRainBeyondTwelveHoursKeepsComplicationConcise() {
        let forecast = makeForecast(hourlyWet: [18: (0.8, 1.5, .rain)], hours: 24)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.phase, .approachingLater)
        XCTAssertEqual(snap.headline, "Dry for now")
        XCTAssertEqual(snap.inlineText, "Dry · 0%")
        XCTAssertEqual(snap.circularValue, "Dry")
        XCTAssertEqual(snap.cornerText, "Dry for now")
    }

    func testOpenEndedUpcomingPeriodsOmitUnknownEndAndDuration() {
        let laterForecast = makeForecast(hourlyWet: [23: (0.8, 1.5, .rain)], hours: 24)
        let laterSnap = WatchRainSnapshot.from(forecast: laterForecast, at: now, timeZone: utc)

        XCTAssertEqual(laterSnap.phase, .approachingLater)
        XCTAssertEqual(laterSnap.detailLine, "Rain in 23h")
        XCTAssertEqual(laterSnap.windowSummary, "Starts ~9:00 · Light")
        XCTAssertEqual(laterSnap.rectangularFooter, "Rain in 23h")

        var minuteWet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 25..<60 {
            minuteWet[m] = (0.85, 3.0, .rain)
        }
        var hourlyWet: [Int: (Double, Double, PrecipitationType)] = [:]
        for h in 1..<6 {
            hourlyWet[h] = (0.85, 3.0, .rain)
        }
        let soonForecast = makeForecast(minuteWet: minuteWet, hourlyWet: hourlyWet, hours: 6)
        let soonSnap = WatchRainSnapshot.from(forecast: soonForecast, at: now, timeZone: utc)

        XCTAssertEqual(soonSnap.phase, .approachingSoon)
        XCTAssertEqual(soonSnap.headline, "Rain in 25 min")
        XCTAssertEqual(soonSnap.detailLine, "Moderate")
        XCTAssertEqual(soonSnap.windowSummary, "Starts ~10:25 · Moderate")
        XCTAssertEqual(soonSnap.rectangularFooter, "Moderate")
    }

    // MARK: - Sparkline buckets & hourly fallback

    func testSparklineBucketsReflectIntensityLevels() {
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        wet[0] = (0.7, 0.5, .rain)   // bucket 0: light -> 0.35
        wet[10] = (0.8, 3.0, .rain)  // bucket 2: moderate -> 0.68
        wet[20] = (0.9, 9.0, .rain)  // bucket 4: heavy -> 1.0
        let forecast = makeForecast(minuteWet: wet)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: now, timeZone: utc)

        XCTAssertEqual(snap.buckets.count, 12)
        XCTAssertEqual(snap.trackMidLabel, "+30m")
        XCTAssertEqual(snap.trackEndLabel, "+60m")
        XCTAssertEqual(snap.buckets[0].intensityLevel, 0.35, accuracy: 0.001)
        XCTAssertEqual(snap.buckets[1].intensityLevel, 0, accuracy: 0.001)
        XCTAssertEqual(snap.buckets[2].intensityLevel, 0.68, accuracy: 0.001)
        XCTAssertEqual(snap.buckets[4].intensityLevel, 1.0, accuracy: 0.001)
    }

    func testHourlyOnlyFallbackUsesSixHourlyBucketsAndDetectsNextHourRain() {
        let forecast = makeForecast(
            hourlyWet: [1: (0.8, 2.0, .rain)],
            includeMinuteForecast: false
        )
        let evalTime = minute(5)
        let snap = WatchRainSnapshot.from(forecast: forecast, at: evalTime, timeZone: utc)

        XCTAssertFalse(snap.hasMinuteForecast)
        XCTAssertEqual(snap.phase, .approachingSoon)
        XCTAssertEqual(snap.headline, "Rain in 55 min")
        XCTAssertEqual(snap.inlineText, "Rain in 55m")
        XCTAssertEqual(snap.buckets.count, 6)
        XCTAssertEqual(snap.trackMidLabel, "+3h")
        XCTAssertEqual(snap.trackEndLabel, "+6h")
        XCTAssertFalse(snap.buckets[0].isWet)
        XCTAssertTrue(snap.buckets[1].isWet)
    }

    func testUnconfirmedNowcastHorizonDoesNotTriggerCountdownOrMinuteCadence() {
        let evalTime = minute(5)
        let laggedMinutes: [ChartDataPoint] = (2..<62).map { m in
            ChartDataPoint(
                date: minute(m),
                probability: 0,
                intensity: .none,
                type: .none,
                precipitationAmount: 0,
                resolution: .minute
            )
        }
        let hourlyPoints: [ChartDataPoint] = (0..<6).map { h in
            let isWet = h == 1
            return ChartDataPoint(
                date: now.addingTimeInterval(TimeInterval(h * 3600)),
                probability: isWet ? 0.85 : 0,
                intensity: isWet ? .moderate : .none,
                type: isWet ? .rain : .none,
                precipitationAmount: isWet ? 3.0 : 0,
                resolution: .hour
            )
        }

        let merged = ForecastMerge.merge(minute: laggedMinutes, hourly: hourlyPoints, now: evalTime)
        let periods = PrecipitationPeriod.detect(in: merged.dataPoints)
        XCTAssertEqual(periods.count, 1)
        XCTAssertFalse(periods[0].isConfirmed)

        let forecast = RainForecast(
            dataPoints: merged.dataPoints,
            precipitationPeriods: periods,
            dailySummaries: [],
            currentCondition: .cloudy,
            currentType: .none,
            locationName: "Seattle",
            fetchedAt: evalTime,
            hasMinuteForecast: merged.hasMinuteForecast
        )

        let snap = WatchRainSnapshot.from(forecast: forecast, at: evalTime, timeZone: utc)
        XCTAssertEqual(snap.phase, .dry)
        XCTAssertEqual(snap.headline, "Dry for now")
        XCTAssertEqual(snap.inlineText, "Dry · 0%")
        XCTAssertEqual(snap.rectangularFooter, "Next hour · 0%")
        XCTAssertTrue(snap.buckets.allSatisfy { !$0.isWet && $0.intensityLevel == 0 })

        let plan = WatchComplicationTimelineBuilder.buildPlan(from: forecast, at: evalTime, timeZone: utc)
        XCTAssertEqual(plan.entries.count, 5)
        for entry in plan.entries {
            XCTAssertEqual(entry.phase, .dry)
            XCTAssertEqual(entry.inlineText, "Dry · 0%")
            XCTAssertEqual(entry.rectangularFooter, "Next hour · 0%")
            XCTAssertTrue(entry.buckets.allSatisfy { !$0.isWet && $0.intensityLevel == 0 })
        }
    }

    // MARK: - Deterministic WidgetKit timeline builder

    func testTimelineBuilderCountsDownEveryMinuteThroughRainStartAndClearing() {
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 18..<43 {
            wet[m] = (0.85, 3.0, .rain)
        }
        let forecast = makeForecast(minuteWet: wet)
        let plan = WatchComplicationTimelineBuilder.buildPlan(from: forecast, at: now, timeZone: utc)

        XCTAssertEqual(plan.entries.count, 61, "Minute-by-minute entries across the next hour")
        XCTAssertEqual(plan.entries[0].inlineText, "Rain in 18m")
        XCTAssertEqual(plan.entries[5].inlineText, "Rain in 13m")
        XCTAssertEqual(plan.entries[17].inlineText, "Rain in 1m")
        XCTAssertEqual(plan.entries[18].phase, .precipitating)
        XCTAssertEqual(plan.entries[18].inlineText, "Rain · clears 25m")
        XCTAssertEqual(plan.entries[42].inlineText, "Rain · clears 1m")
        XCTAssertEqual(plan.entries[43].phase, .dry)
        XCTAssertEqual(plan.entries[43].inlineText, "Dry · 0%")

        // Poll interval is clamped to at least 10 minutes to respect Watch WidgetKit budget
        XCTAssertEqual(plan.nextRefreshDate, now.addingTimeInterval(10 * 60))
    }

    func testTimelineBuilderRelaxesCadenceAndRefreshWhenDry() {
        let forecast = makeForecast()
        let plan = WatchComplicationTimelineBuilder.buildPlan(from: forecast, at: now, timeZone: utc)

        XCTAssertEqual(plan.entries.count, 5, "30-minute spacing over 2 hours when dry")
        XCTAssertEqual(plan.entries[1].date, minute(30))
        XCTAssertEqual(plan.nextRefreshDate, now.addingTimeInterval(60 * 60))
    }

    // MARK: - Forecast cache store

    func testSnapshotStoreRoundTripsAdvancesCountdownsAndHonorsMaxAge() throws {
        let suiteName = "WatchRainModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 18..<43 {
            wet[m] = (0.85, 3.0, .rain)
        }
        let forecast = makeForecast(minuteWet: wet)
        let store = WatchSnapshotStore(defaults: defaults)
        store.save(forecast)

        let cached = try XCTUnwrap(store.loadForecast(maxAge: 3600, at: minute(10)))
        let fallbackPlan = WatchComplicationTimelineBuilder.buildPlan(from: cached, at: minute(10), timeZone: utc)
        XCTAssertEqual(fallbackPlan.entries.count, 61)
        XCTAssertEqual(fallbackPlan.entries[0].inlineText, "Rain in 8m")
        XCTAssertEqual(fallbackPlan.entries[0].fetchedAt, now)
        XCTAssertEqual(fallbackPlan.entries[0].date, minute(10))
        XCTAssertEqual(fallbackPlan.entries[8].inlineText, "Rain · clears 25m")
        XCTAssertEqual(fallbackPlan.entries[33].phase, .dry)

        XCTAssertNil(store.loadForecast(maxAge: 3600, at: minute(61)))

        store.clear()
        XCTAssertNil(store.loadForecast(maxAge: 3600, at: now))
    }

    func testPlaceholderAndUnavailableSnapshotsAreWellFormed() {
        let placeholder = WatchRainSnapshot.placeholder(at: now)
        XCTAssertEqual(placeholder.phase, .approachingSoon)
        XCTAssertEqual(placeholder.buckets.count, 12)
        XCTAssertFalse(placeholder.inlineText.isEmpty)

        let unavailable = WatchRainSnapshot.unavailable(at: now)
        XCTAssertEqual(unavailable.phase, .unavailable)
        XCTAssertEqual(unavailable.buckets.count, 12)
        XCTAssertEqual(unavailable.circularValue, "--")
    }
}
