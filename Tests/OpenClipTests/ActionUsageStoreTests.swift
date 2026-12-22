import XCTest
import Combine
@testable import Core

final class ActionUsageStoreTests: XCTestCase {
    @MainActor
    private func makeStore() -> (UserDefaults, ActionUsageStore) {
        let defaults = UserDefaults(suiteName: #file)!
        defaults.removePersistentDomain(forName: #file)
        let store = ActionUsageStore(settingsStore: DefaultSettingsStore(userDefaults: defaults))
        return (defaults, store)
    }

    override func tearDown() {
        UserDefaults(suiteName: #file)?.removePersistentDomain(forName: #file)
        super.tearDown()
    }

    @MainActor
    func testRecordBumpsMonotonicCounter() {
        let (_, store) = makeStore()
        XCTAssertTrue(store.recency.isEmpty)
        store.record("builtin.search")
        store.record("builtin.copy")
        XCTAssertEqual(store.recency["builtin.search"], 1)
        XCTAssertEqual(store.recency["builtin.copy"], 2)
    }

    @MainActor
    func testMostRecentActionHasHighestCounter() {
        let (_, store) = makeStore()
        store.record("builtin.search")
        store.record("builtin.copy")
        store.record("builtin.search")
        XCTAssertGreaterThan(store.recency["builtin.search"]!, store.recency["builtin.copy"]!)
    }

    @MainActor
    func testRecencyPersistsAcrossInstances() {
        let (defaults, store) = makeStore()
        store.record("builtin.search")
        store.flush()
        let reloaded = ActionUsageStore(settingsStore: DefaultSettingsStore(userDefaults: defaults))
        XCTAssertEqual(reloaded.recency["builtin.search"], 1)
    }

    @MainActor
    func testRecordUpdatesRecencyImmediatelyAndFlushCoalescesWrites() {
        let settings = RecordingSettingsStore()
        let store = ActionUsageStore(settingsStore: settings, debounceNanoseconds: 60_000_000_000)

        store.record("builtin.search")
        store.record("builtin.copy")
        store.record("builtin.search")
        XCTAssertEqual(store.recency["builtin.search"], 3)
        XCTAssertEqual(store.recency["builtin.copy"], 2)
        XCTAssertEqual(settings.usageWriteCount, 0)

        store.flush()
        XCTAssertEqual(settings.usageWriteCount, 1)
        XCTAssertEqual(settings.lastPersistedRecency?["builtin.search"], 3)
        XCTAssertEqual(settings.lastPersistedRecency?["builtin.copy"], 2)

        store.flush()
        XCTAssertEqual(settings.usageWriteCount, 1)
        store.record("builtin.copy")
        XCTAssertEqual(settings.usageWriteCount, 1)
        store.flush()
        XCTAssertEqual(settings.usageWriteCount, 2)
        XCTAssertEqual(settings.lastPersistedRecency?["builtin.copy"], 4)
    }

    @MainActor
    func testRecordDebouncesRapidClicksIntoSinglePersistedWrite() async throws {
        let settings = RecordingSettingsStore()
        let store = ActionUsageStore(settingsStore: settings, debounceNanoseconds: 20_000_000)

        store.record("a")
        store.record("b")
        store.record("a")
        XCTAssertEqual(settings.usageWriteCount, 0)

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(settings.usageWriteCount, 1)
        XCTAssertEqual(settings.lastPersistedRecency?["a"], 3)
        XCTAssertEqual(settings.lastPersistedRecency?["b"], 2)
    }

    @MainActor
    func testResetCancelsPendingDebouncedWrite() async throws {
        let settings = RecordingSettingsStore()
        let store = ActionUsageStore(settingsStore: settings, debounceNanoseconds: 20_000_000)

        store.record("a")
        XCTAssertEqual(settings.usageWriteCount, 0)
        store.reset()
        XCTAssertTrue(store.recency.isEmpty)
        XCTAssertEqual(settings.usageWriteCount, 1)
        XCTAssertEqual(settings.lastPersistedRecency, [:])

        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(settings.usageWriteCount, 1, "Cancelled debounce must not persist stale usage")
    }

    @MainActor
    func testResetClearsHistory() {
        let (_, store) = makeStore()
        store.record("builtin.search")
        store.reset()
        XCTAssertTrue(store.recency.isEmpty)
    }

    @MainActor
    func testRecordSurvivesCounterOverflow() {
        let (defaults, _) = makeStore()
        defaults.set(["builtin.search": Int.max], forKey: "actionUsageRecency")
        let store = ActionUsageStore(settingsStore: DefaultSettingsStore(userDefaults: defaults))

        store.record("builtin.copy")
        XCTAssertEqual(store.recency, ["builtin.copy": 1], "counter at Int.max must reset rather than trap")
    }
}

private final class RecordingSettingsStore: SettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private var persistedUsage: [[String: Int]] = []

    func get<T>(_ key: SettingKey<T>) -> T {
        lock.lock()
        defer { lock.unlock() }
        return (values[key.name] as? T) ?? key.defaultValue
    }

    func set<T>(_ key: SettingKey<T>, value: T) {
        lock.lock()
        defer { lock.unlock() }
        values[key.name] = value
        if key.name == SettingKey.actionUsageRecency.name, let recency = value as? [String: Int] {
            persistedUsage.append(recency)
        }
    }

    func publisher<T>(for key: SettingKey<T>) -> AnyPublisher<T, Never> {
        Empty<T, Never>(completeImmediately: true).eraseToAnyPublisher()
    }

    func metadata<T>(for key: SettingKey<T>) -> SettingMetadata? { nil }

    func rawObject(forKey name: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return values[name]
    }

    func setRawObject(_ value: Any?, forKey name: String) {
        lock.lock()
        defer { lock.unlock() }
        if let value {
            values[name] = value
        } else {
            values.removeValue(forKey: name)
        }
    }

    var usageWriteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return persistedUsage.count
    }

    var lastPersistedRecency: [String: Int]? {
        lock.lock()
        defer { lock.unlock() }
        return persistedUsage.last
    }
}
