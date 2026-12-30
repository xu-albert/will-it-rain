import XCTest
@testable import WillItRain

/// `LiveActivityService.makeState` is pure over its inputs, so the content
/// state the app pushes into an activity can be pinned without ActivityKit.
/// What matters most here is `precip`: it is what the widget styles from, and
/// a period type that resolves to the wrong value draws a cyan track through a
/// snowstorm.
final class LiveActivityServiceTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func minutes(_ m: Int) -> Date {
        now.addingTimeInterval(TimeInterval(m * 60))
    }

    private func period(from start: Int, to end: Int, type: PrecipitationType) -> PrecipitationPeriod {
        PrecipitationPeriod(start: minutes(start), end: minutes(end), type: type, peakIntensity: .moderate)
    }

    private func forecast(periods: [PrecipitationPeriod]) -> RainForecast {
        let points = stride(from: 0, through: 4 * 60, by: 60).map { m in
            ChartDataPoint(date: minutes(m), probability: 0, intensity: .none, type: .none, precipitationAmount: 0)
        }
        return RainForecast(
            dataPoints: points,
            precipitationPeriods: periods,
            dailySummaries: [],
            currentCondition: .clear,
            currentType: periods.first { $0.contains(now) }?.type ?? .none,
            locationName: "Testville",
            fetchedAt: now
        )
    }

    private func state(periods: [PrecipitationPeriod]) throws -> RainActivityAttributes.ContentState {
        let sorted = periods.sorted { $0.start < $1.start }
        return try XCTUnwrap(
            LiveActivityService().makeState(
                now: now,
                periods: sorted,
                current: sorted.first { $0.contains(now) },
                forecast: forecast(periods: sorted)
            )
        )
    }

    // MARK: - State A: approaching

    func testApproachingRainIsRain() throws {
        let s = try state(periods: [period(from: 20, to: 50, type: .rain)])
        XCTAssertEqual(s.precip, .rain)
        XCTAssertEqual(s.phase, .starting)
        XCTAssertEqual(s.statusText, "Rain incoming")
    }

    func testApproachingSnowIsWintry() throws {
        let s = try state(periods: [period(from: 20, to: 50, type: .snow)])
        XCTAssertEqual(s.precip, .wintry)
        XCTAssertEqual(s.phase, .starting)
        XCTAssertEqual(s.statusText, "Snow incoming")
    }

    func testEveryIcyTypeIsWintryAndRainIsNot() throws {
        for type in [PrecipitationType.snow, .sleet, .hail, .mixed] {
            XCTAssertEqual(try state(periods: [period(from: 20, to: 50, type: type)]).precip, .wintry,
                           "\(type) should draw the wintry treatment")
        }
        XCTAssertEqual(try state(periods: [period(from: 20, to: 50, type: .rain)]).precip, .rain)
    }

    func testApproachingMixedReadsAsWintryMix() throws {
        let s = try state(periods: [period(from: 20, to: 50, type: .mixed)])
        XCTAssertEqual(s.statusText, "Wintry mix incoming")
        XCTAssertEqual(s.subBold, "Moderate wintry mix")
    }

    // MARK: - State B: falling now

    func testFallingSnowIsWintry() throws {
        let s = try state(periods: [period(from: -10, to: 30, type: .snow)])
        XCTAssertEqual(s.precip, .wintry)
        XCTAssertEqual(s.phase, .stopping)
        XCTAssertEqual(s.statusText, "Snowing now")
        XCTAssertEqual(s.subRest, "Snowing · ")
    }

    func testFallingMixedReadsAsWintryMix() throws {
        let s = try state(periods: [period(from: -10, to: 30, type: .mixed)])
        XCTAssertEqual(s.precip, .wintry)
        XCTAssertEqual(s.phase, .stopping)
        XCTAssertEqual(s.statusText, "Wintry mix now")
        XCTAssertEqual(s.subRest, "Wintry mix · ")
    }

    // MARK: - State C: intermittent

    func testIntermittentBurstsTakeTheirTypeFromTheNextBurst() throws {
        let snow = try state(periods: [period(from: 15, to: 25, type: .snow), period(from: 60, to: 80, type: .snow)])
        XCTAssertEqual(snow.precip, .wintry)
        XCTAssertEqual(snow.phase, .intermittent)
        XCTAssertEqual(snow.heroText, "Flurries")

        let sleet = try state(periods: [period(from: 15, to: 25, type: .sleet), period(from: 60, to: 80, type: .sleet)])
        XCTAssertEqual(sleet.precip, .wintry)
        XCTAssertEqual(sleet.phase, .intermittent)
        XCTAssertEqual(sleet.heroText, "Wintry mix")

        let rain = try state(periods: [period(from: 15, to: 25, type: .rain), period(from: 60, to: 80, type: .rain)])
        XCTAssertEqual(rain.precip, .rain)
        XCTAssertEqual(rain.phase, .intermittent)
        XCTAssertEqual(rain.heroText, "Showers")
    }

    /// The app never sends a state without `precip` or `phase`; only an older Worker does.
    func testEveryStateTheAppBuildsCarriesPrecip() throws {
        let states = [
            try state(periods: [period(from: 20, to: 50, type: .rain)]),
            try state(periods: [period(from: -10, to: 30, type: .rain)]),
            try state(periods: [period(from: 15, to: 25, type: .rain), period(from: 60, to: 80, type: .rain)]),
        ]
        XCTAssertTrue(states.allSatisfy { $0.precip != nil && $0.phase != nil })
    }

    // MARK: - Teardown

    func testEndAllUnregistersRemoteLiveActivityWhenActivitiesAreEnded() async {
        let unregistered = expectation(description: "remote Live Activity unregistered")
        let service = LiveActivityService(
            endActivities: { ["activity-1"] },
            unregisterRemoteActivity: { unregistered.fulfill() }
        )

        service.endAll()
        await fulfillment(of: [unregistered], timeout: 2)
    }

    func testEndAllSkipsRemoteUnregisterWhenNoActivitiesAreRunning() async {
        var unregisterCount = 0
        let service = LiveActivityService(
            endActivities: { [] },
            unregisterRemoteActivity: { unregisterCount += 1 }
        )

        service.endAll()
        await Task.yield()
        XCTAssertEqual(unregisterCount, 0)
    }

    // MARK: - Stale date & background refresh cadence

    func testStaleDateIsBoundedByCountdownTargetWithLeadBufferWhenSoonerThan45Minutes() throws {
        let s = try state(periods: [period(from: 10, to: 40, type: .rain)])
        let stale = LiveActivityService().makeStaleDate(now: now, state: s)
        XCTAssertEqual(stale, minutes(10).addingTimeInterval(-LiveActivityService.staleLeadInterval))
    }

    func testStaleDateCapsAt45MinutesWhenCountdownTargetIsFurtherOut() throws {
        let s = try state(periods: [period(from: 60, to: 90, type: .rain)])
        let stale = LiveActivityService().makeStaleDate(now: now, state: s)
        XCTAssertEqual(stale, minutes(45))
    }

    func testStaleDateDefaultsTo45MinutesWhenCountdownTargetIsNil() throws {
        let s = try state(periods: [period(from: 15, to: 25, type: .rain), period(from: 60, to: 80, type: .rain)])
        XCTAssertNil(s.countdownTarget)
        let stale = LiveActivityService().makeStaleDate(now: now, state: s)
        XCTAssertEqual(stale, minutes(45))
    }

    func testStaleDateClampsPastCountdownTargetToNowInsteadOf45Minutes() throws {
        var s = try state(periods: [period(from: 10, to: 40, type: .rain)])
        s.countdownTarget = now.addingTimeInterval(-30)
        let stale = LiveActivityService().makeStaleDate(now: now, state: s)
        XCTAssertEqual(stale, now)
    }

    func testBackgroundIntervalShortensToCountdownTargetWhenSoonerThanDefault() {
        XCTAssertEqual(
            BackgroundRefresh.backgroundInterval(defaultInterval: 15 * 60, countdownTarget: minutes(6), now: now),
            6 * 60
        )
        XCTAssertEqual(
            BackgroundRefresh.backgroundInterval(defaultInterval: 15 * 60, countdownTarget: minutes(30), now: now),
            15 * 60
        )
        XCTAssertEqual(
            BackgroundRefresh.backgroundInterval(defaultInterval: 15 * 60, countdownTarget: nil, now: now),
            15 * 60
        )
        XCTAssertEqual(
            BackgroundRefresh.backgroundInterval(defaultInterval: 15 * 60, countdownTarget: now.addingTimeInterval(-60), now: now),
            0
        )
    }

    func testShortTargetsBelowStaleFloorPlusLeadOmitCountdownToAvoidZeroFreeze() throws {
        let approachingSoon = try state(periods: [period(from: 1, to: 20, type: .rain)])
        XCTAssertNil(approachingSoon.countdownTarget)
        XCTAssertEqual(approachingSoon.heroText, "Soon")
        XCTAssertEqual(approachingSoon.phase, .starting)

        let endingSoon = try state(periods: [period(from: -10, to: 1, type: .rain)])
        XCTAssertNil(endingSoon.countdownTarget)
        XCTAssertEqual(endingSoon.heroText, "Ending")
        XCTAssertEqual(endingSoon.phase, .stopping)

        // 125 seconds sits inside the 120s OS staleDate floor + 15s lead buffer,
        // so it must omit countdownTarget rather than risk a 0:00 race.
        let insideBuffer = try state(periods: [
            PrecipitationPeriod(
                start: now.addingTimeInterval(125),
                end: minutes(20),
                type: .rain,
                peakIntensity: .moderate
            )
        ])
        XCTAssertNil(insideBuffer.countdownTarget)
        XCTAssertEqual(insideBuffer.heroText, "Soon")

        // 135 seconds (120s floor + 15s lead) keeps a live countdown whose staleDate
        // lands at now + 120s (15s ahead of target expiry).
        let atFloorPlusLead = try state(periods: [
            PrecipitationPeriod(
                start: now.addingTimeInterval(135),
                end: minutes(20),
                type: .rain,
                peakIntensity: .moderate
            )
        ])
        XCTAssertEqual(atFloorPlusLead.countdownTarget, now.addingTimeInterval(135))
        XCTAssertNil(atFloorPlusLead.heroText)
        XCTAssertEqual(atFloorPlusLead.phase, .starting)
        XCTAssertEqual(
            LiveActivityService().makeStaleDate(now: now, state: atFloorPlusLead),
            now.addingTimeInterval(120)
        )
    }
}
