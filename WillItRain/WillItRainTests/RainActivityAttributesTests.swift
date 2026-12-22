import XCTest
@testable import WillItRain

/// The Live Activity payload contract between the Worker, the app and the
/// widget extension. `content-state` is JSON-decoded by ActivityKit straight
/// off the push, so what these pin is the wire shape, not a Swift convenience.
final class RainActivityAttributesTests: XCTestCase {

    private func state(
        statusText: String = "Rain incoming",
        countdownTarget: Date? = nil,
        heroText: String? = nil,
        subBold: String = "Rain expected",
        subRest: String = " · next hour",
        boldFirst: Bool = true,
        rightText: String = "",
        precip: RainActivityAttributes.Precip?,
        phase: RainActivityAttributes.Phase? = nil
    ) -> RainActivityAttributes.ContentState {
        .init(
            statusText: statusText,
            countdownTarget: countdownTarget,
            heroText: heroText,
            subBold: subBold,
            subRest: subRest,
            boldFirst: boldFirst,
            rightText: rightText,
            segments: [.init(start: 0.2, end: 0.6)],
            windowMinutes: 90,
            midLabel: "+45 min",
            endLabel: "+90 min",
            flagText: nil,
            flagPosition: nil,
            precip: precip,
            phase: phase
        )
    }

    /// A push from a Worker that predates `precip` carries no such key at all.
    /// If this ever fails to decode, ActivityKit drops the update silently and
    /// the card freezes — no crash, no log — which is why the field is Optional
    /// and why this test exists.
    func testPayloadWithoutPrecipStillDecodesAndRendersAsRain() throws {
        var json = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(state(precip: .rain))
        ) as! [String: Any]
        json.removeValue(forKey: "precip")
        XCTAssertNil(json["precip"])

        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(RainActivityAttributes.ContentState.self, from: data)

