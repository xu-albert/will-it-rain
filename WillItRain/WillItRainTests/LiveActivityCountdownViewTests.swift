import SwiftUI
import UIKit
import Vision
import XCTest
@testable import WillItRain

/// Exercises the Dynamic Island compact and expanded countdown views in a real
/// `UIHostingController` to verify countdowns clear at expiry and stale state
/// instead of clamping at 0:00.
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

    func testCountdownClearsAtExpiryInsteadOfClampingAtZero() async throws {
        let target = Date().addingTimeInterval(3.0)
        let state = makeState(statusText: "Rain incoming", countdownTarget: target)
        let (window, controller) = mount(DynamicIslandTestHarness(state: state, isStale: false))
        defer { window.isHidden = true }

        // Wait briefly for initial render while target is still in the future.
        try await Task.sleep(for: .milliseconds(300))
        let beforeImage = snapshot(controller.view)
        maybeSaveEvidence(beforeImage, name: "after-di-before-expiry.png")
        let beforeText = try recognizeText(in: beforeImage)
        XCTAssertTrue(
            beforeText.contains { $0.contains("0:02") || $0.contains("0:03") || $0.contains("0:01") },
            "Expected live countdown before expiry, got: \(beforeText)"
        )

        // Wait past target expiry without pushing any replacement ContentState.
        try await Task.sleep(for: .milliseconds(3500))
        let afterImage = snapshot(controller.view)
        maybeSaveEvidence(afterImage, name: "after-di-post-expiry.png")
        let afterText = try recognizeText(in: afterImage)

        XCTAssertFalse(
            afterText.contains { $0.contains("0:00") },
            "Dynamic Island must not clamp at 0:00 after countdownTarget passes, got: \(afterText)"
        )
        XCTAssertTrue(
            afterText.contains { $0.localizedCaseInsensitiveContains("Updating") },
            "Expanded Dynamic Island should show non-duplicating fallback after expiry, got: \(afterText)"
        )
        let incomingCount = afterText.filter { $0.localizedCaseInsensitiveContains("Rain incoming") }.count
        XCTAssertEqual(incomingCount, 1, "Expanded view must not duplicate statusText, got: \(afterText)")
    }

    func testStaleActivityHidesCountdownEvenWhenTargetIsInFuture() async throws {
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
    }

    func testValidLongCountdownsStillRenderAccurately() async throws {
        let target = Date().addingTimeInterval(75 * 60 + 10)
        let state = makeState(statusText: "Raining now", countdownTarget: target)
        let (window, controller) = mount(DynamicIslandTestHarness(state: state, isStale: false))
        defer { window.isHidden = true }

        try await Task.sleep(for: .milliseconds(250))
        let image = snapshot(controller.view)
        maybeSaveEvidence(image, name: "after-di-long-countdown.png")
        let text = try recognizeText(in: image)

        XCTAssertTrue(
            text.contains { $0.contains("75:") || $0.contains("74:") },
            "Valid long countdown must still render MM:SS, got: \(text)"
        )
        XCTAssertFalse(text.contains { $0.contains("0:00") }, "Long countdown must not show 0:00, got: \(text)")
    }
}
