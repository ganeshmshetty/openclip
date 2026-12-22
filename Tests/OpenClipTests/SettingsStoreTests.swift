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
        store?.invalidateCache()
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

    func testResultDeliveryPreferenceMapping() {
        XCTAssertEqual(ResultDeliveryPreference.allCases, [.preview, .paste, .copy])
        XCTAssertEqual(ResultDeliveryPreference(rawValue: "preview"), .preview)
        XCTAssertEqual(ResultDeliveryPreference(rawValue: "paste"), .paste)
        XCTAssertEqual(ResultDeliveryPreference(rawValue: "copy"), .copy)
        XCTAssertNil(ResultDeliveryPreference(rawValue: "bogus"))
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

    // MARK: - Read and metadata caching

    @MainActor
    func testMissingKeyReturnsEachCallersDefault() {
        let first = SettingKey<String>("test.shared.missing.default", defaultValue: "first")
        let second = SettingKey<String>("test.shared.missing.default", defaultValue: "second")
        XCTAssertEqual(store.get(first), "first")
        XCTAssertEqual(store.get(second), "second")
    }

    @MainActor
    func testCachesSetScalarAndOptionalDataReads() {
        let setKey = SettingKey<Set<String>>("test.cache.set", defaultValue: [])
        let scalarKey = SettingKey<Int>("test.cache.int", defaultValue: 0)
        let dataKey = SettingKey<Data?>("test.cache.data", defaultValue: nil)
        let backend = CountingSettingsBackend(userDefaults: userDefaults)
        let cachedStore = DefaultSettingsStore(backend: backend)

        XCTAssertEqual(cachedStore.get(setKey), [])
        XCTAssertEqual(backend.arrayReads(for: setKey.name), 1)
        XCTAssertEqual(cachedStore.get(setKey), [])
        XCTAssertEqual(backend.arrayReads(for: setKey.name), 1)
        cachedStore.set(setKey, value: ["x", "y"])
        XCTAssertEqual(cachedStore.get(setKey), ["x", "y"])
        XCTAssertEqual(backend.arrayReads(for: setKey.name), 1)

        XCTAssertEqual(cachedStore.get(scalarKey), 0)
        XCTAssertEqual(backend.objectReads(for: scalarKey.name), 1)
        XCTAssertEqual(cachedStore.get(scalarKey), 0)
        XCTAssertEqual(backend.objectReads(for: scalarKey.name), 1)
        cachedStore.set(scalarKey, value: 42)
        XCTAssertEqual(cachedStore.get(scalarKey), 42)
        XCTAssertEqual(backend.objectReads(for: scalarKey.name), 1)

        cachedStore.setRawObject(7, forKey: scalarKey.name)
        XCTAssertEqual(cachedStore.get(scalarKey), 7)
        XCTAssertEqual(backend.objectReads(for: scalarKey.name), 2)
        XCTAssertEqual(cachedStore.get(scalarKey), 7)
        XCTAssertEqual(backend.objectReads(for: scalarKey.name), 2)

        cachedStore.invalidateCache()
        XCTAssertEqual(cachedStore.get(scalarKey), 7)
        XCTAssertEqual(backend.objectReads(for: scalarKey.name), 3)
        XCTAssertEqual(cachedStore.get(setKey), ["x", "y"])
        XCTAssertEqual(backend.arrayReads(for: setKey.name), 2)

        XCTAssertNil(cachedStore.get(dataKey))
        XCTAssertEqual(backend.dataReads(for: dataKey.name), 1)
        XCTAssertNil(cachedStore.get(dataKey))
        XCTAssertEqual(backend.dataReads(for: dataKey.name), 1)
        cachedStore.set(dataKey, value: Data([1, 2]))
        XCTAssertEqual(cachedStore.get(dataKey), Data([1, 2]))
        XCTAssertEqual(backend.dataReads(for: dataKey.name), 1)
        cachedStore.set(dataKey, value: nil)
        XCTAssertNil(cachedStore.get(dataKey))
        XCTAssertEqual(backend.dataReads(for: dataKey.name), 1)
    }

    @MainActor
    func testCachesMetadataAcrossRepeatedWritesAndReads() throws {
        let keyA = SettingKey<Int>("test.meta.a", defaultValue: 0, schemaVersion: 1)
        let keyB = SettingKey<String>("test.meta.b", defaultValue: "", schemaVersion: 2)
        let backend = CountingSettingsBackend(userDefaults: userDefaults)
        let cachedStore = DefaultSettingsStore(backend: backend)

        XCTAssertNil(cachedStore.metadata(for: keyA))
        XCTAssertNil(cachedStore.metadata(for: keyA))
        XCTAssertEqual(backend.dataReads(for: SettingMetadata.storageKey), 1)

        cachedStore.set(keyA, value: 5)
        XCTAssertEqual(cachedStore.metadata(for: keyA)?.version, 1)
        cachedStore.set(keyB, value: "b")
        XCTAssertEqual(cachedStore.metadata(for: keyB)?.version, 2)
        XCTAssertEqual(cachedStore.metadata(for: keyA)?.version, 1)
        XCTAssertEqual(backend.dataReads(for: SettingMetadata.storageKey), 1)

        let rawMetadata = try JSONEncoder().encode([
            keyA.name: SettingMetadata(version: 9, lastModified: Date())
        ])
        cachedStore.setRawObject(rawMetadata, forKey: SettingMetadata.storageKey)
        XCTAssertEqual(cachedStore.metadata(for: keyA)?.version, 9)
        XCTAssertEqual(backend.dataReads(for: SettingMetadata.storageKey), 2)
    }

    @MainActor
    func testExternalUserDefaultsChangeInvalidatesCache() {
        let key = SettingKey<String>("test.cache.external", defaultValue: "")
        let cachedStore = DefaultSettingsStore(userDefaults: userDefaults)

        XCTAssertEqual(cachedStore.get(key), "")
        userDefaults.set("external", forKey: key.name)
        XCTAssertEqual(cachedStore.get(key), "external")
    }
}

private final class CountingSettingsBackend: SettingsBackend, @unchecked Sendable {
    private let base: UserDefaultsBackend
    private let lock = NSLock()
    private var objectReadCounts: [String: Int] = [:]
    private var arrayReadCounts: [String: Int] = [:]
    private var dataReadCounts: [String: Int] = [:]

    init(userDefaults: UserDefaults) {
        base = UserDefaultsBackend(userDefaults: userDefaults)
    }

    func object(forKey key: String) -> Any? {
        lock.lock()
        objectReadCounts[key, default: 0] += 1
        lock.unlock()
        return base.object(forKey: key)
    }

    func stringArray(forKey key: String) -> [String]? {
        lock.lock()
        arrayReadCounts[key, default: 0] += 1
        lock.unlock()
        return base.stringArray(forKey: key)
    }

    func data(forKey key: String) -> Data? {
        lock.lock()
        dataReadCounts[key, default: 0] += 1
        lock.unlock()
        return base.data(forKey: key)
    }

    func set(_ value: Any?, forKey key: String) {
        base.set(value, forKey: key)
    }

    func removeObject(forKey key: String) {
        base.removeObject(forKey: key)
    }

    func allKeys() -> [String] {
        base.allKeys()
    }

    func dictionaryRepresentation() -> [String: Any] {
        base.dictionaryRepresentation()
    }

    func objectReads(for key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return objectReadCounts[key, default: 0]
    }

    func arrayReads(for key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return arrayReadCounts[key, default: 0]
    }

    func dataReads(for key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return dataReadCounts[key, default: 0]
    }
}
