import XCTest

/// Regression tests over the built app's generated Info.plist.
///
/// The app relies on GENERATE_INFOPLIST_FILE merging INFOPLIST_KEY_* build settings
/// into the final Info.plist (the portrait lock shipped in 1.1.1 works this way), so
/// these assertions run against Bundle.main of the test host — the real build product —
/// not the checked-in plist source.
final class BuildProductTests: XCTestCase {

    private var info: [String: Any] {
        Bundle.main.infoDictionary ?? [:]
    }

    func testAppIsLockedToPortrait() throws {
        let orientations = try XCTUnwrap(
            info["UISupportedInterfaceOrientations"] as? [String],
            "UISupportedInterfaceOrientations missing from generated Info.plist"
        )
        XCTAssertEqual(orientations, ["UIInterfaceOrientationPortrait"],
                       "App must remain locked to portrait (see 1.1.1 portrait-lock fix)")
    }

    func testBundleIdentifier() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "com.willitrain.WillItRain")
    }

    func testDisplayName() {
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "Gonna Rain?")
    }

    func testLiveActivitiesEnabled() {
        XCTAssertEqual(info["NSSupportsLiveActivities"] as? Bool, true)
        XCTAssertEqual(info["NSSupportsLiveActivitiesFrequentUpdates"] as? Bool, true)
    }

    func testBackgroundRefreshTaskRegistered() throws {
        let identifiers = try XCTUnwrap(info["BGTaskSchedulerPermittedIdentifiers"] as? [String])
        XCTAssertTrue(identifiers.contains("com.willitrain.refresh"))
    }

    func testLocationUsageDescriptionsPresent() {
        XCTAssertNotNil(info["NSLocationWhenInUseUsageDescription"])
        XCTAssertNotNil(info["NSLocationAlwaysAndWhenInUseUsageDescription"])
    }

    /// The deployment floor, read off the built product rather than the pbxproj:
    /// `MinimumOSVersion` is the key iOS and the App Store actually consult to decide
    /// whether the app may be installed. Raised from 16.6 to 17.0 (2026-08-18 ruling)
    /// to unlock NavigationStack, the two-parameter `onChange` and `@Observable`; the
    /// project-level default was normalised to the same value at the same time, so a
    /// stale per-target override reappearing would show up here.
    func testAppMinimumOSVersionIsTheRaisedFloor() throws {
        let minimum = try XCTUnwrap(
            info["MinimumOSVersion"] as? String,
            "MinimumOSVersion missing from generated Info.plist"
        )
        XCTAssertEqual(minimum, "17.0")
    }

    /// The widget extension ships inside the app bundle and must carry the same floor:
    /// an appex whose MinimumOSVersion is above its host's is simply not loaded on the
    /// devices in between, which reads as "the widget disappeared", not as a build error.
    func testWidgetExtensionCarriesTheSameFloorAsTheApp() throws {
        let plugIns = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let widget = try XCTUnwrap(
            Bundle(url: plugIns.appendingPathComponent("WillItRainWidgets.appex")),
            "WillItRainWidgets.appex is not embedded in the built app"
        )
        let minimum = try XCTUnwrap(widget.infoDictionary?["MinimumOSVersion"] as? String)
        XCTAssertEqual(minimum, info["MinimumOSVersion"] as? String)
        XCTAssertEqual(minimum, "17.0")
    }

    func testVersionKeysPresent() throws {
        let short = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        let build = try XCTUnwrap(info["CFBundleVersion"] as? String)
        XCTAssertFalse(short.isEmpty)
        XCTAssertFalse(build.isEmpty)
    }

    func testWatchCompanionAppIsEmbeddedWithExpectedMetadata() throws {
        let watchURL = Bundle.main.bundleURL
            .appendingPathComponent("Watch")
            .appendingPathComponent("WillItRainWatch.app")
        let watchBundle = try XCTUnwrap(
            Bundle(url: watchURL),
            "WillItRainWatch.app is not embedded in Watch/ of the built iOS app"
        )
        let watchInfo = try XCTUnwrap(watchBundle.infoDictionary)
        XCTAssertEqual(watchBundle.bundleIdentifier, "com.willitrain.WillItRain.watchkitapp")
        XCTAssertEqual(watchInfo["CFBundleDisplayName"] as? String, "Gonna Rain?")
        XCTAssertEqual(watchInfo["WKApplication"] as? Bool, true)
        XCTAssertEqual(watchInfo["WKCompanionAppBundleIdentifier"] as? String, "com.willitrain.WillItRain")
        XCTAssertEqual(watchInfo["MinimumOSVersion"] as? String, "10.0")
        XCTAssertEqual(watchInfo["ITSAppUsesNonExemptEncryption"] as? Bool, false)
        XCTAssertNotNil(watchInfo["NSLocationWhenInUseUsageDescription"])

        let watchPrivacyURL = try XCTUnwrap(
            watchBundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"),
            "PrivacyInfo.xcprivacy is missing from WillItRainWatch.app"
        )
        let watchPrivacyData = try Data(contentsOf: watchPrivacyURL)
        let watchPrivacyPlist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: watchPrivacyData, format: nil) as? [String: Any]
        )
        let watchAccessedAPIs = try XCTUnwrap(watchPrivacyPlist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let watchUserDefaultsEntry = try XCTUnwrap(
            watchAccessedAPIs.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults" }
        )
        let watchReasons = try XCTUnwrap(watchUserDefaultsEntry["NSPrivacyAccessedAPITypeReasons"] as? [String])
        XCTAssertTrue(watchReasons.contains("CA92.1"))
        XCTAssertTrue(watchReasons.contains("1C8F.1"))
    }

    func testWatchWidgetExtensionCarriesTheSameFloorAsTheWatchApp() throws {
        let watchURL = Bundle.main.bundleURL
            .appendingPathComponent("Watch")
            .appendingPathComponent("WillItRainWatch.app")
        let watchBundle = try XCTUnwrap(Bundle(url: watchURL))
        let widgetURL = watchURL
            .appendingPathComponent("PlugIns")
            .appendingPathComponent("WillItRainWatchWidgets.appex")
        let widgetBundle = try XCTUnwrap(
            Bundle(url: widgetURL),
            "WillItRainWatchWidgets.appex is not embedded in WillItRainWatch.app"
        )
        let widgetInfo = try XCTUnwrap(widgetBundle.infoDictionary)
        XCTAssertEqual(widgetInfo["MinimumOSVersion"] as? String, watchBundle.infoDictionary?["MinimumOSVersion"] as? String)
        XCTAssertEqual(widgetInfo["MinimumOSVersion"] as? String, "10.0")
        XCTAssertEqual(widgetInfo["NSWidgetWantsLocation"] as? Bool, true)
        XCTAssertNotNil(widgetInfo["NSLocationWhenInUseUsageDescription"])

        let privacyURL = try XCTUnwrap(
            widgetBundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"),
            "PrivacyInfo.xcprivacy is missing from WillItRainWatchWidgets.appex"
        )
        let privacyData = try Data(contentsOf: privacyURL)
        let privacyPlist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: privacyData, format: nil) as? [String: Any]
        )
        let accessedAPIs = try XCTUnwrap(privacyPlist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let userDefaultsEntry = try XCTUnwrap(
            accessedAPIs.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults" }
        )
        let reasons = try XCTUnwrap(userDefaultsEntry["NSPrivacyAccessedAPITypeReasons"] as? [String])
        XCTAssertTrue(reasons.contains("CA92.1"))
        XCTAssertTrue(reasons.contains("1C8F.1"))
    }
}
