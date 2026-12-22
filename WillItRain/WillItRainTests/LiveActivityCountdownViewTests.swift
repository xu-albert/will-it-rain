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
        precip: RainActivityAttributes.Precip = .rain
    ) -> RainActivityAttributes.ContentState {
        RainActivityAttributes.ContentState(
            statusText: statusText,
            countdownTarget: countdownTarget,
            heroText: heroText,
            subBold: "Light rain",
            subRest: " · lasts about 20 min",
            boldFirst: true,
            rightText: "Testville",
            segments: [.init(start: 0.1, end: 0.5)],
            windowMinutes: 90,
            midLabel: "+45 min",
            endLabel: "+90 min",
            flagText: nil,
            flagPosition: nil,
            precip: precip
        )
    }

    private struct DynamicIslandTestHarness: View {
        let state: RainActivityAttributes.ContentState
        let isStale: Bool

        var body: some View {
            let style = LAStyle.of(state)
            VStack(spacing: 16) {
                HStack(spacing: 16) {
                    PrecipGlyph(style: style, size: 15)
                    CompactCountdownText(state: state, isStale: isStale)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.black, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))

                HStack {
                    HStack(spacing: 8) {
                        PrecipGlyph(style: style, size: 16)
                        Text(state.statusText)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    Spacer(minLength: 16)
                    HeroCountdownText(
                        state: state,
                        fontSize: 18,
                        isStale: isStale,
                        fallbackText: "Updating"
                    )
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(width: 340)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.25), lineWidth: 1))
            }
            .padding(24)
            .frame(width: 400, height: 220)
            .background(Color.black)
        }
    }

    private func mount<V: View>(_ view: V) -> (UIWindow, UIHostingController<V>) {
        let controller = UIHostingController(rootView: view)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 400, height: 220)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 220))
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
        let incomingCount = expiredText.filter { $0.localizedCaseInsensitiveContains("Rain incoming") }.count
        XCTAssertEqual(incomingCount, 1, "Expanded view must not duplicate statusText, got: \(expiredText)")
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
}
