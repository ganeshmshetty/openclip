import XCTest
@testable import Core
@testable import OpenClip

final class SettingsStoreTests: XCTestCase {
    var userDefaults: UserDefaults!
    var store: DefaultSettingsStore!

    override func setUp() {
        super.setUp()
        userDefaults = UserDefaults(suiteName: #file)!
        userDefaults.removePersistentDomain(forName: #file)
        store = DefaultSettingsStore(userDefaults: userDefaults)
    }

    override func tearDown() {
        userDefaults?.removePersistentDomain(forName: #file)
        super.tearDown()
    }

    @MainActor
    func testExtensionAutomaticUpdatesDefaultAndPersistence() async {
        let settings = MemorySettingsStore()
        let manager = ExtensionUpdateManager(settings: settings)
        XCTAssertFalse(manager.automaticallyUpdatesExtensions)

        manager.automaticallyUpdatesExtensions = false
        XCTAssertFalse(settings.get(.automaticallyUpdatesExtensions))
        let restored = ExtensionUpdateManager(settings: settings)
        XCTAssertFalse(restored.automaticallyUpdatesExtensions)
        await restored.performAutomaticUpdate()
        XCTAssertFalse(restored.isChecking)
        XCTAssertTrue(restored.updatablePackageIDs.isEmpty)

        restored.automaticallyUpdatesExtensions = true
        XCTAssertTrue(ExtensionUpdateManager(settings: settings).automaticallyUpdatesExtensions)
    }

    @MainActor
    func testTypedSettingReadWrite() {
        XCTAssertEqual(store.get(.actionOrder), [])
        store.set(.actionOrder, value: ["builtin.copy", "builtin.paste"])
        XCTAssertEqual(store.get(.actionOrder), ["builtin.copy", "builtin.paste"])
    }

    @MainActor
    func testDisabledActionIDsDefault() {
        XCTAssertTrue(store.get(.disabledActionIDs).isEmpty)
        store.set(.disabledActionIDs, value: ["builtin.search"])
        XCTAssertEqual(store.get(.disabledActionIDs), ["builtin.search"])
    }

    @MainActor
    func testContextualPillPositionDefaultsToAuto() {
        XCTAssertEqual(store.get(.contextualPillPosition), "auto")
        store.set(.contextualPillPosition, value: "right")
        XCTAssertEqual(store.get(.contextualPillPosition), "right")
    }

    func testContextualPillAutoFollowsHorizontalAlignment() {
        XCTAssertFalse(ContextualPillPosition.auto.isTrailing(for: .left))
        XCTAssertFalse(ContextualPillPosition.auto.isTrailing(for: .center))
        XCTAssertTrue(ContextualPillPosition.auto.isTrailing(for: .right))
        for alignment in PopupBarAlignment.allCases {
            XCTAssertFalse(ContextualPillPosition.left.isTrailing(for: alignment))
            XCTAssertTrue(ContextualPillPosition.right.isTrailing(for: alignment))
        }
    }

    @MainActor
    func testActionOptionKeyNameAndRoundTrip() {
        let key = SettingKey.actionOption(actionID: "com.test.action", optionID: "prefix")
        XCTAssertEqual(key.name, "action.com.test.action.option.prefix")
        XCTAssertEqual(key.defaultValue, "")

        XCTAssertEqual(store.get(key), "")
        store.set(key, value: "hello")
        XCTAssertEqual(store.get(key), "hello")
        store.set(key, value: "")
        XCTAssertEqual(store.get(key), "")
    }

    @MainActor
    func testPopupScaleReadWrite() {
        XCTAssertEqual(store.get(.popupScale), 2)
        store.set(.popupScale, value: 4)
        XCTAssertEqual(store.get(.popupScale), 4)
    }

    @MainActor
    func testPopupBarWidthReadWrite() {
        XCTAssertEqual(store.get(.popupBarWidth), 3)
        store.set(.popupBarWidth, value: 4)
        XCTAssertEqual(store.get(.popupBarWidth), 4)
    }

    @MainActor
    func testPopupPageSizeReadWrite() {
        XCTAssertEqual(store.get(.popupPageSize), 6)
        store.set(.popupPageSize, value: 5)
        XCTAssertEqual(store.get(.popupPageSize), 5)
    }

    @MainActor
    func testMenuBarIconVisibilityDefaultsToShownAndRoundTrips() {
        XCTAssertTrue(store.get(.showMenuBarIcon))
        store.set(.showMenuBarIcon, value: false)
        XCTAssertFalse(store.get(.showMenuBarIcon))
    }


    // MARK: - Safe fallbacks (issue #21)

    @MainActor
    func testSetKeyWithUnexpectedStoredTypeReturnsDefault() {
        // A non-array value stored under a Set<String> key must not crash — fall back to [].
        userDefaults.set("not-an-array", forKey: SettingKey.disabledActionIDs.name)
        XCTAssertEqual(store.get(.disabledActionIDs), [])

        // An array of the wrong element type is not readable as [String] — fall back to [].
        userDefaults.set([1, 2, 3], forKey: SettingKey.disabledPackages.name)
        XCTAssertEqual(store.get(.disabledPackages), [])
    }

    @MainActor
    func testSetKeyRoundTripStillWorks() {
        store.set(.disabledActionIDs, value: ["builtin.search", "builtin.define"])
        XCTAssertEqual(store.get(.disabledActionIDs), ["builtin.search", "builtin.define"])
        store.set(.disabledActionIDs, value: [])
        XCTAssertEqual(store.get(.disabledActionIDs), [])
    }

    @MainActor
    func testOptionalDataKeyWithUnexpectedStoredTypeReturnsDefault() {
        // A non-data value stored under a Data? key must not crash — fall back to nil.
        userDefaults.set("not-data", forKey: SettingKey.actionGroups.name)
        XCTAssertNil(store.get(.actionGroups))

        userDefaults.set(42, forKey: SettingKey.actionCustomizations.name)
        XCTAssertNil(store.get(.actionCustomizations))
    }

    @MainActor
    func testOptionalDataKeyRoundTrip() {
        // Unset key reads back the default (nil).
        XCTAssertNil(store.get(.actionGroups))

        let payload = "hello".data(using: .utf8)
        store.set(.actionCustomizations, value: payload)
        XCTAssertEqual(store.get(.actionCustomizations), payload)
    }

    func testResultDeliveryPreferenceMapping() throws {
        XCTAssertEqual(ResultDeliveryPreference.allCases, [.preview, .paste, .copy, .previewAndCopy])
        XCTAssertEqual(ResultDeliveryPreference(rawValue: "preview"), .preview)
        XCTAssertEqual(ResultDeliveryPreference(rawValue: "paste"), .paste)
        XCTAssertEqual(ResultDeliveryPreference(rawValue: "copy"), .copy)
        XCTAssertEqual(ResultDeliveryPreference(rawValue: "previewAndCopy"), .previewAndCopy)
        XCTAssertNil(ResultDeliveryPreference(rawValue: "bogus"))

        let override = ActionOverride(deliveryPreference: .previewAndCopy)
        let data = try JSONEncoder().encode(override)
        XCTAssertEqual(try JSONDecoder().decode(ActionOverride.self, from: data), override)
        for value in ["preview", "paste", "copy"] {
            let saved = Data(#"{"deliveryPreference":"\#(value)"}"#.utf8)
            let decoded = try JSONDecoder().decode(ActionOverride.self, from: saved)
            XCTAssertEqual(decoded.deliveryPreference?.rawValue, value)
        }
    }

    // MARK: - Change-tracking metadata

    @MainActor
    func testMetadataAbsentUntilWrittenAndRecordsTimestamp() {
        XCTAssertNil(store.metadata(for: .popupScale))

        let before = Date()
        store.set(.popupScale, value: 4)
        let metadata = store.metadata(for: .popupScale)

        XCTAssertEqual(metadata?.version, 1)
        if let lastModified = metadata?.lastModified {
            XCTAssertGreaterThanOrEqual(lastModified, before)
        } else {
            XCTFail("Expected metadata lastModified to be set after a write")
        }
    }

    @MainActor
    func testMetadataRecordsKeySchemaVersion() {
        let key = SettingKey<String>("test.versioned", defaultValue: "", schemaVersion: 3)
        store.set(key, value: "value")
        XCTAssertEqual(store.metadata(for: key)?.version, 3)
    }
}
