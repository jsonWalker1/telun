import XCTest
@testable import BridgeyMac

@MainActor
final class CallAppSettingsTests: XCTestCase {
    private func suite(_ name: String = #function) -> UserDefaults {
        let store = UserDefaults(suiteName: "CallAppSettingsTests.\(name)")!
        store.removePersistentDomain(forName: "CallAppSettingsTests.\(name)")
        return store
    }

    func testEveryAppShowsCallsByDefault() {
        XCTAssertTrue(shouldShowRemoteCall(androidPackage: "com.whatsapp", hiddenPackages: []))
        XCTAssertTrue(CallAppSettings(store: suite()).shows("com.samsung.android.incallui"))
    }

    func testAHiddenAppShowsNoCallsAndOtherAppsAreUnaffected() {
        let calls = CallAppSettings(store: suite())
        calls.setShows(false, androidPackage: "com.whatsapp")
        XCTAssertFalse(calls.shows("com.whatsapp"))
        XCTAssertTrue(calls.shows("com.samsung.android.incallui"))
        calls.setShows(true, androidPackage: "com.whatsapp")
        XCTAssertTrue(calls.shows("com.whatsapp"))
    }

    func testTheChoiceAndTheSeenAppsSurviveARestart() {
        let store = suite()
        let calls = CallAppSettings(store: store)
        calls.observe(androidPackage: "com.whatsapp", displayName: "WhatsApp")
        calls.setShows(false, androidPackage: "com.whatsapp")
        let reloaded = CallAppSettings(store: store)
        XCTAssertEqual(reloaded.seenApps, ["com.whatsapp": "WhatsApp"])
        XCTAssertFalse(reloaded.shows("com.whatsapp"))
    }

    func testSeenAppsAreBoundedAndIgnoreAnEmptyPackage() {
        let calls = CallAppSettings(store: suite())
        calls.observe(androidPackage: "", displayName: "Nothing")
        for index in 0..<(CallAppSettings.maxSeenApps + 10) {
            calls.observe(androidPackage: "app.\(index)", displayName: "App \(index)")
        }
        XCTAssertEqual(calls.seenApps.count, CallAppSettings.maxSeenApps)
        XCTAssertNil(calls.seenApps[""])
        calls.observe(androidPackage: "app.0", displayName: "Renamed")
        XCTAssertEqual(calls.seenApps["app.0"], "Renamed")
    }

    func testKnownVoipAppsSeenInAnyNotificationAreListedBeforeTheirFirstCall() {
        let apps = callSettingsApps(
            seenCallApps: ["com.samsung.android.incallui": "Volat"],
            seenNotificationApps: ["com.whatsapp": "WhatsApp", "com.emclient.mailclient": "eM Client"]
        )
        XCTAssertEqual(apps, ["com.samsung.android.incallui": "Volat", "com.whatsapp": "WhatsApp"])
    }

    func testANameFromACallWinsOverTheNotificationName() {
        let apps = callSettingsApps(seenCallApps: ["com.whatsapp": "WhatsApp Calls"], seenNotificationApps: ["com.whatsapp": "WhatsApp"])
        XCTAssertEqual(apps["com.whatsapp"], "WhatsApp Calls")
    }
}
