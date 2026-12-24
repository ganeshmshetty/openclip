import XCTest
@testable import Core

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

    func testEvaluatePersistsOnlyChangedKeysFromPlan() {
        let settings = MemorySettingsStore()
        let store = ExtensionTrustStore(settings: settings)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-trust-store-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let plan = store.evaluate(actions: [], in: dir, appVersion: "1.0.0", precomputedPackages: [:])
        XCTAssertTrue(plan.actions.isEmpty)
        XCTAssertEqual(settings.get(.extensionTrustMigrated), plan.isMigrated)
    }
}
