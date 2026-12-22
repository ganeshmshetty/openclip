// ExtensionPackageHashResolver.swift
// OpenClip
//
// Content hashing for the tamper-watch. A manifest package's digest covers the manifest bytes
// followed by each referenced script file's bytes (recursively through sub-actions), so any edit
// to the manifest or a script it runs changes the hash. Standalone scripts hash the file bytes.
// Pure Core — no AppKit/SwiftUI.
import Foundation
import CryptoKit

public enum ExtensionPackageHashResolver {
    /// Which files feed `packageHash` and how the payload is framed. Bump this whenever the digest
    /// changes for unchanged content, so stored trust baselines are re-recorded instead of read as tampering.
    public static let currentSchemeVersion = 1

    /// SHA-256 over the manifest, then each referenced script's bytes (recursively through sub-actions).
    /// Length-prefixed framing keeps the payload unambiguous; unreadable scripts are skipped.
    public static func packageHash(manifestURL: URL, manifest: ExtensionMetadata) -> String? {
        digest(manifestURL: manifestURL, manifest: manifest, includeHiddenFiles: true)
    }

    /// Digest a retired scheme produced for the current content, used only to verify a stored baseline
    /// before re-recording it. Scheme 0 reproduces the 1.10 digest (same payload, hidden files skipped);
    /// baselines from older releases whose digest differed stay gated. Nil means this build cannot
    /// reproduce the scheme, so the caller must fail closed.
    public static func baselineHash(for action: any Action, in directory: URL, scheme: Int) -> String? {
        guard scheme == 0 else { return nil }
        return resolveDigest(for: action, in: directory) { manifestURL, manifest in
            digest(manifestURL: manifestURL, manifest: manifest, includeHiddenFiles: false)
        }
    }

    private static let chunkSize = 64 * 1024

