import Combine
import XCTest
@testable import Core

private final class RecordingSettingsStore: SettingsStore, @unchecked Sendable {
    private let base = MemorySettingsStore()
    private let lock = NSLock()
    private var writes: [String] = []

    var writtenKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return writes
    }

    func resetWrites() {
        lock.lock()
        writes.removeAll()
        lock.unlock()
    }

    func get<T>(_ key: SettingKey<T>) -> T { base.get(key) }

    func set<T>(_ key: SettingKey<T>, value: T) {
        lock.lock()
        writes.append(key.name)
        lock.unlock()
        base.set(key, value: value)
    }

    func publisher<T>(for key: SettingKey<T>) -> AnyPublisher<T, Never> { base.publisher(for: key) }
    func metadata<T>(for key: SettingKey<T>) -> SettingMetadata? { base.metadata(for: key) }
    func rawObject(forKey name: String) -> Any? { base.rawObject(forKey: name) }
    func setRawObject(_ value: Any?, forKey name: String) { base.setRawObject(value, forKey: name) }
}

final class ExtensionTrustStoreTests: XCTestCase {
    func testSetAndReadSourceAndTrustPredicates() {
        let settings = MemorySettingsStore()
        let store = ExtensionTrustStore(settings: settings)

        XCTAssertNil(store.source(for: "pkg.a"))
        XCTAssertFalse(store.isTrusted(packageID: "pkg.a"))
        XCTAssertFalse(store.isRevoked(packageID: "pkg.a"))

        store.setSource(ExtensionSource.store.rawValue, for: "pkg.a")
        XCTAssertEqual(store.source(for: "pkg.a"), .store)

        settings.set(.extensionTrust, value: ["pkg.a": ExtensionTrustState.revoked.rawValue])
        XCTAssertTrue(store.isRevoked(packageID: "pkg.a"))
        XCTAssertFalse(store.isTrusted(packageID: "pkg.a"))
    }

    func testPreparePackageInstallDefaultsSourceAndClearsNonRevokedTrust() {
        let settings = MemorySettingsStore()
        let store = ExtensionTrustStore(settings: settings)
        let pkg = "com.example.pkg"

        settings.set(.extensionTrust, value: [pkg: ExtensionTrustState.trusted.rawValue])
        settings.set(.extensionTrustHashes, value: [pkg: "old-hash"])
        settings.set(.extensionTrustHashSchemes, value: [pkg: 1])

        let revoked = store.preparePackageInstall(packageID: pkg, explicitSource: nil)
        XCTAssertFalse(revoked)
        XCTAssertEqual(store.source(for: pkg), .package)
        XCTAssertNil(settings.get(.extensionTrust)[pkg])
        XCTAssertNil(settings.get(.extensionTrustHashes)[pkg])
        XCTAssertNil(settings.get(.extensionTrustHashSchemes)[pkg])
    }

    func testPreparePackageInstallClearsStoreInstallAndPreservesRevokedState() {
        let settings = MemorySettingsStore()
        let store = ExtensionTrustStore(settings: settings)
        let storePkg = "com.example.store"
        let revokedPkg = "com.example.revoked"

        settings.set(.extensionTrust, value: [
            storePkg: ExtensionTrustState.trusted.rawValue,
            revokedPkg: ExtensionTrustState.revoked.rawValue
        ])
        settings.set(.extensionTrustHashes, value: [
            storePkg: "store-hash",
            revokedPkg: "revoked-hash"
        ])
        settings.set(.extensionTrustHashSchemes, value: [
            storePkg: 2,
            revokedPkg: 2
        ])

        XCTAssertFalse(store.preparePackageInstall(packageID: storePkg, explicitSource: ExtensionSource.store.rawValue))
        XCTAssertEqual(store.source(for: storePkg), .store)
        XCTAssertNil(settings.get(.extensionTrust)[storePkg])
        XCTAssertNil(settings.get(.extensionTrustHashes)[storePkg])
        XCTAssertNil(settings.get(.extensionTrustHashSchemes)[storePkg])

        XCTAssertTrue(store.preparePackageInstall(packageID: revokedPkg, explicitSource: ExtensionSource.store.rawValue))
        XCTAssertEqual(store.source(for: revokedPkg), .store)
        XCTAssertTrue(store.isRevoked(packageID: revokedPkg))
        XCTAssertEqual(settings.get(.extensionTrustHashes)[revokedPkg], "revoked-hash")
        XCTAssertEqual(settings.get(.extensionTrustHashSchemes)[revokedPkg], 2)
    }

    func testTrustRecordsTrustedStateHashAndCurrentScheme() {
        let settings = MemorySettingsStore()
        let store = ExtensionTrustStore(settings: settings)

        store.trust(packageID: "pkg.trusted", hash: "abc123")
        XCTAssertTrue(store.isTrusted(packageID: "pkg.trusted"))
        XCTAssertEqual(settings.get(.extensionTrustHashes)["pkg.trusted"], "abc123")
        XCTAssertEqual(
            settings.get(.extensionTrustHashSchemes)["pkg.trusted"],
            ExtensionPackageHashResolver.currentSchemeVersion
        )
    }

