import SwiftUI
import UIKit
import Vision
import XCTest
@testable import WillItRain

/// Exercises the Dynamic Island Compact, Minimal, and Expanded views across
/// approaching, active, wintry, legacy, non-countdown, stale, and expired
/// states in real `UIHostingController` instances. Each surface is OCR'd
/// independently so copy on one surface cannot mask regressions on another.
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

    private struct CompactSurface: View {
        let state: RainActivityAttributes.ContentState
        let isStale: Bool

        var body: some View {
            let style = LAStyle.of(state)
            HStack(spacing: 22) {
                CompactLeadingPhaseView(state: state)
                CompactCountdownView(state: state, isStale: isStale)
            }
            .padding(.horizontal, 14)
            .frame(height: 37)
            .background(Color.black, in: Capsule())
            .overlay(Capsule().stroke(style.accent.opacity(0.45), lineWidth: 1))
            // 2x scale keeps the exact 37 pt compact layout while giving Vision OCR
            // enough pixel height to distinguish 12 pt digits and colons cleanly.
            .scaleEffect(2.0)
            .frame(width: 360, height: 140)
            .background(Color(red: 0.12, green: 0.18, blue: 0.27))
        }
    }

    private struct MinimalSurface: View {
        let state: RainActivityAttributes.ContentState
        let isStale: Bool

        var body: some View {
            MinimalPhaseView(state: state, isStale: isStale)
                .frame(width: 37, height: 37)
                .background(Color.black, in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                // 2x scale keeps the exact 36.7 pt layout while giving Vision OCR
                // enough pixel height to read the 8.5 pt Start / Stop / Now label.
                .scaleEffect(2.0)
                .frame(width: 120, height: 120)
                .background(Color(red: 0.12, green: 0.18, blue: 0.27))
        }
    }

    private struct ExpandedSurface: View {
        let state: RainActivityAttributes.ContentState
        let isStale: Bool

        var body: some View {
            let style = LAStyle.of(state)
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
                SlimTrackView(state: state, showPhaseFlag: true, isStale: isStale)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(width: 356)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 28))
            .overlay(RoundedRectangle(cornerRadius: 28).stroke(style.accent.opacity(0.35), lineWidth: 1))
            .padding(16)
            .frame(width: 400, height: 190)
            .background(Color(red: 0.12, green: 0.18, blue: 0.27))
        }
    }

    private struct CompositeEvidenceHarness: View {
        let state: RainActivityAttributes.ContentState
        let isStale: Bool

        var body: some View {
            let style = LAStyle.of(state)
            VStack(spacing: 16) {
                HStack(spacing: 24) {
                    HStack(spacing: 22) {
                        CompactLeadingPhaseView(state: state)
                        CompactCountdownView(state: state, isStale: isStale)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 37)
                    .background(Color.black, in: Capsule())
                    .overlay(Capsule().stroke(style.accent.opacity(0.45), lineWidth: 1))

                    MinimalPhaseView(state: state, isStale: isStale)
                        .frame(width: 37, height: 37)
                        .background(Color.black, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                }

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
                    SlimTrackView(state: state, showPhaseFlag: true, isStale: isStale)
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

    private func mount<V: View>(_ view: V, size: CGSize) -> (UIWindow, UIHostingController<V>) {
        let controller = UIHostingController(rootView: view)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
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

    private func ocr<V: View>(_ view: V, size: CGSize, delayMs: Int = 200) async throws -> [String] {
        let (window, controller) = mount(view, size: size)
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(delayMs))
        return try recognizeText(in: snapshot(controller.view))
    }

    private func saveCompositeEvidence(state: RainActivityAttributes.ContentState, isStale: Bool, name: String) async throws {
        guard let dir = ProcessInfo.processInfo.environment["WIIR_EVIDENCE_DIR"], !dir.isEmpty else { return }
        let (window, controller) = mount(CompositeEvidenceHarness(state: state, isStale: isStale), size: CGSize(width: 400, height: 280))
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))
        maybeSaveEvidence(snapshot(controller.view), name: name)
    }

    func testActiveCountdownRendersLiveTimer() async throws {
        let target = Date().addingTimeInterval(12 * 60 + 30)
        let state = makeState(statusText: "Rain incoming", countdownTarget: target, phase: .starting)
        let compact = try await ocr(CompactSurface(state: state, isStale: false), size: CGSize(width: 360, height: 140), delayMs: 250)
        let expanded = try await ocr(ExpandedSurface(state: state, isStale: false), size: CGSize(width: 400, height: 190), delayMs: 250)
        try await saveCompositeEvidence(state: state, isStale: false, name: "after-di-active.png")

        XCTAssertTrue(compact.contains { $0.contains("12:") }, "Compact should render MM:SS countdown, got: \(compact)")
        XCTAssertTrue(expanded.contains { $0.contains("12:") }, "Expanded should render MM:SS countdown, got: \(expanded)")
        XCTAssertFalse(compact.contains { $0.contains("0:00") }, "Compact must not show 0:00, got: \(compact)")
        XCTAssertFalse(expanded.contains { $0.contains("0:00") }, "Expanded must not show 0:00, got: \(expanded)")
        XCTAssertFalse(
            expanded.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "min" },
            "Expanded hero countdown must omit trailing min unit, got: \(expanded)"
        )
    }

    func testStaleActivityHidesCountdownAndAvoidsDanglingPhraseOrDuplication() async throws {
        let target = Date().addingTimeInterval(15 * 60)
        let stopState = makeState(
            statusText: "Raining now",
            countdownTarget: target,
            flagText: "7:50 PM",
            flagPosition: 0.4,
            phase: .stopping
        )
        let compact = try await ocr(CompactSurface(state: stopState, isStale: true), size: CGSize(width: 360, height: 140))
        let expanded = try await ocr(ExpandedSurface(state: stopState, isStale: true), size: CGSize(width: 400, height: 190))
        try await saveCompositeEvidence(state: stopState, isStale: true, name: "after-di-stale.png")

        XCTAssertFalse(compact.contains { $0.contains(":") }, "Stale Compact must hide timer, got: \(compact)")
        XCTAssertFalse(expanded.contains { $0.contains(":") }, "Stale Expanded must hide timer and stale track flag, got: \(expanded)")
        XCTAssertFalse(expanded.contains { $0.contains("7:50") }, "Stale Expanded must hide stale track flag, got: \(expanded)")
        XCTAssertTrue(expanded.contains { $0.localizedCaseInsensitiveContains("Updating") }, "Stale Expanded should show Updating, got: \(expanded)")
        XCTAssertTrue(expanded.contains { $0.contains("Rain stops") }, "Stale Expanded should show Rain stops (no dangling 'in'), got: \(expanded)")
        XCTAssertFalse(expanded.contains { $0.contains("Rain stops in") }, "Stale Expanded must not show dangling 'Rain stops in', got: \(expanded)")
        let statusCount = expanded.filter { $0.localizedCaseInsensitiveContains("Raining now") }.count
        XCTAssertEqual(statusCount, 1, "Stale Expanded must not duplicate Raining now, got: \(expanded)")

        // Stale steady rain must also avoid duplicating Raining now between leading and bottom hero.
        let steadyStale = makeState(
            statusText: "Raining now",
            countdownTarget: nil,
            heroText: "Raining",
            subBold: "no break in the next hour",
            precip: .rain,
            phase: .steady
        )
        let steadyExpanded = try await ocr(ExpandedSurface(state: steadyStale, isStale: true), size: CGSize(width: 400, height: 190))
        XCTAssertEqual(
            steadyExpanded.filter { $0.localizedCaseInsensitiveContains("Raining now") }.count,
            1,
            "Stale steady Expanded must not duplicate Raining now, got: \(steadyExpanded)"
        )
        XCTAssertTrue(steadyExpanded.contains { $0.contains("Steady rain") }, "Stale steady Expanded should show Steady rain, got: \(steadyExpanded)")
    }

    func testAlreadyExpiredTargetRendersNonDuplicatingFallbackWithoutZero() async throws {
        let target = Date().addingTimeInterval(-10)
        let state = makeState(
            statusText: "Rain incoming",
            countdownTarget: target,
            flagText: "7:50 PM",
            flagPosition: 0.4,
            phase: .starting
        )
        let compact = try await ocr(CompactSurface(state: state, isStale: false), size: CGSize(width: 360, height: 140))
        let expanded = try await ocr(ExpandedSurface(state: state, isStale: false), size: CGSize(width: 400, height: 190))
        try await saveCompositeEvidence(state: state, isStale: false, name: "after-di-expired-render.png")

        XCTAssertFalse(compact.contains { $0.contains("0:00") || $0.contains(":") }, "Expired Compact must hide timer, got: \(compact)")
        XCTAssertFalse(expanded.contains { $0.contains("0:00") || $0.contains(":") }, "Expired Expanded must hide timer and stale track flag, got: \(expanded)")
        XCTAssertTrue(expanded.contains { $0.localizedCaseInsensitiveContains("Updating") }, "Expired Expanded should show Updating, got: \(expanded)")
        XCTAssertFalse(expanded.contains { $0.contains("Rain starts in") }, "Expired Expanded must not show dangling 'Rain starts in', got: \(expanded)")
        XCTAssertEqual(expanded.filter { $0.localizedCaseInsensitiveContains("Dry now") }.count, 1, "Expanded must not duplicate leading status, got: \(expanded)")
    }

    func testWintryStaleActivityHidesCountdown() async throws {
        let target = Date().addingTimeInterval(10 * 60)
        let state = makeState(statusText: "Snow incoming", countdownTarget: target, precip: .wintry)
        let compact = try await ocr(CompactSurface(state: state, isStale: true), size: CGSize(width: 360, height: 140))
        let expanded = try await ocr(ExpandedSurface(state: state, isStale: true), size: CGSize(width: 400, height: 190))
        try await saveCompositeEvidence(state: state, isStale: true, name: "after-di-wintry-stale.png")

        XCTAssertFalse(compact.contains { $0.contains(":") }, "Wintry stale Compact must hide timer, got: \(compact)")
        XCTAssertFalse(expanded.contains { $0.contains(":") }, "Wintry stale Expanded must hide timer, got: \(expanded)")
        XCTAssertTrue(expanded.contains { $0.localizedCaseInsensitiveContains("Updating") }, "Wintry stale Expanded should show Updating, got: \(expanded)")
        XCTAssertTrue(expanded.contains { $0.contains("Dry now") }, "Snow incoming with nil phase must resolve to starting/Dry now, got: \(expanded)")
    }

    func testValidLongCountdownsStillRenderAccurately() async throws {
        for (minutes, expectedPrefix, filename) in [
            (60, "60:", "after-di-60m-countdown.png"),
            (75, "75:", "after-di-75m-countdown.png"),
        ] {
            let target = Date().addingTimeInterval(TimeInterval(minutes * 60 + 10))
            let state = makeState(statusText: "Raining now", countdownTarget: target, phase: .stopping)
            let compact = try await ocr(CompactSurface(state: state, isStale: false), size: CGSize(width: 360, height: 140), delayMs: 250)
            let expanded = try await ocr(ExpandedSurface(state: state, isStale: false), size: CGSize(width: 400, height: 190), delayMs: 250)
            try await saveCompositeEvidence(state: state, isStale: false, name: filename)

            let fallbackPrefix = "\(minutes - 1):"
            XCTAssertTrue(
                compact.contains { $0.contains(expectedPrefix) || $0.contains(fallbackPrefix) },
                "Compact \(minutes)m10s countdown must render MM:SS, got: \(compact)"
            )
            XCTAssertTrue(
                expanded.contains { $0.contains(expectedPrefix) || $0.contains(fallbackPrefix) },
                "Expanded \(minutes)m10s countdown must render MM:SS, got: \(expanded)"
            )
            XCTAssertFalse(compact.contains { $0.contains("0:00") } || expanded.contains { $0.contains("0:00") })
        }
    }

    func testApproachingAndStoppingStatesIndependentlyDistinguishStartsFromStops() async throws {
        let startState = makeState(
            statusText: "Rain incoming",
            countdownTarget: Date().addingTimeInterval(9 * 60 + 40),
            rightText: "San Francisco",
            flagText: "4:33",
            flagPosition: 0.2,
            precip: .rain,
            phase: .starting
        )
        let startCompact = try await ocr(CompactSurface(state: startState, isStale: false), size: CGSize(width: 360, height: 140), delayMs: 250)
        let startMinimal = try await ocr(MinimalSurface(state: startState, isStale: false), size: CGSize(width: 120, height: 120))
        let startExpanded = try await ocr(ExpandedSurface(state: startState, isStale: false), size: CGSize(width: 400, height: 190), delayMs: 250)
        try await saveCompositeEvidence(state: startState, isStale: false, name: "after-stateA-rain.png")

        XCTAssertTrue(startCompact.contains { $0.contains("Starts") }, "Compact alone must show Starts, got: \(startCompact)")
        XCTAssertTrue(startCompact.contains { $0.contains("9:") }, "Compact alone must show countdown, got: \(startCompact)")
        XCTAssertTrue(startMinimal.contains { $0.contains("Start") }, "Minimal alone must show Start, got: \(startMinimal)")
        XCTAssertTrue(startExpanded.contains { $0.contains("Dry now") }, "Expanded leading must show Dry now, got: \(startExpanded)")
        XCTAssertTrue(startExpanded.contains { $0.contains("Rain starts in") }, "Expanded hero must show Rain starts in, got: \(startExpanded)")
        XCTAssertTrue(startExpanded.contains { $0.contains("Starts 4:33") }, "Track flag must show Starts 4:33, got: \(startExpanded)")
        XCTAssertFalse(startExpanded.contains { $0.contains("Rain stops in") })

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
        let stopCompact = try await ocr(CompactSurface(state: stopState, isStale: false), size: CGSize(width: 360, height: 140), delayMs: 250)
        let stopMinimal = try await ocr(MinimalSurface(state: stopState, isStale: false), size: CGSize(width: 120, height: 120))
        let stopExpanded = try await ocr(ExpandedSurface(state: stopState, isStale: false), size: CGSize(width: 400, height: 190), delayMs: 250)
        try await saveCompositeEvidence(state: stopState, isStale: false, name: "after-stateB-rain.png")

        XCTAssertTrue(stopCompact.contains { $0.contains("Stops") }, "Compact alone must show Stops, got: \(stopCompact)")
        XCTAssertTrue(stopCompact.contains { $0.contains("37:") }, "Compact alone must show countdown, got: \(stopCompact)")
        XCTAssertTrue(stopMinimal.contains { $0.contains("Stop") }, "Minimal alone must show Stop, got: \(stopMinimal)")
        XCTAssertTrue(stopExpanded.contains { $0.contains("Raining now") }, "Expanded leading must show Raining now, got: \(stopExpanded)")
        XCTAssertTrue(stopExpanded.contains { $0.contains("Rain stops in") }, "Expanded hero must show Rain stops in, got: \(stopExpanded)")
        XCTAssertTrue(stopExpanded.contains { $0.contains("Stops 4:33") }, "Track flag must show Stops 4:33, got: \(stopExpanded)")
        XCTAssertFalse(stopExpanded.contains { $0.contains("Rain starts in") })
    }

    func testWintryStartingStoppingAndLegacyPayloadsRenderExplicitDirectionLabels() async throws {
        let snowStart = makeState(
            statusText: "Snow incoming",
            countdownTarget: Date().addingTimeInterval(11 * 60 + 30),
            rightText: "Chicago",
            flagText: "12:45 PM",
            flagPosition: 0.05,
            precip: .wintry,
            phase: .starting
        )
        let snowStartCompact = try await ocr(CompactSurface(state: snowStart, isStale: false), size: CGSize(width: 360, height: 140), delayMs: 250)
        let snowStartExpanded = try await ocr(ExpandedSurface(state: snowStart, isStale: false), size: CGSize(width: 400, height: 190), delayMs: 250)
        try await saveCompositeEvidence(state: snowStart, isStale: false, name: "after-stateAS-snow.png")

        XCTAssertTrue(snowStartCompact.contains { $0.contains("Starts") }, "Wintry Compact must show Starts, got: \(snowStartCompact)")
        XCTAssertTrue(snowStartExpanded.contains { $0.contains("Snow starts in") }, "Wintry Expanded must show Snow starts in, got: \(snowStartExpanded)")
        XCTAssertTrue(snowStartExpanded.contains { $0.contains("Starts 12:45 PM") }, "12-hour edge flag must render unclipped, got: \(snowStartExpanded)")

        let wintryStop = makeState(
            statusText: "Wintry mix now",
            countdownTarget: Date().addingTimeInterval(22 * 60 + 10),
            subBold: "stops around 5:10",
            subRest: "Wintry mix · ",
            boldFirst: false,
            rightText: "Moderate",
            flagText: "5:10",
            flagPosition: 0.45,
            precip: .wintry,
            phase: .stopping
        )
        let wintryStopCompact = try await ocr(CompactSurface(state: wintryStop, isStale: false), size: CGSize(width: 360, height: 140), delayMs: 250)
        let wintryStopMinimal = try await ocr(MinimalSurface(state: wintryStop, isStale: false), size: CGSize(width: 120, height: 120))
        let wintryStopExpanded = try await ocr(ExpandedSurface(state: wintryStop, isStale: false), size: CGSize(width: 400, height: 190), delayMs: 250)
        try await saveCompositeEvidence(state: wintryStop, isStale: false, name: "after-stateBS-wintry.png")

        XCTAssertTrue(wintryStopCompact.contains { $0.contains("Stops") }, "Wintry stopping Compact must show Stops, got: \(wintryStopCompact)")
        XCTAssertTrue(wintryStopMinimal.contains { $0.contains("Stop") }, "Wintry stopping Minimal must show Stop, got: \(wintryStopMinimal)")
        XCTAssertTrue(wintryStopExpanded.contains { $0.contains("Wintry mix stops in") }, "Wintry stopping Expanded must show Wintry mix stops in, got: \(wintryStopExpanded)")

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
        let legacyCompact = try await ocr(CompactSurface(state: legacyStop, isStale: false), size: CGSize(width: 360, height: 140), delayMs: 250)
        let legacyExpanded = try await ocr(ExpandedSurface(state: legacyStop, isStale: false), size: CGSize(width: 400, height: 190), delayMs: 250)
        try await saveCompositeEvidence(state: legacyStop, isStale: false, name: "after-stateBX-legacy.png")

        XCTAssertTrue(legacyCompact.contains { $0.contains("Stops") }, "Legacy BX Compact must infer Stops, got: \(legacyCompact)")
        XCTAssertTrue(legacyExpanded.contains { $0.contains("Rain stops in") }, "Legacy BX Expanded must infer Rain stops in, got: \(legacyExpanded)")
    }

    private struct LockScreenSurface: View {
        let state: RainActivityAttributes.ContentState
        let isStale: Bool

        var body: some View {
            ZStack {
                Color(red: 0.08, green: 0.08, blue: 0.12)
                LockScreenActivityView(state: state, isStale: isStale)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .padding(16)
            }
            .frame(width: 393, height: 185)
            .preferredColorScheme(.dark)
        }
    }

    private func saveLockScreenEvidence(state: RainActivityAttributes.ContentState, isStale: Bool, name: String) async throws {
        guard let dir = ProcessInfo.processInfo.environment["WIIR_EVIDENCE_DIR"], !dir.isEmpty else { return }
        let (window, controller) = mount(LockScreenSurface(state: state, isStale: isStale), size: CGSize(width: 393, height: 185))
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(250))
        maybeSaveEvidence(snapshot(controller.view), name: name)
    }

    func testLockScreenStaleAndExpiredHideCountdownAndContradictorySubtitle() async throws {
        // Stale State B carrying legacy Worker relative copy must show Updating
        // and Checking latest forecast without duplicating Raining now or keeping
        // the stale "stops in about 78 min" subtitle.
        let staleState = makeState(
            statusText: "Raining now",
            countdownTarget: Date().addingTimeInterval(33 * 60),
            heroText: nil,
            subBold: "stops in about 78 min",
            subRest: "Raining · ",
            boldFirst: false,
            rightText: "",
            flagText: "7:50 PM",
            flagPosition: 78.0 / 90.0,
            precip: .rain,
            phase: .stopping
        )
        let staleLines = try await ocr(
            LockScreenSurface(state: staleState, isStale: true),
            size: CGSize(width: 393, height: 185),
            delayMs: 250
        )
        try await saveLockScreenEvidence(state: staleState, isStale: true, name: "after-lockscreen-stale.png")

        XCTAssertTrue(staleLines.contains { $0.localizedCaseInsensitiveContains("Updating") }, "Stale Lock Screen must show Updating, got: \(staleLines)")
        XCTAssertTrue(staleLines.contains { $0.localizedCaseInsensitiveContains("Checking latest forecast") }, "Stale Lock Screen must replace outdated subtitle, got: \(staleLines)")
        XCTAssertFalse(staleLines.contains { $0.contains("0:00") || $0.contains(":") }, "Stale Lock Screen must hide timer and stale time flag, got: \(staleLines)")
        XCTAssertFalse(staleLines.contains { $0.localizedCaseInsensitiveContains("stops in about") }, "Stale Lock Screen must not show outdated relative stop copy, got: \(staleLines)")
        XCTAssertEqual(
            staleLines.filter { $0.localizedCaseInsensitiveContains("Raining now") }.count,
            1,
            "Stale Lock Screen must not duplicate Raining now in header and hero, got: \(staleLines)"
        )

        // Elapsed countdownTarget rendered before isStale flips must also avoid 0:00
        // and outdated stop copy.
        let expiredState = makeState(
            statusText: "Raining now",
            countdownTarget: Date().addingTimeInterval(-10),
            heroText: nil,
            subBold: "stops around 7:50 PM",
            subRest: "Raining · ",
            boldFirst: false,
            rightText: "",
            flagText: "7:50 PM",
            flagPosition: 78.0 / 90.0,
            precip: .rain,
            phase: .stopping
        )
        let expiredLines = try await ocr(
            LockScreenSurface(state: expiredState, isStale: false),
            size: CGSize(width: 393, height: 185),
            delayMs: 250
        )
        try await saveLockScreenEvidence(state: expiredState, isStale: false, name: "after-lockscreen-expired.png")

        XCTAssertTrue(expiredLines.contains { $0.localizedCaseInsensitiveContains("Updating") }, "Expired Lock Screen must show Updating, got: \(expiredLines)")
        XCTAssertTrue(expiredLines.contains { $0.localizedCaseInsensitiveContains("Checking latest forecast") }, "Expired Lock Screen must replace outdated subtitle, got: \(expiredLines)")
        XCTAssertFalse(expiredLines.contains { $0.contains("0:00") || $0.contains(":") }, "Expired Lock Screen must hide timer and stale time flag, got: \(expiredLines)")
        XCTAssertFalse(expiredLines.contains { $0.localizedCaseInsensitiveContains("stops around") }, "Expired Lock Screen must not show outdated stop time, got: \(expiredLines)")
        XCTAssertEqual(
            expiredLines.filter { $0.localizedCaseInsensitiveContains("Raining now") }.count,
            1,
            "Expired Lock Screen must not duplicate Raining now, got: \(expiredLines)"
        )
    }

    func testLockScreenFreshWorkerPayloadRendersCountdownAndUnclippedEdgeFlag() async throws {
        let target = Date().addingTimeInterval(78 * 60 + 10)
        let appleReferenceOffset: TimeInterval = 978_307_200
        let workerJSON: [String: Any] = [
            "statusText": "Raining now",
            "countdownTarget": target.timeIntervalSince1970 - appleReferenceOffset,
            "heroText": NSNull(),
            "subBold": "stops around 7:50 PM",
            "subRest": "Raining · ",
            "boldFirst": false,
            "rightText": "",
            "segments": [["start": 0.0, "end": 78.0 / 90.0]],
            "windowMinutes": 90,
            "midLabel": "+45 min",
            "endLabel": "+90 min",
            "flagText": "7:50 PM",
            "flagPosition": 78.0 / 90.0,
            "precip": "rain",
            "phase": "stopping",
        ]
        let payloadData = try JSONSerialization.data(withJSONObject: workerJSON)
        let freshState = try JSONDecoder().decode(RainActivityAttributes.ContentState.self, from: payloadData)

        let lines = try await ocr(
            LockScreenSurface(state: freshState, isStale: false),
            size: CGSize(width: 393, height: 185),
            delayMs: 250
        )
        try await saveLockScreenEvidence(state: freshState, isStale: false, name: "after-lockscreen-fresh.png")

        XCTAssertTrue(lines.contains { $0.contains("78:") || $0.contains("77:") }, "Fresh Lock Screen should render 78-minute MM:SS countdown, got: \(lines)")
        XCTAssertTrue(lines.contains { $0.localizedCaseInsensitiveContains("min") }, "Fresh Lock Screen should render min unit, got: \(lines)")
        XCTAssertTrue(lines.contains { $0.localizedCaseInsensitiveContains("stops around 7:50 PM") }, "Fresh Lock Screen should show absolute local stop time, got: \(lines)")
        XCTAssertGreaterThanOrEqual(
            lines.filter { $0.contains("7:50 PM") }.count,
            2,
            "Lock Screen stop flag must render unclipped beside subtitle, got: \(lines)"
        )
        XCTAssertFalse(lines.contains { $0.contains("0:00") }, "Fresh Lock Screen must not show 0:00, got: \(lines)")

        // Separate OCR pass for a full-window (90-minute) bar with a wide 12-hour
        // flag pinned at the right edge (1.0), without overwriting after-lockscreen-fresh.png.
        let edgeState = RainActivityAttributes.ContentState(
            statusText: "Raining now",
            countdownTarget: Date().addingTimeInterval(89 * 60 + 40),
            heroText: nil,
            subBold: "stops around 12:45 PM",
            subRest: "Raining · ",
            boldFirst: false,
            rightText: "",
            segments: [.init(start: 0, end: 1.0)],
            windowMinutes: 90,
            midLabel: "+45 min",
            endLabel: "+90 min",
            flagText: "12:45 PM",
            flagPosition: 1.0,
            precip: .rain,
            phase: .stopping
        )
        let edgeLines = try await ocr(
            LockScreenSurface(state: edgeState, isStale: false),
            size: CGSize(width: 393, height: 185),
            delayMs: 250
        )
        XCTAssertGreaterThanOrEqual(
            edgeLines.filter { $0.contains("12:45 PM") }.count,
            2,
            "Edge-positioned 12-hour Lock Screen flag must render unclipped, got: \(edgeLines)"
        )
    }

    func testSubTwoMinuteSoonEndingAndNonCountdownStatesRenderOnEverySurface() async throws {
        // Sub-2-minute Soon
        let soonState = makeState(statusText: "Rain incoming", countdownTarget: nil, heroText: "Soon", precip: .rain, phase: .starting)
        let soonCompact = try await ocr(CompactSurface(state: soonState, isStale: false), size: CGSize(width: 360, height: 140))
        let soonExpanded = try await ocr(ExpandedSurface(state: soonState, isStale: false), size: CGSize(width: 400, height: 190))
        try await saveCompositeEvidence(state: soonState, isStale: false, name: "after-soon.png")
        XCTAssertTrue(soonCompact.contains { $0.contains("Soon") }, "Compact should show Soon, got: \(soonCompact)")
        XCTAssertTrue(soonExpanded.contains { $0.contains("Soon") } && soonExpanded.contains { $0.contains("Rain starts") }, "Expanded should show Rain starts + Soon, got: \(soonExpanded)")
        XCTAssertFalse(soonCompact.contains { $0.contains("0:00") } || soonExpanded.contains { $0.contains("0:00") })

        // Sub-2-minute Ending
        let endingState = makeState(statusText: "Raining now", countdownTarget: nil, heroText: "Ending", subBold: "stops in under 2 min", subRest: "Raining · ", boldFirst: false, rightText: "Light", precip: .rain, phase: .stopping)
        let endingCompact = try await ocr(CompactSurface(state: endingState, isStale: false), size: CGSize(width: 360, height: 140))
        let endingExpanded = try await ocr(ExpandedSurface(state: endingState, isStale: false), size: CGSize(width: 400, height: 190))
        try await saveCompositeEvidence(state: endingState, isStale: false, name: "after-ending.png")
        XCTAssertTrue(endingCompact.contains { $0.contains("Ending") }, "Compact should show Ending, got: \(endingCompact)")
        XCTAssertTrue(endingExpanded.contains { $0.contains("Ending") } && endingExpanded.contains { $0.contains("Rain stops") }, "Expanded should show Rain stops + Ending, got: \(endingExpanded)")
        XCTAssertFalse(endingCompact.contains { $0.contains("0:00") } || endingExpanded.contains { $0.contains("0:00") })

        // Steady rain
        let steadyState = makeState(statusText: "Raining now", countdownTarget: nil, heroText: "Raining", subBold: "no break in the next hour", subRest: "Raining · ", boldFirst: false, rightText: "Moderate", precip: .rain, phase: .steady)
        let steadyCompact = try await ocr(CompactSurface(state: steadyState, isStale: false), size: CGSize(width: 360, height: 140))
        let steadyMinimal = try await ocr(MinimalSurface(state: steadyState, isStale: false), size: CGSize(width: 120, height: 120))
        let steadyExpanded = try await ocr(ExpandedSurface(state: steadyState, isStale: false), size: CGSize(width: 400, height: 190))
        try await saveCompositeEvidence(state: steadyState, isStale: false, name: "after-steady.png")
        XCTAssertTrue(steadyCompact.contains { $0.contains("Now") }, "Steady Compact should show Now, got: \(steadyCompact)")
        XCTAssertTrue(steadyMinimal.contains { $0.contains("Now") }, "Steady Minimal should show Now, got: \(steadyMinimal)")
        XCTAssertTrue(steadyExpanded.contains { $0.contains("Steady rain") }, "Steady Expanded should show Steady rain, got: \(steadyExpanded)")

        // Intermittent
        let intermittentState = makeState(statusText: "On & off", countdownTarget: nil, heroText: "Showers", subBold: "next burst in 8 min", subRest: "On & off · ", boldFirst: false, rightText: "until 6 PM", precip: .rain, phase: .intermittent)
        let interCompact = try await ocr(CompactSurface(state: intermittentState, isStale: false), size: CGSize(width: 360, height: 140))
        let interExpanded = try await ocr(ExpandedSurface(state: intermittentState, isStale: false), size: CGSize(width: 400, height: 190))
        try await saveCompositeEvidence(state: intermittentState, isStale: false, name: "after-intermittent.png")
        XCTAssertTrue(interCompact.contains { $0.contains("On/off") }, "Intermittent Compact should show On/off, got: \(interCompact)")
        XCTAssertTrue(interExpanded.contains { $0.contains("Showers") }, "Intermittent Expanded should show Showers, got: \(interExpanded)")

        // Ended
        let endedState = makeState(statusText: "Rain ended", countdownTarget: nil, heroText: "Clear", subBold: "Rain has stopped", subRest: "", boldFirst: true, rightText: "", precip: .rain, phase: .ended)
        let endedCompact = try await ocr(CompactSurface(state: endedState, isStale: false), size: CGSize(width: 360, height: 140))
        let endedExpanded = try await ocr(ExpandedSurface(state: endedState, isStale: false), size: CGSize(width: 400, height: 190))
        try await saveCompositeEvidence(state: endedState, isStale: false, name: "after-ended.png")
        XCTAssertTrue(endedCompact.contains { $0.contains("Clear") }, "Ended Compact should show Clear, got: \(endedCompact)")
        XCTAssertTrue(endedExpanded.contains { $0.contains("Clear now") }, "Ended Expanded should show Clear now, got: \(endedExpanded)")
    }
}
