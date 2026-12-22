import SwiftUI
import UIKit
import Vision
import XCTest
@testable import WillItRain

/// Exercises the stateless Dynamic Island compact and expanded countdown views
/// across active, stale, already-expired, wintry, and long-countdown states in
/// a real `UIHostingController`.
@MainActor
final class LiveActivityCountdownViewTests: XCTestCase {

    private func makeState(
        statusText: String = "Rain incoming",
        countdownTarget: Date?,
        heroText: String? = nil,
        subBold: String = "Light rain",
        subRest: String = " · lasts about 20 min",
        boldFirst: Bool = true,
        rightText: String = "San Francisco",
        flagText: String? = nil,
        flagPosition: Double? = nil,
        precip: RainActivityAttributes.Precip? = .rain,
        phase: RainActivityAttributes.Phase? = nil
    ) -> RainActivityAttributes.ContentState {
        RainActivityAttributes.ContentState(
            statusText: statusText,
            countdownTarget: countdownTarget,
            heroText: heroText,
            subBold: subBold,
            subRest: subRest,
            boldFirst: boldFirst,
            rightText: rightText,
            segments: [.init(start: 0.1, end: 0.5)],
            windowMinutes: 90,
            midLabel: "+45 min",
            endLabel: "+90 min",
            flagText: flagText,
            flagPosition: flagPosition,
            precip: precip,
            phase: phase
        )
    }

    private struct DynamicIslandTestHarness: View {
        let state: RainActivityAttributes.ContentState
        let isStale: Bool

        var body: some View {
            let style = LAStyle.of(state)
            VStack(spacing: 16) {
                HStack(spacing: 24) {
                    // Compact pill (leading + camera gap + trailing)
                    HStack(spacing: 22) {
                        CompactLeadingPhaseView(state: state)
                        CompactCountdownView(state: state, isStale: isStale)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 37)
                    .background(Color.black, in: Capsule())
                    .overlay(Capsule().stroke(style.accent.opacity(0.45), lineWidth: 1))

                    // Minimal circle (36.7 pt)
                    MinimalPhaseView(state: state, isStale: isStale)
                        .frame(width: 37, height: 37)
                        .background(Color.black, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                }

                // Expanded card
                VStack(spacing: 12) {
                    HStack {
                        ExpandedLeadingView(state: state)
                        Spacer(minLength: 16)
                        if !state.rightText.isEmpty {
                            Text(state.rightText)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                        }
                    }
                    ExpandedCountdownRow(
                        state: state,
                        isStale: isStale,
                        fallbackText: "Updating"
                    )
                    SlimTrackView(state: state, showPhaseFlag: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(width: 356)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 28))
                .overlay(RoundedRectangle(cornerRadius: 28).stroke(style.accent.opacity(0.35), lineWidth: 1))
            }
            .padding(20)
            .frame(width: 400, height: 280)
            .background(Color(red: 0.12, green: 0.18, blue: 0.27))
        }
    }