    private static func digest(manifestURL: URL, manifest: ExtensionMetadata, includeHiddenFiles: Bool) -> String? {
        let directory = manifestURL.deletingLastPathComponent()
        let canonicalDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
        let canonicalDirPath = canonicalDirectory.path.hasSuffix("/") ? canonicalDirectory.path : canonicalDirectory.path + "/"
        var hasher = SHA256()
        guard appendFileComponent(
            to: &hasher,
            relativePath: manifestURL.lastPathComponent,
            url: manifestURL
        ) else { return nil }
        
        var visited = Set<String>()
        visited.insert(normalizedRelativePath(manifestURL.lastPathComponent))
        
        for name in referencedScriptNames(actions: manifest.actions) {
            let scriptURL = directory.appendingPathComponent(name)
            guard Constants.isPathSafe(destinationURL: scriptURL, baseDirectory: canonicalDirectory) else { continue }
            let canonicalScript = scriptURL.resolvingSymlinksInPath().standardizedFileURL
            guard canonicalScript.path.hasPrefix(canonicalDirPath) else { continue }
            let rel = String(canonicalScript.path.dropFirst(canonicalDirPath.count))
            let normalized = normalizedRelativePath(rel)
            visited.insert(normalized)
            _ = appendFileComponent(to: &hasher, relativePath: normalized, url: canonicalScript)
        }

        if let enumerator = FileManager.default.enumerator(
            at: canonicalDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: includeHiddenFiles ? [] : [.skipsHiddenFiles]
        ) {
            var extraFiles: [(relativePath: String, url: URL)] = []
            for case let fileURL as URL in enumerator {
                if includeHiddenFiles, isIgnoredMetadata(fileURL) {
                    if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                      values.isRegularFile == true else { continue }
                let canonicalFile = fileURL.resolvingSymlinksInPath().standardizedFileURL
                guard canonicalFile.path.hasPrefix(canonicalDirPath) else { continue }
                let rel = String(canonicalFile.path.dropFirst(canonicalDirPath.count))
                let normalized = normalizedRelativePath(rel)
                if !visited.contains(normalized) {
                    extraFiles.append((relativePath: rel, url: canonicalFile))
                }
            }
            extraFiles.sort { $0.relativePath < $1.relativePath }
            for extra in extraFiles {
                _ = appendFileComponent(
                    to: &hasher,
                    relativePath: extra.relativePath,
                    url: extra.url
                )
            }
        }
        
        return hexDigest(hasher.finalize())
    }

    /// Filesystem/VCS metadata that changes without changing the extension. Hidden files that could be
    /// loaded by `require()` are still hashed.
    private static let ignoredMetadataNames: Set<String> = [".DS_Store", ".localized", ".git", ".svn", ".hg"]

    private static func isIgnoredMetadata(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return ignoredMetadataNames.contains(name) || name.hasPrefix("._")
    }

    /// Frames and streams one file component as [path length][path][data length][data], with lengths
    /// 8-byte big-endian. Returns false when the file cannot be opened or read completely; the
    /// caller skips the component.
    private static func appendFileComponent(
        to hasher: inout SHA256,
        relativePath: String,
        url: URL
    ) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let fileSize: UInt64
        do {
            fileSize = try handle.seekToEnd()
            try handle.seek(toOffset: 0)
        } catch {
            return false
        }
        var updatedHasher = hasher
        let pathData = Data(normalizedRelativePath(relativePath).utf8)
        appendLength(UInt64(pathData.count), to: &updatedHasher)
        updatedHasher.update(data: pathData)
        appendLength(fileSize, to: &updatedHasher)
        do {
            while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                updatedHasher.update(data: chunk)
            }
        } catch {
            return false
        }
        hasher = updatedHasher
        return true
    }

    private static func appendLength(_ length: UInt64, to hasher: inout SHA256) {
        var bigEndian = length.bigEndian
        withUnsafeBytes(of: &bigEndian) { buffer in
            hasher.update(bufferPointer: buffer)
        }
    }

    private static func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Normalizes to a `/`-separated path relative to the package directory.
    private static func normalizedRelativePath(_ path: String) -> String {
        var normalized = (path as NSString).standardizingPath
        if normalized.hasPrefix("/") {
            normalized = String(normalized.dropFirst())
        }
        return normalized
    }

    public static func fileHash(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hexDigest(hasher.finalize())
    }

    /// Hash of the package backing an already-loaded action: manifest packages via
    /// `locateManifest`, standalone scripts via their script URL, or package-id lookup.
    public static func packageHash(for action: any Action, in directory: URL) -> String? {
        resolveDigest(for: action, in: directory) { manifestURL, manifest in
            packageHash(manifestURL: manifestURL, manifest: manifest)
        }
    }

    private static func resolveDigest(
        for action: any Action,
        in directory: URL,
        manifestDigest: (URL, ExtensionMetadata) -> String?
    ) -> String? {
        if let located = ExtensionManifestStore.locateManifest(for: action, in: directory) {
            return manifestDigest(located.manifestURL, located.manifest)
        }
        if let script = action as? ScriptAction {
            return fileHash(script.scriptURL)
        }
        if let packageID = ActionIdentity.extensionPackageID(of: action) {
            return packageHash(forPackageID: packageID, in: directory, manifestDigest: manifestDigest)
        }
        return nil
    }

    /// Hash of the package with `packageID` in `directory`, resolved the way the loader does.
    public static func packageHash(forPackageID: String, in directory: URL) -> String? {
        packageHash(forPackageID: forPackageID, in: directory) { manifestURL, manifest in
            packageHash(manifestURL: manifestURL, manifest: manifest)
        }
    }

    static func packageHash(
        forPackageID: String,
        in directory: URL,
        manifestDigest: (URL, ExtensionMetadata) -> String?
    ) -> String? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return nil
        }
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = item.lastPathComponent
            guard !name.hasPrefix("."), name != "__MACOSX" else { continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let manifestFile = ExtensionManifestStore.manifestFileURL(in: item),
                   let manifest = ExtensionManifestStore.readManifest(at: manifestFile) {
                    if manifest.identifier == forPackageID {
                        return manifestDigest(manifestFile, manifest)
                    }
                    continue
                }
                if let dirItems = try? FileManager.default.contentsOfDirectory(at: item, includingPropertiesForKeys: [.isDirectoryKey])
                    .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    for child in dirItems where !child.lastPathComponent.hasPrefix(".") {
                        var childIsDir: ObjCBool = false
                        guard FileManager.default.fileExists(atPath: child.path, isDirectory: &childIsDir),
                              !childIsDir.boolValue else { continue }
                        if matchesStandaloneFile(child, packageID: forPackageID) {
                            return fileHash(child)
                        }
                    }
                }
            } else if matchesStandaloneFile(item, packageID: forPackageID) {
                return fileHash(item)
            }
        }
        return nil
    }

    static func matchesStandaloneFile(_ fileURL: URL, packageID: String) -> Bool {
        let synthesized = "\(Constants.customIdentifierPrefix)\(fileURL.lastPathComponent)"
        if synthesized == packageID { return true }
        if declaredIdentifier(of: fileURL) == packageID { return true }
        if snippetIdentifier(of: fileURL) == packageID { return true }
        return false
    }

    static func snippetIdentifier(of fileURL: URL) -> String? {
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        return OpenClipSnippetParser.parseSnippetMetadata(snippet: content)?.manifest.identifier
    }

    /// The id a standalone script declares in its header. Shared with uninstall matching; never use filename heuristics.
    static func declaredIdentifier(of scriptURL: URL) -> String? {
        guard let content = try? String(contentsOf: scriptURL, encoding: .utf8) else { return nil }
        let lines = content.components(separatedBy: .newlines).prefix(Constants.maxHeaderLinesToScan)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(Constants.identifierPrefixHash)
                || trimmed.hasPrefix(Constants.identifierPrefixSlash)
                || trimmed.hasPrefix("// identifier:") {
                return String(trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).last ?? "").trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func referencedScriptNames(actions: [ExtensionActionMetadata]) -> [String] {
        var names: [String] = []
        func visit(_ actions: [ExtensionActionMetadata]) {
            for action in actions {
                if let script = action.script, !script.isEmpty { names.append(script) }
                if let predicate = action.requirements?.predicate, !predicate.isEmpty {
                    names.append(predicate)
                }
                visit(action.subActions ?? [])
            }
        }
        visit(actions)
        return names
    }
}