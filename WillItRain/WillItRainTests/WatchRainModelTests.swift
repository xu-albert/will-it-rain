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

    func testSharedStoreRoundTripsAcrossWatchAppAndWidgetInstances() throws {
        let sharedSuiteName = "WatchRainModelTests.shared.\(UUID().uuidString)"
        let fallbackSuiteName = "WatchRainModelTests.fallback.\(UUID().uuidString)"
        let sharedDefaults = UserDefaults(suiteName: sharedSuiteName)!
        let fallbackDefaults = UserDefaults(suiteName: fallbackSuiteName)!
        defer {
            sharedDefaults.removePersistentDomain(forName: sharedSuiteName)
            fallbackDefaults.removePersistentDomain(forName: fallbackSuiteName)
        }

        XCTAssertEqual(WatchSnapshotStore.appGroupIdentifier, "group.com.willitrain.WillItRain")

        let containerStub: (String) -> URL? = { groupID in
            XCTAssertEqual(groupID, WatchSnapshotStore.appGroupIdentifier)
            return URL(fileURLWithPath: "/tmp/\(groupID)")
        }
        let suiteStub: (String) -> UserDefaults? = { groupID in
            XCTAssertEqual(groupID, WatchSnapshotStore.appGroupIdentifier)
            return sharedDefaults
        }

        let watchAppStore = WatchSnapshotStore.shared(
            containerURL: containerStub,
            suiteFactory: suiteStub,
            fallback: fallbackDefaults
        )
        let watchWidgetStore = WatchSnapshotStore.shared(
            containerURL: containerStub,
            suiteFactory: suiteStub,
            fallback: fallbackDefaults
        )
        XCTAssertTrue(watchAppStore.usesAppGroup)
        XCTAssertTrue(watchWidgetStore.usesAppGroup)

        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 15..<35 {
            wet[m] = (0.85, 3.0, .rain)
        }
        let forecast = makeForecast(minuteWet: wet)
        watchAppStore.save(forecast)

        XCTAssertTrue(watchWidgetStore.hasStoredForecast)
        XCTAssertNil(fallbackDefaults.object(forKey: WatchSnapshotStore.defaultKey))

        let loaded = try XCTUnwrap(watchWidgetStore.loadForecast(maxAge: 3600, at: minute(2)))
        XCTAssertEqual(loaded.fetchedAt, now)
        XCTAssertEqual(loaded.locationName, "Seattle")
        let snap = WatchRainSnapshot.from(forecast: loaded, at: minute(2), timeZone: utc)
        XCTAssertEqual(snap.inlineText, "Rain in 13m")

        watchWidgetStore.clear()
        XCTAssertFalse(watchAppStore.hasStoredForecast)
        XCTAssertNil(watchAppStore.loadForecast(maxAge: 3600, at: minute(2)))
    }

    func testSnapshotStoreEmptyCorruptAndWrongTypePayloadsReturnNil() {
        let suiteName = "WatchRainModelTests.corrupt.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WatchSnapshotStore(defaults: defaults)
        XCTAssertFalse(store.hasStoredForecast)
        XCTAssertNil(store.loadForecast(maxAge: 3600, at: now))

        // Corrupt / non-JSON bytes
        defaults.set(Data("{not valid json".utf8), forKey: WatchSnapshotStore.defaultKey)
        XCTAssertTrue(store.hasStoredForecast)
        XCTAssertNil(store.loadForecast(maxAge: 3600, at: now))

        // Empty data payload
        defaults.set(Data(), forKey: WatchSnapshotStore.defaultKey)
        XCTAssertNil(store.loadForecast(maxAge: 3600, at: now))

        // Wrong UserDefaults value type
        defaults.set("wrong-type-string", forKey: WatchSnapshotStore.defaultKey)
        XCTAssertNil(store.loadForecast(maxAge: 3600, at: now))
    }

    func testSnapshotStoreStalenessBoundariesAndFutureClockSkew() {
        let suiteName = "WatchRainModelTests.staleness.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WatchSnapshotStore(defaults: defaults)
        let forecast = makeForecast()
        store.save(forecast)

        XCTAssertNotNil(store.loadForecast(maxAge: 300, at: now))
        XCTAssertNotNil(store.loadForecast(maxAge: 300, at: now.addingTimeInterval(300)))
        XCTAssertNil(store.loadForecast(maxAge: 300, at: now.addingTimeInterval(301)))
        XCTAssertNil(store.loadForecast(maxAge: -1, at: now))

        // Minor backward clock skew (within tolerance) is accepted; far-future timestamps are rejected
        XCTAssertNotNil(store.loadForecast(maxAge: 300, at: now.addingTimeInterval(-30)))
        XCTAssertNil(store.loadForecast(maxAge: 300, at: now.addingTimeInterval(-120)))
    }

    func testSharedStoreMissingContainerOrNilSuiteFallsBackGracefully() throws {
        let fallbackSuiteName = "WatchRainModelTests.missingContainer.\(UUID().uuidString)"
        let fallbackDefaults = UserDefaults(suiteName: fallbackSuiteName)!
        defer { fallbackDefaults.removePersistentDomain(forName: fallbackSuiteName) }

        // Missing container URL must not invoke suiteFactory or crash
        var suiteFactoryCalled = false
        let missingContainerStore = WatchSnapshotStore.shared(
            containerURL: { _ in nil },
            suiteFactory: { _ in
                suiteFactoryCalled = true
                return nil
            },
            fallback: fallbackDefaults
        )
        XCTAssertFalse(suiteFactoryCalled)
        XCTAssertFalse(missingContainerStore.usesAppGroup)

        let forecast = makeForecast()
        missingContainerStore.save(forecast)
        let loaded = try XCTUnwrap(missingContainerStore.loadForecast(maxAge: 3600, at: now))
        XCTAssertEqual(loaded.fetchedAt, now)

        // Container present but UserDefaults(suiteName:) returns nil
        let nilSuiteStore = WatchSnapshotStore.shared(
            containerURL: { _ in URL(fileURLWithPath: "/tmp/group") },
            suiteFactory: { _ in nil },
            fallback: fallbackDefaults
        )
        XCTAssertFalse(nilSuiteStore.usesAppGroup)
        XCTAssertNotNil(nilSuiteStore.loadForecast(maxAge: 3600, at: now))

        // Empty App Group identifier falls back safely
        let emptyGroupStore = WatchSnapshotStore.shared(
            appGroupIdentifier: "",
            fallback: fallbackDefaults
        )
        XCTAssertFalse(emptyGroupStore.usesAppGroup)

        // Default WatchSnapshotStore.shared() in the unentitled iOS test host falls back without crashing
        let hostDefaultStore = WatchSnapshotStore.shared()
        XCTAssertFalse(hostDefaultStore.usesAppGroup)
    }

    func testResolveTimelineUsesFreshSharedCacheWithoutLiveFetchAndAnchorsRefresh() async {
        let suiteName = "WatchRainModelTests.freshTimeline.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WatchSnapshotStore(defaults: defaults, usesAppGroup: true)
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 18..<43 {
            wet[m] = (0.85, 3.0, .rain)
        }
        store.save(makeForecast(minuteWet: wet))

        var liveFetchCount = 0
        let evalTime = minute(3)
        let resolution = await WatchComplicationTimelineBuilder.resolveTimeline(
            isAuthorized: true,
            store: store,
            clock: { evalTime },
            timeZone: utc,
            fetchLive: {
                liveFetchCount += 1
                return self.makeForecast()
            }
        )

        XCTAssertEqual(resolution.source, .freshCache)
        XCTAssertEqual(liveFetchCount, 0)
        XCTAssertEqual(resolution.plan.entries.first?.inlineText, "Rain in 15m")
        XCTAssertEqual(resolution.plan.entries.first?.date, evalTime)
        XCTAssertEqual(resolution.plan.entries.first?.fetchedAt, now)
        // Next refresh anchored to fetchedAt + 10 min (not evalTime + 10 min)
        XCTAssertEqual(resolution.plan.nextRefreshDate, minute(10))
    }

    func testResolveTimelineFetchesLiveWhenCacheIsEmptyCorruptOrStaleAndPersists() async throws {
        let suiteName = "WatchRainModelTests.liveTimeline.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WatchSnapshotStore(defaults: defaults, usesAppGroup: true)

        // 1. Empty cache triggers live fetch and persists to shared store
        let firstForecast = makeForecast()
        var fetchCount = 0
        let emptyResolution = await WatchComplicationTimelineBuilder.resolveTimeline(
            isAuthorized: true,
            store: store,
            clock: { self.now },
            timeZone: utc,
            fetchLive: {
                fetchCount += 1
                return firstForecast
            }
        )
        XCTAssertEqual(emptyResolution.source, .liveFetch)
        XCTAssertEqual(fetchCount, 1)
        XCTAssertNotNil(store.loadForecast(maxAge: 60, at: now))

        // 2. Stale cache (> freshCacheMaxAge) triggers live fetch and refreshes cache
        let laterTime = minute(6)
        let refreshedForecast = RainForecast(
            dataPoints: firstForecast.dataPoints,
            precipitationPeriods: firstForecast.precipitationPeriods,
            dailySummaries: [],
            currentCondition: .cloudy,
            currentType: .none,
            locationName: "",
            fetchedAt: laterTime,
            hasMinuteForecast: true
        )
        let staleResolution = await WatchComplicationTimelineBuilder.resolveTimeline(
            isAuthorized: true,
            store: store,
            clock: { laterTime },
            timeZone: utc,
            fetchLive: {
                fetchCount += 1
                return refreshedForecast
            }
        )
        XCTAssertEqual(staleResolution.source, .liveFetch)
        XCTAssertEqual(fetchCount, 2)
        let cachedAfterRefresh = try XCTUnwrap(store.loadForecast(maxAge: 60, at: laterTime))
        XCTAssertEqual(cachedAfterRefresh.fetchedAt, laterTime)

        // 3. Corrupt cache payload triggers live fetch cleanly without crashing
        defaults.set(Data("corrupt".utf8), forKey: WatchSnapshotStore.defaultKey)
        let corruptResolution = await WatchComplicationTimelineBuilder.resolveTimeline(
            isAuthorized: true,
            store: store,
            clock: { laterTime },
            timeZone: utc,
            fetchLive: {
                fetchCount += 1
                return refreshedForecast
            }
        )
        XCTAssertEqual(corruptResolution.source, .liveFetch)
        XCTAssertEqual(fetchCount, 3)
        XCTAssertNotNil(store.loadForecast(maxAge: 60, at: laterTime))
    }

    func testResolveTimelineFallsBackToStaleCacheWhenOfflineAndExpiresToUnavailable() async {
        struct OfflineError: Error {}

        let suiteName = "WatchRainModelTests.offlineTimeline.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WatchSnapshotStore(defaults: defaults, usesAppGroup: true)
        var wet: [Int: (Double, Double, PrecipitationType)] = [:]
        for m in 18..<43 {
            wet[m] = (0.85, 3.0, .rain)
        }
        store.save(makeForecast(minuteWet: wet))

        // 12 minutes old: stale for fast-path (> 5m) but valid for offline fallback (<= 2h)
        let offlineTime = minute(12)
        let fallbackResolution = await WatchComplicationTimelineBuilder.resolveTimeline(
            isAuthorized: true,
            store: store,
            clock: { offlineTime },
            timeZone: utc,
            fetchLive: { throw OfflineError() }
        )
        XCTAssertEqual(fallbackResolution.source, .offlineCacheFallback)
        XCTAssertEqual(fallbackResolution.plan.entries.first?.inlineText, "Rain in 6m")
        XCTAssertEqual(fallbackResolution.plan.entries.first?.fetchedAt, now)
        XCTAssertEqual(fallbackResolution.plan.entries.first?.date, offlineTime)
        XCTAssertEqual(
            fallbackResolution.plan.nextRefreshDate,
            offlineTime.addingTimeInterval(WatchComplicationTimelineBuilder.offlineRetryInterval)
        )

        // 121 minutes old: past offline fallback window -> unavailable "Offline"
        let expiredTime = minute(121)
        let unavailableResolution = await WatchComplicationTimelineBuilder.resolveTimeline(
            isAuthorized: true,
            store: store,
            clock: { expiredTime },
            timeZone: utc,
            fetchLive: { throw OfflineError() }
        )
        XCTAssertEqual(unavailableResolution.source, .unavailableOffline)
        XCTAssertEqual(unavailableResolution.plan.entries.count, 1)
        XCTAssertEqual(unavailableResolution.plan.entries.first?.phase, .unavailable)
        XCTAssertEqual(unavailableResolution.plan.entries.first?.detailLine, "Offline")
        XCTAssertEqual(
            unavailableResolution.plan.nextRefreshDate,
            expiredTime.addingTimeInterval(WatchComplicationTimelineBuilder.offlineRetryInterval)
        )
    }

    func testResolveSnapshotAndTimelineClearSharedCacheWhenUnauthorized() async {
        let suiteName = "WatchRainModelTests.unauthorized.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = WatchSnapshotStore(defaults: defaults, usesAppGroup: true)
        store.save(makeForecast())

        // Authorized snapshot reads from shared cache
        let authorizedSnap = WatchComplicationTimelineBuilder.resolveSnapshot(
            isAuthorized: true,
            store: store,
            at: minute(2),
            timeZone: utc
        )
        XCTAssertEqual(authorizedSnap.phase, .dry)
        XCTAssertEqual(authorizedSnap.fetchedAt, now)

        // Unauthorized snapshot clears shared cache and never exposes cached data
        let unauthorizedSnap = WatchComplicationTimelineBuilder.resolveSnapshot(
            isAuthorized: false,
            store: store,
            at: minute(2),
            timeZone: utc
        )
        XCTAssertEqual(unauthorizedSnap.phase, .unavailable)
        XCTAssertEqual(unauthorizedSnap.detailLine, "Enable Location")
        XCTAssertFalse(store.hasStoredForecast)

        // Unauthorized timeline clears shared cache without calling fetchLive
        store.save(makeForecast())
        var liveFetchCount = 0
        let unauthorizedTimeline = await WatchComplicationTimelineBuilder.resolveTimeline(
            isAuthorized: false,
            store: store,
            clock: { self.minute(1) },
            timeZone: utc,
            fetchLive: {
                liveFetchCount += 1
                return self.makeForecast()
            }
        )
        XCTAssertEqual(unauthorizedTimeline.source, .unauthorized)
        XCTAssertEqual(liveFetchCount, 0)
        XCTAssertFalse(store.hasStoredForecast)

        // Authorization revoked mid-fetch clears shared cache
        store.save(makeForecast())
        let midFetchUnauthorized = await WatchComplicationTimelineBuilder.resolveTimeline(
            isAuthorized: true,
            store: store,
            clock: { self.minute(10) },
            timeZone: utc,
            fetchLive: { throw WatchComplicationFetchError.unauthorized }
        )
        XCTAssertEqual(midFetchUnauthorized.source, .unauthorized)
        XCTAssertEqual(midFetchUnauthorized.plan.entries.first?.detailLine, "Enable Location")
        XCTAssertFalse(store.hasStoredForecast)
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
