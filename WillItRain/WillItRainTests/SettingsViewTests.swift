import SwiftUI
import UIKit
import Vision
import XCTest
@testable import WillItRain

/// Verifies `SettingsView`'s Live Activities section in both iOS system-enabled
/// and system-disabled permission states using real `UIHostingController`
/// rendering and Vision OCR.
@MainActor
final class SettingsViewTests: XCTestCase {

    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "SettingsViewTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func renderAndOCR(
        settings: NotificationSettings,
        systemEnabled: Bool,
        size: CGSize = CGSize(width: 393, height: 760),
        evidenceFilename: String
    ) async throws -> [String] {
        let view = SettingsView(
            settings: settings,
            systemLiveActivitiesStatus: { systemEnabled },
            observeSystemLiveActivities: false
        )
        let controller = UIHostingController(rootView: view)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        try await Task.sleep(for: .milliseconds(300))

        let renderer = UIGraphicsImageRenderer(bounds: controller.view.bounds)
        let image = renderer.image { _ in
            controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }

        if let dir = ProcessInfo.processInfo.environment["WILLITRAIN_SETTINGS_EVIDENCE_DIR"],
           !dir.isEmpty,
           let png = image.pngData() {
            let outURL = URL(fileURLWithPath: dir).appendingPathComponent(evidenceFilename)
            try png.write(to: outURL)
        }

        guard let cgImage = image.cgImage else {
            XCTFail("SettingsView snapshot did not produce a CGImage")
            return []
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    func testSettingsViewShowsInAppToggleWhenSystemLiveActivitiesAreEnabled() async throws {
        let settings = NotificationSettings(defaults: defaults)
        let lines = try await renderAndOCR(
            settings: settings,
            systemEnabled: true,
            evidenceFilename: "settings-after-system-on.png"
        )
        let joined = lines.joined(separator: " ")

        XCTAssertTrue(joined.contains("Live Activities"), "Expected Live Activities section, got: \(lines)")
        XCTAssertTrue(joined.contains("Dynamic Island"), "Expected Dynamic Island footer copy, got: \(lines)")
        XCTAssertTrue(joined.contains("regular rain notifications stay on"), "Expected alert reassurance, got: \(lines)")
        XCTAssertFalse(joined.contains("Off in iOS"), "System-on state must not show Off in iOS, got: \(lines)")
        XCTAssertTrue(settings.liveActivitiesEnabled)

        let mediumLines = try await renderAndOCR(
            settings: settings,
            systemEnabled: true,
            size: CGSize(width: 393, height: 440),
            evidenceFilename: "settings-after-system-on-medium.png"
        )
        let mediumJoined = mediumLines.joined(separator: " ")
        XCTAssertTrue(mediumJoined.contains("Live Activities"), "Live Activities section must be visible at medium detent, got: \(mediumLines)")
    }

    func testSettingsViewShowsOffInIOSRowWithoutOverwritingPreferenceWhenSystemDisabled() async throws {
        let settings = NotificationSettings(defaults: defaults)
        XCTAssertTrue(settings.liveActivitiesEnabled)

        let lines = try await renderAndOCR(
            settings: settings,
            systemEnabled: false,
            evidenceFilename: "settings-after-system-off.png"
        )
        let joined = lines.joined(separator: " ")

        XCTAssertTrue(joined.localizedCaseInsensitiveContains("Live Activities"), "Expected Live Activities section, got: \(lines)")
        XCTAssertTrue(joined.localizedCaseInsensitiveContains("Off in iOS"), "Expected Off in iOS row, got: \(lines)")
        XCTAssertTrue(joined.localizedCaseInsensitiveContains("turned off in iOS Settings"), "Expected iOS Settings footer, got: \(lines)")
        XCTAssertTrue(settings.liveActivitiesEnabled, "System-off state must never overwrite saved app preference")
    }
}