        XCTAssertNil(decoded.precip)
        XCTAssertEqual(LAStyle.of(decoded).glyph, LAStyle.rain.glyph)
    }

    func testPrecipEncodesAsTheBareStringsTheWorkerSends() throws {
        let rain = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(state(precip: .rain))
        ) as! [String: Any]
        XCTAssertEqual(rain["precip"] as? String, "rain")

        let wintry = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(state(precip: .wintry))
        ) as! [String: Any]
        XCTAssertEqual(wintry["precip"] as? String, "wintry")
    }

    func testWintryDecodesFromTheWorkerString() throws {
        var json = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(state(precip: nil))
        ) as! [String: Any]
        json["precip"] = "wintry"
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(RainActivityAttributes.ContentState.self, from: data)
        XCTAssertEqual(decoded.precip, .wintry)
    }

    /// Only an explicit `wintry` gets the pale treatment. `rain` and a missing
    /// value both draw what 1.1.1 drew.
    func testOnlyWintrySelectsTheWintryStyle() {
        XCTAssertEqual(LAStyle.of(state(precip: .wintry)).glyph, "snowflake")
        XCTAssertEqual(LAStyle.of(state(precip: .rain)).glyph, "drop.fill")
        XCTAssertEqual(LAStyle.of(state(precip: nil)).glyph, "drop.fill")
    }

    /// The DEBUG scenarios are the screenshot harness's fixtures; the BX one
    /// exists specifically to stand in for a legacy payload, so it must keep
    /// `precip` absent, and the S variants must keep it wintry.
    func testDebugScenariosCarryThePrecipTheirNamesPromise() {
        XCTAssertNil(LiveActivityService.DebugScenario.bLegacy.contentState.precip)
        XCTAssertEqual(LiveActivityService.DebugScenario.b.contentState.precip, .rain)
        XCTAssertEqual(LiveActivityService.DebugScenario.aWintry.contentState.precip, .wintry)
        XCTAssertEqual(LiveActivityService.DebugScenario.bWintry.contentState.precip, .wintry)
        XCTAssertEqual(LiveActivityService.DebugScenario.cWintry.contentState.precip, .wintry)

        // BX is B with precip and phase removed and nothing else changed.
        let b = LiveActivityService.DebugScenario.b.contentState
        let bx = LiveActivityService.DebugScenario.bLegacy.contentState
        XCTAssertEqual(bx.statusText, b.statusText)
        XCTAssertEqual(bx.segments, b.segments)
        XCTAssertEqual(bx.subRest, b.subRest)
        XCTAssertNil(bx.phase)
        XCTAssertEqual(bx.resolvedPhase, .stopping)
        XCTAssertEqual(LiveActivityService.DebugScenario.a.contentState.phase, .starting)
        XCTAssertEqual(b.phase, .stopping)
        XCTAssertEqual(LiveActivityService.DebugScenario.c.contentState.phase, .intermittent)
        XCTAssertEqual(LiveActivityService.DebugScenario.steady.contentState.phase, .steady)
        XCTAssertEqual(LiveActivityService.DebugScenario.ended.contentState.phase, .ended)
    }

    func testPhaseEncodesAndDecodesEveryWorkerString() throws {
        let pairs: [(RainActivityAttributes.Phase, String)] = [
            (.starting, "starting"),
            (.stopping, "stopping"),
            (.steady, "steady"),
            (.intermittent, "intermittent"),
            (.ended, "ended"),
        ]
        for (phase, raw) in pairs {
            let encoded = try JSONEncoder().encode(state(precip: .rain, phase: phase))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertEqual(json["phase"] as? String, raw)

            let decoded = try JSONDecoder().decode(RainActivityAttributes.ContentState.self, from: encoded)
            XCTAssertEqual(decoded.phase, phase)
            XCTAssertEqual(decoded.resolvedPhase, phase)
        }
    }

    func testPayloadWithoutPhaseDecodesAndInfersResolvedPhaseAcrossAllStates() throws {
        let future = Date(timeIntervalSince1970: 1_800_000_000)
        let cases: [(RainActivityAttributes.ContentState, RainActivityAttributes.Phase)] = [
            (state(statusText: "Rain incoming", countdownTarget: future, subBold: "Light rain", precip: .rain), .starting),
            (state(statusText: "Snow incoming", countdownTarget: future, subBold: "Light snow", precip: .wintry), .starting),
            (state(statusText: "Raining now", countdownTarget: future, subBold: "stops around 4:33", precip: .rain), .stopping),
            (state(statusText: "Snowing now", countdownTarget: future, subBold: "stops around 4:33", precip: .wintry), .stopping),
            (state(statusText: "Rain incoming", countdownTarget: nil, heroText: "Soon", precip: .rain), .starting),
            (state(statusText: "Snow incoming", countdownTarget: nil, heroText: "Soon", precip: .wintry), .starting),
            (state(statusText: "Raining now", countdownTarget: nil, heroText: "Ending", subBold: "stops in under 2 min", precip: .rain), .stopping),
            (state(statusText: "Raining now", countdownTarget: nil, heroText: "Raining", subBold: "no break in the next hour", precip: .rain), .steady),
            (state(statusText: "On & off", countdownTarget: nil, heroText: "Showers", subBold: "next burst in 8 min", precip: .rain), .intermittent),
            (state(statusText: "Rain ended", countdownTarget: nil, heroText: "Clear", subBold: "Rain has stopped", precip: .rain), .ended),
        ]

        for (fixture, expected) in cases {
            var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture)) as? [String: Any])
            json.removeValue(forKey: "phase")
            let data = try JSONSerialization.data(withJSONObject: json)
            let decoded = try JSONDecoder().decode(RainActivityAttributes.ContentState.self, from: data)
            XCTAssertNil(decoded.phase)
            XCTAssertEqual(decoded.resolvedPhase, expected, "Failed for statusText=\(fixture.statusText), heroText=\(fixture.heroText ?? "nil")")
        }
    }

    func testPrecipNounAndLeadPhrasesAcrossPrecipitationTypes() {
        let rainStart = state(statusText: "Rain incoming", precip: .rain, phase: .starting)
        XCTAssertEqual(rainStart.precipNoun, "Rain")
        XCTAssertEqual(rainStart.countdownLeadPhrase, "Rain starts in")

        let snowStart = state(statusText: "Snow incoming", precip: .wintry, phase: .starting)
        XCTAssertEqual(snowStart.precipNoun, "Snow")
        XCTAssertEqual(snowStart.countdownLeadPhrase, "Snow starts in")

        let wintryStop = state(statusText: "Wintry mix now", precip: .wintry, phase: .stopping)
        XCTAssertEqual(wintryStop.precipNoun, "Wintry mix")
        XCTAssertEqual(wintryStop.countdownLeadPhrase, "Wintry mix stops in")

        let hailStop = state(statusText: "Hailing now", precip: .wintry, phase: .stopping)
        XCTAssertEqual(hailStop.precipNoun, "Hail")
        XCTAssertEqual(hailStop.countdownLeadPhrase, "Hail stops in")

        let sleetStart = state(statusText: "Sleet incoming", precip: .wintry, phase: .starting)
        XCTAssertEqual(sleetStart.precipNoun, "Sleet")
        XCTAssertEqual(sleetStart.countdownLeadPhrase, "Sleet starts in")
    }

    func testVoiceOverSummariesAndPhaseFlagFormatting() {
        let start = state(
            statusText: "Rain incoming",
            subBold: "Light rain",
            subRest: " · lasts about 40 min",
            boldFirst: true,
            rightText: "San Francisco",
            precip: .rain,
            phase: .starting
        )
        XCTAssertEqual(start.compactLeadingAccessibilityLabel, "Rain starts in")
        XCTAssertEqual(start.phaseFlagText(for: "4:33"), "Starts 4:33")
        XCTAssertEqual(start.trackAccessibilitySummary, "Light rain, lasts about 40 min, San Francisco")
        XCTAssertEqual(start.staticAccessibilitySummary(isStale: false), "Rain starts soon")
        XCTAssertEqual(start.staticAccessibilitySummary(isStale: true), "Rain start time updating")

        let stop = state(
            statusText: "Raining now",
            subBold: "stops around 4:33",
            subRest: "Raining · ",
            boldFirst: false,
            rightText: "Moderate",
            precip: .rain,
            phase: .stopping
        )
        XCTAssertEqual(stop.compactLeadingAccessibilityLabel, "Rain stops in")
        XCTAssertEqual(stop.phaseFlagText(for: "4:33"), "Stops 4:33")
        XCTAssertEqual(stop.trackAccessibilitySummary, "Raining, stops around 4:33, Moderate")
        XCTAssertEqual(stop.staticAccessibilitySummary(isStale: false), "Rain ending soon")
        XCTAssertEqual(stop.staticAccessibilitySummary(isStale: true), "Rain stop time updating")

        let ended = state(
            statusText: "Snow ended",
            heroText: "Clear",
            subBold: "Snow has stopped",
            subRest: "",
            boldFirst: true,
            rightText: "",
            precip: .wintry,
            phase: .ended
        )
        XCTAssertEqual(ended.compactLeadingAccessibilityLabel, "Snow ended")
        XCTAssertEqual(ended.phaseFlagText(for: "4:33"), "4:33")
        XCTAssertEqual(ended.trackAccessibilitySummary, "Snow has stopped")
        XCTAssertEqual(ended.staticAccessibilitySummary(isStale: false), "Snow ended, clear")
    }

    /// `scripts/test-live-activity.sh` launches the card screen with the codes
    /// upper-cased and comma-joined, exactly as the scenario enum spells them.
    /// The parser accepts that shape and nothing else.
    func testCardPreviewParsesCommaJoinedCodesExactly() {
        let parsed = LiveActivityCardPreview.fromLaunchArgs(["-liveActivityCards", "A,BS,BX"])
        XCTAssertEqual(parsed?.scenarios, [.a, .bWintry, .bLegacy])

        XCTAssertNil(LiveActivityCardPreview.fromLaunchArgs(["-liveActivityCards", "a,bs"]))
        XCTAssertNil(LiveActivityCardPreview.fromLaunchArgs(["-liveActivityCards", "A BS"]))
        XCTAssertNil(LiveActivityCardPreview.fromLaunchArgs(["-liveActivityCards"]))
        XCTAssertNil(LiveActivityCardPreview.fromLaunchArgs([]))
    }
}