    func testTrustDeveloperCopyWithAndWithoutHash() {
        let settings = MemorySettingsStore()
        let store = ExtensionTrustStore(settings: settings)

        store.trustDeveloperCopy(packageID: "pkg.with-hash", hash: "h1")
        XCTAssertEqual(store.source(for: "pkg.with-hash"), .developer)
        XCTAssertTrue(store.isTrusted(packageID: "pkg.with-hash"))
        XCTAssertEqual(settings.get(.extensionTrustHashes)["pkg.with-hash"], "h1")
        XCTAssertEqual(
            settings.get(.extensionTrustHashSchemes)["pkg.with-hash"],
            ExtensionPackageHashResolver.currentSchemeVersion
        )

        store.trustDeveloperCopy(packageID: "pkg.no-hash", hash: nil)
        XCTAssertEqual(store.source(for: "pkg.no-hash"), .developer)
        XCTAssertTrue(store.isTrusted(packageID: "pkg.no-hash"))
        XCTAssertNil(settings.get(.extensionTrustHashes)["pkg.no-hash"])
        XCTAssertNil(settings.get(.extensionTrustHashSchemes)["pkg.no-hash"])
    }

    func testRemoveClearsAllFourPerPackageKeysAndPreservesOthers() {
        let settings = MemorySettingsStore()
        let store = ExtensionTrustStore(settings: settings)
        store.trustDeveloperCopy(packageID: "pkg.drop", hash: "drop-hash")
        store.trustDeveloperCopy(packageID: "pkg.keep", hash: "keep-hash")

        store.remove(packageID: "pkg.drop")

        XCTAssertNil(settings.get(.extensionSources)["pkg.drop"])
        XCTAssertNil(settings.get(.extensionTrust)["pkg.drop"])
        XCTAssertNil(settings.get(.extensionTrustHashes)["pkg.drop"])
        XCTAssertNil(settings.get(.extensionTrustHashSchemes)["pkg.drop"])

        XCTAssertEqual(store.source(for: "pkg.keep"), .developer)
        XCTAssertTrue(store.isTrusted(packageID: "pkg.keep"))
        XCTAssertEqual(settings.get(.extensionTrustHashes)["pkg.keep"], "keep-hash")
    }

    func testEvaluatePersistsOnlyChangedKeysFromPlan() throws {
        let settings = RecordingSettingsStore()
        let store = ExtensionTrustStore(settings: settings)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-trust-store-\(UUID().uuidString)", isDirectory: true)
        let pkgDir = dir.appendingPathComponent("sample.openclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let packageID = "com.example.sample"
        let manifest = ExtensionMetadata(
            identifier: packageID,
            name: "Sample",
            actions: [ExtensionActionMetadata(id: "go", title: "Go", url: "https://example.com?q={text}", type: "url")]
        )
        let manifestURL = pkgDir.appendingPathComponent("manifest.json")
        try JSONEncoder().encode(manifest).write(to: manifestURL)
        let expectedHash = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))

        let action = URLTemplateAction(
            id: "\(packageID).go",
            title: "Go",
            icon: .symbol("link"),
            urlTemplate: "https://example.com?q={text}",
            chrome: ActionChrome(source: .extensionPkg(packageID: packageID))
        )
        let precomputed = [
            packageID: ExtensionPrecomputedPackage(
                manifest: manifest,
                manifestURL: manifestURL,
                packageHash: expectedHash
            )
        ]

        // Mark source as store so first evaluation auto-trusts and writes trust/hash/scheme/migrated.
        store.setSource(ExtensionSource.store.rawValue, for: packageID)
        settings.resetWrites()

        let firstPlan = store.evaluate(actions: [action], in: dir, appVersion: "1.0.0", precomputedPackages: precomputed)
        XCTAssertTrue(firstPlan.trustChanged)
        XCTAssertTrue(firstPlan.hashesChanged)
        XCTAssertTrue(firstPlan.hashSchemesChanged)
        XCTAssertTrue(firstPlan.migratedChanged)
        XCTAssertFalse(firstPlan.sourcesChanged)
        XCTAssertTrue(store.isTrusted(packageID: packageID))
        XCTAssertEqual(settings.get(.extensionTrustHashes)[packageID], expectedHash)
        XCTAssertEqual(settings.get(.extensionTrustHashSchemes)[packageID], ExtensionPackageHashResolver.currentSchemeVersion)
        XCTAssertEqual(Set(settings.writtenKeys), Set([
            SettingKey<[String: String]>.extensionTrust.name,
            SettingKey<[String: String]>.extensionTrustHashes.name,
            SettingKey<[String: Int]>.extensionTrustHashSchemes.name,
            SettingKey<Bool>.extensionTrustMigrated.name
        ]))

        // Re-evaluating the unchanged package must write zero keys.
        settings.resetWrites()
        let secondPlan = store.evaluate(actions: [action], in: dir, appVersion: "1.0.0", precomputedPackages: precomputed)
        XCTAssertFalse(secondPlan.trustChanged)
        XCTAssertFalse(secondPlan.hashesChanged)
        XCTAssertFalse(secondPlan.hashSchemesChanged)
        XCTAssertFalse(secondPlan.sourcesChanged)
        XCTAssertFalse(secondPlan.migratedChanged)
        XCTAssertTrue(settings.writtenKeys.isEmpty)
    }
}