    private func mount<V: View>(_ view: V) -> (UIWindow, UIHostingController<V>) {
        let controller = UIHostingController(rootView: view)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 400, height: 280)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 280))
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        return (window, controller)
    }

    private func snapshot(_ view: UIView) -> UIImage {
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
        return renderer.image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    private func recognizeText(in image: UIImage) throws -> [String] {
        guard let cgImage = image.cgImage else {
            XCTFail("Snapshot did not produce a CGImage")
            return []
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    private func maybeSaveEvidence(_ image: UIImage, name: String) {
        guard let dir = ProcessInfo.processInfo.environment["WIIR_EVIDENCE_DIR"], !dir.isEmpty,
              let data = image.pngData() else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
        try? data.write(to: url)
    }

    func testActiveCountdownRendersLiveTimer() async throws {
        let target = Date().addingTimeInterval(12 * 60 + 30)
        let state = makeState(statusText: "Rain incoming", countdownTarget: target)
        let (window, controller) = mount(DynamicIslandTestHarness(state: state, isStale: false))
        defer { window.isHidden = true }

        try await Task.sleep(for: .milliseconds(250))
        let image = snapshot(controller.view)
        maybeSaveEvidence(image, name: "after-di-active.png")
        let text = try recognizeText(in: image)

        XCTAssertTrue(
            text.contains { $0.contains("12:") },
            "Expected active MM:SS countdown, got: \(text)"
        )
        XCTAssertFalse(text.contains { $0.contains("0:00") }, "Active countdown must not show 0:00, got: \(text)")
    }

    func testStaleActivityHidesCountdownAndAvoidsStatusDuplication() async throws {
        let target = Date().addingTimeInterval(15 * 60)
        let state = makeState(statusText: "Raining now", countdownTarget: target)
        let (window, controller) = mount(DynamicIslandTestHarness(state: state, isStale: true))
        defer { window.isHidden = true }

        try await Task.sleep(for: .milliseconds(200))
        let staleImage = snapshot(controller.view)
        maybeSaveEvidence(staleImage, name: "after-di-stale.png")
        let staleText = try recognizeText(in: staleImage)

        XCTAssertFalse(
            staleText.contains { $0.contains(":") },
            "Stale Live Activity should hide the timer, got: \(staleText)"
        )
        XCTAssertTrue(
            staleText.contains { $0.localizedCaseInsensitiveContains("Updating") },
            "Stale expanded view should show Updating fallback, got: \(staleText)"
        )
        let statusCount = staleText.filter { $0.localizedCaseInsensitiveContains("Raining now") }.count
        XCTAssertEqual(statusCount, 1, "Expanded view must not duplicate statusText, got: \(staleText)")
    }

    func testAlreadyExpiredTargetRendersNonDuplicatingFallbackWithoutZero() async throws {
        let target = Date().addingTimeInterval(-10)
        let state = makeState(statusText: "Rain incoming", countdownTarget: target)
        let (window, controller) = mount(DynamicIslandTestHarness(state: state, isStale: false))
        defer { window.isHidden = true }

        try await Task.sleep(for: .milliseconds(200))
        let expiredImage = snapshot(controller.view)
        maybeSaveEvidence(expiredImage, name: "after-di-expired-render.png")
        let expiredText = try recognizeText(in: expiredImage)

        XCTAssertFalse(expiredText.contains { $0.contains("0:00") }, "Expired target must not show 0:00, got: \(expiredText)")
        XCTAssertTrue(
            expiredText.contains { $0.localizedCaseInsensitiveContains("Updating") },
            "Expired expanded view should show Updating fallback, got: \(expiredText)"
        )
        let dryNowCount = expiredText.filter { $0.localizedCaseInsensitiveContains("Dry now") }.count
        XCTAssertEqual(dryNowCount, 1, "Expanded view must not duplicate leading status, got: \(expiredText)")
    }

    func testWintryStaleActivityHidesCountdown() async throws {
        let target = Date().addingTimeInterval(10 * 60)
        let state = makeState(statusText: "Snow incoming", countdownTarget: target, precip: .wintry)
        let (window, controller) = mount(DynamicIslandTestHarness(state: state, isStale: true))
        defer { window.isHidden = true }

        try await Task.sleep(for: .milliseconds(200))
        let wintryImage = snapshot(controller.view)
        maybeSaveEvidence(wintryImage, name: "after-di-wintry-stale.png")
        let text = try recognizeText(in: wintryImage)

        XCTAssertFalse(text.contains { $0.contains(":") }, "Wintry stale activity should hide the timer, got: \(text)")
        XCTAssertTrue(
            text.contains { $0.localizedCaseInsensitiveContains("Updating") },
            "Wintry stale expanded view should show Updating fallback, got: \(text)"
        )
    }

    func testValidLongCountdownsStillRenderAccurately() async throws {
        for (minutes, expectedPrefix, filename) in [
            (60, "60:", "after-di-60m-countdown.png"),
            (75, "75:", "after-di-75m-countdown.png"),
        ] {
            let target = Date().addingTimeInterval(TimeInterval(minutes * 60 + 10))
            let state = makeState(statusText: "Raining now", countdownTarget: target)
            let (window, controller) = mount(DynamicIslandTestHarness(state: state, isStale: false))
            defer { window.isHidden = true }

            try await Task.sleep(for: .milliseconds(250))
            let image = snapshot(controller.view)
            maybeSaveEvidence(image, name: filename)
            let text = try recognizeText(in: image)

            let fallbackPrefix = "\(minutes - 1):"
            XCTAssertTrue(
                text.contains { $0.contains(expectedPrefix) || $0.contains(fallbackPrefix) },
                "Valid \(minutes)m10s countdown must still render MM:SS, got: \(text)"
            )
            XCTAssertFalse(text.contains { $0.contains("0:00") }, "Long countdown must not show 0:00, got: \(text)")
        }
    }

    func testApproachingAndStoppingStatesClearlyDistinguishStartsFromStops() async throws {
        let startState = makeState(
            statusText: "Rain incoming",
            countdownTarget: Date().addingTimeInterval(9 * 60 + 40),
            rightText: "San Francisco",
            flagText: "4:33",
            flagPosition: 0.2,
            precip: .rain,
            phase: .starting
        )
        let (startWin, startVC) = mount(DynamicIslandTestHarness(state: startState, isStale: false))
        defer { startWin.isHidden = true }
        try await Task.sleep(for: .milliseconds(250))
        let startImg = snapshot(startVC.view)
        maybeSaveEvidence(startImg, name: "after-stateA-rain.png")
        let startText = try recognizeText(in: startImg)
        XCTAssertTrue(startText.contains { $0.contains("Starts") }, "Compact should show Starts, got: \(startText)")
        XCTAssertTrue(startText.contains { $0.contains("Dry now") }, "Expanded leading should show Dry now, got: \(startText)")
        XCTAssertTrue(startText.contains { $0.contains("Rain starts in") }, "Expanded hero should show Rain starts in, got: \(startText)")
        XCTAssertTrue(startText.contains { $0.contains("Starts 4:33") }, "Track flag should show Starts 4:33, got: \(startText)")
        XCTAssertFalse(startText.contains { $0.contains("Rain stops in") }, "Approaching state must not say stops in, got: \(startText)")

        let stopState = makeState(
            statusText: "Raining now",
            countdownTarget: Date().addingTimeInterval(37 * 60 + 40),
            subBold: "stops around 4:33",
            subRest: "Raining · ",
            boldFirst: false,
            rightText: "Moderate",
            flagText: "4:33",
            flagPosition: 0.43,
            precip: .rain,
            phase: .stopping
        )
        let (stopWin, stopVC) = mount(DynamicIslandTestHarness(state: stopState, isStale: false))
        defer { stopWin.isHidden = true }
        try await Task.sleep(for: .milliseconds(250))
        let stopImg = snapshot(stopVC.view)
        maybeSaveEvidence(stopImg, name: "after-stateB-rain.png")
        let stopText = try recognizeText(in: stopImg)
        XCTAssertTrue(stopText.contains { $0.contains("Stops") }, "Compact should show Stops, got: \(stopText)")
        XCTAssertTrue(stopText.contains { $0.contains("Raining now") }, "Expanded leading should show Raining now, got: \(stopText)")
        XCTAssertTrue(stopText.contains { $0.contains("Rain stops in") }, "Expanded hero should show Rain stops in, got: \(stopText)")
        XCTAssertTrue(stopText.contains { $0.contains("Stops 4:33") }, "Track flag should show Stops 4:33, got: \(stopText)")
        XCTAssertFalse(stopText.contains { $0.contains("Rain starts in") }, "Active state must not say starts in, got: \(stopText)")
    }

    func testWintryAndLegacyPayloadsRenderExplicitDirectionLabels() async throws {
        let snowStart = makeState(
            statusText: "Snow incoming",
            countdownTarget: Date().addingTimeInterval(11 * 60 + 30),
            rightText: "Chicago",
            flagText: "5:10",
            flagPosition: 0.25,
            precip: .wintry,
            phase: .starting
        )
        let (snowWin, snowVC) = mount(DynamicIslandTestHarness(state: snowStart, isStale: false))
        defer { snowWin.isHidden = true }
        try await Task.sleep(for: .milliseconds(250))
        let snowImg = snapshot(snowVC.view)
        maybeSaveEvidence(snowImg, name: "after-stateAS-snow.png")
        let snowText = try recognizeText(in: snowImg)
        XCTAssertTrue(snowText.contains { $0.contains("Snow starts in") }, "Wintry starting should show Snow starts in, got: \(snowText)")
        XCTAssertTrue(snowText.contains { $0.contains("Starts") }, "Wintry compact should show Starts, got: \(snowText)")

        let legacyStop = makeState(
            statusText: "Raining now",
            countdownTarget: Date().addingTimeInterval(24 * 60 + 15),
            subBold: "stops around 4:33",
            subRest: "Raining · ",
            boldFirst: false,
            rightText: "Moderate",
            flagText: "4:33",
            flagPosition: 0.43,
            precip: nil,
            phase: nil
        )
        let (legacyWin, legacyVC) = mount(DynamicIslandTestHarness(state: legacyStop, isStale: false))
        defer { legacyWin.isHidden = true }
        try await Task.sleep(for: .milliseconds(250))
        let legacyImg = snapshot(legacyVC.view)
        maybeSaveEvidence(legacyImg, name: "after-stateBX-legacy.png")
        let legacyText = try recognizeText(in: legacyImg)
        XCTAssertTrue(legacyText.contains { $0.contains("Stops") }, "Legacy BX should infer Stops, got: \(legacyText)")
        XCTAssertTrue(legacyText.contains { $0.contains("Rain stops in") }, "Legacy BX should infer Rain stops in, got: \(legacyText)")
    }

    func testSubTwoMinuteSoonAndEndingAndNonCountdownStatesPreserveFallbacks() async throws {
        let soonState = makeState(
            statusText: "Rain incoming",
            countdownTarget: nil,
            heroText: "Soon",
            rightText: "San Francisco",
            flagText: nil,
            flagPosition: nil,
            precip: .rain,
            phase: .starting
        )
        let (soonWin, soonVC) = mount(DynamicIslandTestHarness(state: soonState, isStale: false))
        defer { soonWin.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))
        let soonImg = snapshot(soonVC.view)
        maybeSaveEvidence(soonImg, name: "after-soon.png")
        let soonText = try recognizeText(in: soonImg)
        XCTAssertTrue(soonText.contains { $0.contains("Soon") }, "Sub-2m approaching should show Soon, got: \(soonText)")
        XCTAssertFalse(soonText.contains { $0.contains("0:00") }, "Soon state must not show 0:00, got: \(soonText)")

        let endingState = makeState(
            statusText: "Raining now",
            countdownTarget: nil,
            heroText: "Ending",
            subBold: "stops in under 2 min",
            subRest: "Raining · ",
            boldFirst: false,
            rightText: "Light",
            flagText: nil,
            flagPosition: nil,
            precip: .rain,
            phase: .stopping
        )
        let (endWin, endVC) = mount(DynamicIslandTestHarness(state: endingState, isStale: false))
        defer { endWin.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))
        let endImg = snapshot(endVC.view)
        maybeSaveEvidence(endImg, name: "after-ending.png")
        let endText = try recognizeText(in: endImg)
        XCTAssertTrue(endText.contains { $0.contains("Ending") }, "Sub-2m stopping should show Ending, got: \(endText)")
        XCTAssertFalse(endText.contains { $0.contains("0:00") }, "Ending state must not show 0:00, got: \(endText)")
    }
}
