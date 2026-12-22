import XCTest
@testable import Core

final class ExtensionPackageHashResolverTests: XCTestCase {
    var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { TestIsolation.reset() }
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    @MainActor
    func testOpenClipVersionDecodes() throws {
        let data = Data("""
        {"identifier":"com.t.v","name":"V","minOpenClipVersion":"1.5.0",
         "actions":[{"title":"A","type":"url","url":"https://x.com/{query}"}]}
        """.utf8)
        let manifest = try ExtensionManifestStore.decodeManifest(from: data)
        XCTAssertEqual(manifest.minOpenClipVersion, "1.5.0")
    }

    func testManifestHashChangesWhenScriptChanges() throws {
        let pkg = tempDir.appendingPathComponent("hash.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let scriptURL = pkg.appendingPathComponent("main.sh")
        try writePackage(identifier: "com.t.hash", manifestURL: manifestURL, scriptURL: scriptURL, script: "echo one")

        let manifest = ExtensionManifestStore.readManifest(at: manifestURL)!
        let before = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))

        try "echo two".write(to: scriptURL, atomically: true, encoding: .utf8)
        let after = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        XCTAssertNotEqual(before, after, "a script edit must change the package hash")
    }

    func testStandaloneScriptFileHashIsContentSensitive() throws {
        let file = tempDir.appendingPathComponent("standalone.sh")
        try "content-a".write(to: file, atomically: true, encoding: .utf8)
        let h1 = try XCTUnwrap(ExtensionPackageHashResolver.fileHash(file))
        try "content-b".write(to: file, atomically: true, encoding: .utf8)
        let h2 = try XCTUnwrap(ExtensionPackageHashResolver.fileHash(file))
        XCTAssertEqual(h1.count, 64)
        XCTAssertNotEqual(h1, h2)
    }

    @MainActor
    func testPackageHashForPackageIDFindsManifestPackage() throws {
        let pkg = tempDir.appendingPathComponent("find.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let scriptURL = pkg.appendingPathComponent("main.sh")
        try writePackage(identifier: "com.t.find", manifestURL: manifestURL, scriptURL: scriptURL, script: "echo find")

        let hash = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(forPackageID: "com.t.find", in: tempDir))
        XCTAssertEqual(hash, ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: ExtensionManifestStore.readManifest(at: manifestURL)!))
    }

    func testAddingReferencedScriptChangesHash() throws {
        let pkg = tempDir.appendingPathComponent("multi.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let scriptURL = pkg.appendingPathComponent("main.sh")
        try writePackage(identifier: "com.t.multi", manifestURL: manifestURL, scriptURL: scriptURL, script: "echo one")

        let manifest = ExtensionManifestStore.readManifest(at: manifestURL)!
        let before = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))

        let secondScript = pkg.appendingPathComponent("aux.sh")
        try "echo two".write(to: secondScript, atomically: true, encoding: .utf8)
        let extended = ExtensionMetadata(
            identifier: manifest.identifier, name: manifest.name,
            actions: manifest.actions + [ExtensionActionMetadata(title: "B", script: "aux.sh", type: "script")],
            version: manifest.version
        )
        let after = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: extended))
        XCTAssertNotEqual(before, after, "adding a referenced script component must change the package hash")
    }

    func testUnreadableReferencedScriptIsSkippedNotFatal() throws {
        let pkg = tempDir.appendingPathComponent("skip.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        try """
        {"identifier":"com.t.skip","name":"Pkg","actions":[
          {"title":"A","type":"script","script":"missing.sh"},
          {"title":"B","type":"script","script":"present.sh"}
        ]}
        """.write(to: manifestURL, atomically: true, encoding: .utf8)
        try "echo present".write(to: pkg.appendingPathComponent("present.sh"), atomically: true, encoding: .utf8)

        let manifest = ExtensionManifestStore.readManifest(at: manifestURL)!
        let hash = ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest)
        XCTAssertNotNil(hash, "an unreadable referenced script must not void the package hash")
    }

    @MainActor
    func testManifestLookupByPackageID() throws {
        let pkg = tempDir.appendingPathComponent("lookup.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let scriptURL = pkg.appendingPathComponent("main.sh")
        try writePackage(identifier: "com.t.lookup", manifestURL: manifestURL, scriptURL: scriptURL, script: "echo lookup")

        let manifest = try XCTUnwrap(ExtensionManifestStore.manifest(forPackageID: "com.t.lookup", in: tempDir))
        XCTAssertEqual(manifest.identifier, "com.t.lookup")
        XCTAssertNil(ExtensionManifestStore.manifest(forPackageID: "com.t.missing", in: tempDir))
    }

    func testReferencedScriptEscapingViaParentTraversalIsSkipped() throws {
        let outsideScript = tempDir.appendingPathComponent("outside.sh")
        try "echo outside".write(to: outsideScript, atomically: true, encoding: .utf8)

        let pkg = tempDir.appendingPathComponent("escape.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        try """
        {"identifier":"com.t.escape","name":"Escape","actions":[{"title":"A","type":"script","script":"../outside.sh"}]}
        """.write(to: manifestURL, atomically: true, encoding: .utf8)

        let manifest = ExtensionManifestStore.readManifest(at: manifestURL)!
        let hash1 = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))

        // Modifying the outside script must not change the package hash since it was skipped
        try "echo modified".write(to: outsideScript, atomically: true, encoding: .utf8)
        let hash2 = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        XCTAssertEqual(hash1, hash2, "outside script via traversal must be ignored by packageHash")
    }

    func testReferencedScriptSymlinkEscapingIsSkipped() throws {
        let outsideScript = tempDir.appendingPathComponent("outside_symlink.sh")
        try "echo outside".write(to: outsideScript, atomically: true, encoding: .utf8)

        let pkg = tempDir.appendingPathComponent("symlink.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let symlinkURL = pkg.appendingPathComponent("link.sh")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideScript)

        try """
        {"identifier":"com.t.symlink","name":"Symlink","actions":[{"title":"A","type":"script","script":"link.sh"}]}
        """.write(to: manifestURL, atomically: true, encoding: .utf8)

        let manifest = ExtensionManifestStore.readManifest(at: manifestURL)!
        let hash1 = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))

        // Modifying the outside script targeted by symlink must not change the package hash
        try "echo modified".write(to: outsideScript, atomically: true, encoding: .utf8)
        let hash2 = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        XCTAssertEqual(hash1, hash2, "outside script via symlink must be ignored by packageHash")
    }

    func testPredicateFileChangesPackageHashEvenWhenHidden() throws {
        let pkg = tempDir.appendingPathComponent("predicate.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let predicateURL = pkg.appendingPathComponent(".visible.js")
        try """
        {"identifier":"com.t.predicate","name":"Predicate","actions":[
          {"title":"A","type":"js","scriptCode":"return text;","requirements":{"predicate":".visible.js"}}
        ]}
        """.write(to: manifestURL, atomically: true, encoding: .utf8)
        try "module.exports = function() { return true; };"
            .write(to: predicateURL, atomically: true, encoding: .utf8)

        let manifest = ExtensionManifestStore.readManifest(at: manifestURL)!
        let before = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        try "module.exports = function() { return false; };"
            .write(to: predicateURL, atomically: true, encoding: .utf8)
        let after = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        XCTAssertNotEqual(before, after, "a predicate edit must change the package hash even when the file is hidden")
    }

    func testHiddenModuleChangesPackageHash() throws {
        let pkg = tempDir.appendingPathComponent("hidden.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let scriptURL = pkg.appendingPathComponent("main.sh")
        try writePackage(identifier: "com.t.hidden", manifestURL: manifestURL, scriptURL: scriptURL, script: "echo main")
        let hiddenURL = pkg.appendingPathComponent(".helper.js")
        try "module.exports = 1".write(to: hiddenURL, atomically: true, encoding: .utf8)

        let manifest = ExtensionManifestStore.readManifest(at: manifestURL)!
        let before = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        try "module.exports = 2".write(to: hiddenURL, atomically: true, encoding: .utf8)
        let after = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        XCTAssertNotEqual(before, after, "a hidden require-able module must change the package hash")
    }

    func testFilesystemMetadataDoesNotChangePackageHash() throws {
        let pkg = tempDir.appendingPathComponent("metadata.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let scriptURL = pkg.appendingPathComponent("main.sh")
        try writePackage(identifier: "com.t.metadata", manifestURL: manifestURL, scriptURL: scriptURL, script: "echo main")

        let manifest = ExtensionManifestStore.readManifest(at: manifestURL)!
        let before = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        try "junk".write(to: pkg.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: pkg.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "config".write(to: pkg.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
        let after = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))
        XCTAssertEqual(before, after, "Finder/VCS metadata must not look like package drift")
    }

    @MainActor
    func testRetiredSchemeVerifiesContentWithoutHiddenFiles() async throws {
        let pkg = tempDir.appendingPathComponent("legacy.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        let scriptURL = pkg.appendingPathComponent("main.sh")
        try writePackage(identifier: "com.t.legacy", manifestURL: manifestURL, scriptURL: scriptURL, script: "echo main")

        let actions = await ExtensionManager.scanActionsForTest(in: tempDir)
        let action = try XCTUnwrap(actions.first)
        let baseline = try XCTUnwrap(ExtensionPackageHashResolver.baselineHash(for: action, in: tempDir, scheme: 0))

        try "node_modules\n".write(to: pkg.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        let legacyAfter = try XCTUnwrap(ExtensionPackageHashResolver.baselineHash(for: action, in: tempDir, scheme: 0))
        let manifest = try XCTUnwrap(ExtensionManifestStore.readManifest(at: manifestURL))
        let currentAfter = try XCTUnwrap(ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest))

        XCTAssertEqual(baseline, legacyAfter, "scheme 0 must keep ignoring hidden files")
        XCTAssertNotEqual(baseline, currentAfter, "the current scheme must cover the hidden file")
        XCTAssertNil(
            ExtensionPackageHashResolver.baselineHash(for: action, in: tempDir, scheme: ExtensionPackageHashResolver.currentSchemeVersion),
            "the current scheme is not a retired baseline"
        )
    }

    func testStreamingFileHashMatchesWholeBufferForLargeFile() throws {
        let file = tempDir.appendingPathComponent("large.bin")
        var data = Data(capacity: 200_000)
        for index in 0..<200_000 {
            data.append(UInt8((index &* 31 &+ 7) % 251))
        }
        try data.write(to: file)

        XCTAssertEqual(
            ExtensionPackageHashResolver.fileHash(file),
            ContentFingerprint.sha256Hex(data)
        )
    }

    @MainActor
    func testStreamingPackageHashMatchesWholeBufferFramingForLargeMultiFilePackage() async throws {
        let pkg = tempDir.appendingPathComponent("streaming.openclipext")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let manifestURL = pkg.appendingPathComponent("openclip.json")
        try """
        {"identifier":"com.t.stream","name":"Stream","actions":[
          {"title":"A","type":"script","script":"main.sh"},
          {"title":"B","type":"script","script":"sub.sh"}
        ]}
        """.write(to: manifestURL, atomically: true, encoding: .utf8)

        func payload(_ count: Int, seed: Int) -> Data {
            var data = Data(capacity: count)
            for index in 0..<count {
                data.append(UInt8((index &* seed &+ 11) % 251))
            }
            return data
        }
        let mainURL = pkg.appendingPathComponent("main.sh")
        let subURL = pkg.appendingPathComponent("sub.sh")
        let hiddenExtraURL = pkg.appendingPathComponent(".helper.js")
        let notesURL = pkg.appendingPathComponent("notes.txt")
        try payload(150_000, seed: 31).write(to: mainURL)
        try payload(80_000, seed: 37).write(to: subURL)
        try payload(90_000, seed: 41).write(to: hiddenExtraURL)
        try "notes".write(to: notesURL, atomically: true, encoding: .utf8)

        let manifest = try XCTUnwrap(ExtensionManifestStore.readManifest(at: manifestURL))
        let currentExpected = ContentFingerprint.sha256Hex(try framedPayload([
            (manifestURL.lastPathComponent, manifestURL),
            ("main.sh", mainURL),
            ("sub.sh", subURL),
            (".helper.js", hiddenExtraURL),
            ("notes.txt", notesURL)
        ]))
        XCTAssertEqual(
            ExtensionPackageHashResolver.packageHash(manifestURL: manifestURL, manifest: manifest),
            currentExpected
        )

        let actions = await ExtensionManager.scanActionsForTest(in: tempDir)
        let action = try XCTUnwrap(actions.first)
        let legacyExpected = ContentFingerprint.sha256Hex(try framedPayload([
            (manifestURL.lastPathComponent, manifestURL),
            ("main.sh", mainURL),
            ("sub.sh", subURL),
            ("notes.txt", notesURL)
        ]))
        XCTAssertEqual(
            ExtensionPackageHashResolver.baselineHash(for: action, in: tempDir, scheme: 0),
            legacyExpected
        )
    }

    private func framedPayload(_ files: [(relativePath: String, url: URL)]) throws -> Data {
        var payload = Data()
        for file in files {
            let pathData = Data(normalizedRelativePath(file.relativePath).utf8)
            appendLengthPrefixed(&payload, pathData)
            appendLengthPrefixed(&payload, try Data(contentsOf: file.url))
        }
        return payload
    }

    private func appendLengthPrefixed(_ payload: inout Data, _ bytes: Data) {
        var length = UInt64(bytes.count).bigEndian
        withUnsafeBytes(of: &length) { payload.append(contentsOf: $0) }
        payload.append(bytes)
    }

    private func normalizedRelativePath(_ path: String) -> String {
        var normalized = (path as NSString).standardizingPath
        if normalized.hasPrefix("/") {
            normalized = String(normalized.dropFirst())
        }
        return normalized
    }

    private func writePackage(identifier: String, manifestURL: URL, scriptURL: URL, script: String) throws {
        try """
        {"identifier":"\(identifier)","name":"Pkg","actions":[{"title":"A","type":"script","script":"main.sh"}]}
        """.write(to: manifestURL, atomically: true, encoding: .utf8)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    }
}