import XCTest
@testable import Core
@testable import OpenClip

final class RemoteExtensionInstallerTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
    }

    func testValidateDestinationPathPreventsZipSlip() {
        let targetDir = URL(fileURLWithPath: "/Users/test/.openclip/extensions")
        let validPath = URL(fileURLWithPath: "/Users/test/.openclip/extensions/my_extension.openclipext")
        let invalidPath = URL(fileURLWithPath: "/Users/test/.openclip/extensions/../../etc/passwd")
        
        XCTAssertTrue(RemoteExtensionInstaller.isPathSafe(destinationURL: validPath, baseDirectory: targetDir))
        XCTAssertFalse(RemoteExtensionInstaller.isPathSafe(destinationURL: invalidPath, baseDirectory: targetDir))
    }

    func testValidateDestinationPathRejectsPrefixSibling() {
        let targetDir = URL(fileURLWithPath: "/Users/test/.openclip/extensions")
        let sibling = URL(fileURLWithPath: "/Users/test/.openclip/extensions2/my_extension.openclipext")
        let baseFile = URL(fileURLWithPath: "/Users/test/.openclip/extensions")
        
        XCTAssertFalse(RemoteExtensionInstaller.isPathSafe(destinationURL: sibling, baseDirectory: targetDir))
        XCTAssertTrue(RemoteExtensionInstaller.isPathSafe(destinationURL: baseFile, baseDirectory: targetDir))
    }

    func testAllowsStoreHostsAndOfficialGitHubRelease() {
        XCTAssertTrue(RemoteExtensionInstaller.isAllowedSource(URL(string: "https://www.getopenclip.app/packages/test.zip")!))
        XCTAssertTrue(RemoteExtensionInstaller.isAllowedSource(URL(string: "https://getopenclip.app/packages/test.zip")!))
        XCTAssertTrue(RemoteExtensionInstaller.isAllowedSource(URL(string: "https://github.com/ganeshmshetty/openclip-extensions/releases/download/com.test@1.0.0/Test.openclipext.zip")!))
    }

    func testRejectsArbitraryGitHubRepositoryAndRawHost() {
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(URL(string: "https://github.com/attacker/repo/releases/download/v1/evil.zip")!))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(URL(string: "https://raw.githubusercontent.com/ganeshmshetty/openclip-extensions/main/evil.zip")!))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(URL(string: "https://getopenclip.vercel.app/packages/test.zip")!))
    }

    func testRejectsNonHTTPSAndNonDefaultPort() {
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(URL(string: "http://www.getopenclip.app/packages/test.zip")!))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(URL(string: "https://github.com:8443/ganeshmshetty/openclip-extensions/releases/download/v1/test.zip")!))
    }

    func testRejectsDotSegmentAndEncodedTraversal() {
        let base = "https://github.com/ganeshmshetty/openclip-extensions/releases/download/"
        let literal = URL(string: base + "../../attacker/evil/releases/download/v1/evil.zip")!
        let encoded = URL(string: base + "%2e%2e/%2e%2e/attacker/evil/releases/download/v1/evil.zip")!
        let doubleEncoded = URL(string: base + "%252e%252e/%252e%252e/attacker/evil/releases/download/v1/evil.zip")!

        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(literal))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(encoded))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(doubleEncoded))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedRedirect(literal, allowsGitHubAssets: true))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedRedirect(encoded, allowsGitHubAssets: true))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedRedirect(doubleEncoded, allowsGitHubAssets: true))
    }

    func testGitHubAssetRedirectsRequireGitHubReleaseSource() {
        let asset = URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/test.zip")!
        XCTAssertTrue(RemoteExtensionInstaller.isAllowedRedirect(asset, allowsGitHubAssets: true))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedRedirect(asset, allowsGitHubAssets: false))
        XCTAssertFalse(RemoteExtensionInstaller.isAllowedSource(asset))
        XCTAssertTrue(RemoteExtensionInstaller.isAllowedRedirect(
            URL(string: "https://www.getopenclip.app/packages/test.zip")!,
            allowsGitHubAssets: false
        ))
    }

    func testStoreToOfficialGitHubReleaseRedirectAllowsSecondHopToAssetCDN() {
        let delegate = AllowlistRedirectDelegate(allowsGitHubAssets: false)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: "https://www.getopenclip.app/packages/test.zip")!)
        let dummyResponse = HTTPURLResponse(
            url: URL(string: "https://www.getopenclip.app/packages/test.zip")!,
            statusCode: 302,
            httpVersion: nil,
            headerFields: nil
        )!

        // Direct CDN hop before hitting official GitHub release must be rejected.
        let assetURL = URL(string: "https://objects.githubusercontent.com/github-production-release-asset/test.zip")!
        let directExpectation = expectation(description: "direct CDN rejected")
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: dummyResponse, newRequest: URLRequest(url: assetURL)) { result in
            XCTAssertNil(result)
            directExpectation.fulfill()
        }
        wait(for: [directExpectation], timeout: 1.0)
        XCTAssertFalse(delegate.currentAllowsGitHubAssets)

        // Hop 1: Store redirects to official GitHub release URL -> allowed and enables asset CDN.
        let releaseURL = URL(string: "https://github.com/ganeshmshetty/openclip-extensions/releases/download/com.test@1.0.0/Test.openclipext.zip")!
        let hop1Expectation = expectation(description: "hop 1 allowed")
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: dummyResponse, newRequest: URLRequest(url: releaseURL)) { result in
            XCTAssertEqual(result?.url, releaseURL)
            hop1Expectation.fulfill()
        }
        wait(for: [hop1Expectation], timeout: 1.0)
        XCTAssertTrue(delegate.currentAllowsGitHubAssets)

        // Hop 2: Official GitHub release redirects to objects.githubusercontent.com -> allowed.
        let hop2Expectation = expectation(description: "hop 2 allowed")
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: dummyResponse, newRequest: URLRequest(url: assetURL)) { result in
            XCTAssertEqual(result?.url, assetURL)
            hop2Expectation.fulfill()
        }
        wait(for: [hop2Expectation], timeout: 1.0)
    }


    func testSHA256MatchesKnownDigestAndChecksumVerification() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-checksum-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("package.zip")
        try Data("hello".utf8).write(to: file)

        let expected = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        XCTAssertEqual(try RemoteExtensionInstaller.sha256Hex(fileAt: file), expected)
        XCTAssertNoThrow(try RemoteExtensionInstaller.verifyChecksum(fileAt: file, expectedSHA256: expected))
        XCTAssertNoThrow(try RemoteExtensionInstaller.verifyChecksum(fileAt: file, expectedSHA256: "  " + expected.uppercased() + "\n"))
        XCTAssertNoThrow(try RemoteExtensionInstaller.verifyChecksum(fileAt: file, expectedSHA256: nil))
        XCTAssertNoThrow(try RemoteExtensionInstaller.verifyChecksum(fileAt: file, expectedSHA256: ""))
    }

    func testRequiredChecksumRejectsMissingHashAndAcceptsMatchingHash() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-checksum-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("package.zip")
        try Data("hello".utf8).write(to: file)

        do {
            try await RemoteExtensionInstaller.verifyChecksumInBackground(
                fileAt: file,
                expectedSHA256: nil,
                requireChecksum: true
            )
            XCTFail("Missing required checksum should be rejected")
        } catch {
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, "RemoteExtensionInstaller")
            XCTAssertEqual(nsError.code, 422)
            XCTAssertEqual(nsError.localizedDescription, String(localized: "The extension is missing its checksum and was not installed."))
        }

        let expected = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        try await RemoteExtensionInstaller.verifyChecksumInBackground(
            fileAt: file,
            expectedSHA256: expected,
            requireChecksum: true
        )
    }

    func testChecksumMismatchIsRejectedWithClearError() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip-checksum-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("package.zip")
        try Data("tampered".utf8).write(to: file)

        XCTAssertThrowsError(try RemoteExtensionInstaller.verifyChecksum(
            fileAt: file,
            expectedSHA256: "0000000000000000000000000000000000000000000000000000000000000000"
        )) { error in
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, "RemoteExtensionInstaller")
            XCTAssertEqual(nsError.code, 422)
            XCTAssertEqual(nsError.localizedDescription, String(localized: "The downloaded extension failed checksum verification and was not installed."))
        }
    }

    @MainActor
    func testConfirmInstallUsesPromptHandlerAndFormatsAlert() {
        var capturedTitle: String?
        var capturedMessage: String?
        var capturedButtons: [String] = []

        RemoteExtensionInstaller.shared.promptHandler = { alert in
            capturedTitle = alert.messageText
            capturedMessage = alert.informativeText
            capturedButtons = alert.buttons.map(\.title)
            return .alertFirstButtonReturn
        }
        defer { RemoteExtensionInstaller.shared.promptHandler = { $0.runModal() } }

        let url = URL(string: "https://www.getopenclip.app/packages/test.zip")!
        XCTAssertTrue(RemoteExtensionInstaller.shared.confirmInstall(name: "Test Ext", packageID: "com.test.ext", downloadURL: url))
        XCTAssertEqual(capturedTitle, String(localized: "Install \"Test Ext\"?"))
        XCTAssertEqual(capturedMessage, String(localized: "Extensions can run scripts when you select text."))
        XCTAssertEqual(capturedButtons, [String(localized: "Install"), String(localized: "Cancel")])

        RemoteExtensionInstaller.shared.promptHandler = { _ in .alertSecondButtonReturn }
        XCTAssertFalse(RemoteExtensionInstaller.shared.confirmInstall(name: nil, packageID: "com.test.ext", downloadURL: url))
    }
}
