// RemoteExtensionInstaller.swift
// OpenClip
//
// Downloads and unpacks remote extension packages from the extension store into the local Application Support directory.
import AppKit
import CryptoKit
import Foundation
import os
import Core

@MainActor
public final class RemoteExtensionInstaller: Sendable {
    public static let shared = RemoteExtensionInstaller()

    /// Prompt handler for install confirmation; overridable in tests.
    public var promptHandler: (NSAlert) -> NSApplication.ModalResponse = { alert in
        alert.runModal()
    }

    private init() {}

    /// Confirms downloading and installing an extension from a remote URL (Store or website deep link).
    public func confirmInstall(name: String?, packageID: String, downloadURL: URL) -> Bool {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.flatMap { $0.isEmpty ? nil : $0 } ?? packageID
        let alert = NSAlert()
        alert.messageText = String(localized: "Install \"\(displayName)\"?")
        alert.informativeText = String(localized: "Extensions can run scripts when you select text.")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Install"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return promptHandler(alert) == .alertFirstButtonReturn
    }
    
    public nonisolated static func isPathSafe(destinationURL: URL, baseDirectory: URL) -> Bool {
        Constants.isPathSafe(destinationURL: destinationURL, baseDirectory: baseDirectory)
    }
    
    /// Store-controlled package hosts.
    nonisolated static let storeDownloadHosts: Set<String> = [
        "getopenclip.app",
        "www.getopenclip.app",
        "openclip.app",
    ]

    /// GitHub release assets redirect to one of these CDNs. They are not accepted as an initial source.
    nonisolated static let githubAssetHosts: Set<String> = [
        "release-assets.githubusercontent.com",
        "objects.githubusercontent.com",
    ]

    nonisolated static let githubReleaseHost = "github.com"
    nonisolated static let officialGitHubReleasePathPrefix =
        "/ganeshmshetty/openclip-extensions/releases/download/"
    nonisolated private static let officialGitHubReleaseSegments =
        officialGitHubReleasePathPrefix.split(separator: "/").map(String.init)

    public func installFromRemoteURL(
        _ downloadURL: URL,
        extensionID: String,
        requireCompatibleAppVersion: Bool = false,
        expectedSHA256: String? = nil,
        requireChecksum: Bool = false
    ) async throws -> [any Action] {
        Log.extensions.notice("Starting installation for extension '\(extensionID, privacy: .public)'. Initial API URL: \(downloadURL, privacy: .public)")

        guard Self.isAllowedSource(downloadURL) else {
            Log.extensions.error("URL is not an allowed extension source: \(downloadURL, privacy: .public)")
            throw NSError(domain: "RemoteExtensionInstaller", code: 400, userInfo: [NSLocalizedDescriptionKey: "Download source is not allowed"])
        }
        let allowsGitHubAssets = Self.isOfficialGitHubReleaseURL(downloadURL)
        let redirectDelegate = AllowlistRedirectDelegate(allowsGitHubAssets: allowsGitHubAssets)

        // Redirect delegate enforces the allowlist on every hop; URLSession follows redirects silently.
        let session = URLSession(
            configuration: .ephemeral,
            delegate: redirectDelegate,
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }
        
        Log.extensions.notice("Downloading package from allowed source \(downloadURL, privacy: .public)")
        
        let (tempLocalURL, response) = try await session.download(from: downloadURL)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "RemoteExtensionInstaller", code: 500, userInfo: [NSLocalizedDescriptionKey: "Non-HTTP response received."])
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 404 {
                throw NSError(domain: "RemoteExtensionInstaller", code: 404, userInfo: [NSLocalizedDescriptionKey: "Download URL is not reachable: \(downloadURL.absoluteString)"])
            }
            throw NSError(domain: "RemoteExtensionInstaller", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "Server returned status \(httpResponse.statusCode)"])
        }
        guard Self.isAllowedResponse(response, allowsGitHubAssets: redirectDelegate.currentAllowsGitHubAssets) else {
            throw NSError(domain: "RemoteExtensionInstaller", code: 403, userInfo: [NSLocalizedDescriptionKey: "Download redirected to an untrusted host"])
        }

        do {
            try await Self.verifyChecksumInBackground(
                fileAt: tempLocalURL,
                expectedSHA256: expectedSHA256,
                requireChecksum: requireChecksum
            )
        } catch {
            try? FileManager.default.removeItem(at: tempLocalURL)
            throw error
        }

        // Move the .tmp download to a .zip path so installExtension recognizes the archive.
        let zipTempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclip_ext_\(extensionID)_\(UUID().uuidString).zip")
        try? FileManager.default.removeItem(at: zipTempURL)
        try FileManager.default.moveItem(at: tempLocalURL, to: zipTempURL)
        
        defer { try? FileManager.default.removeItem(at: zipTempURL) }
        let installedActions = try await ExtensionManager.shared.installExtension(
            from: zipTempURL,
            source: ExtensionSource.store.rawValue,
            expectedPackageID: extensionID,
            requireCompatibleAppVersion: requireCompatibleAppVersion
        )
        Log.extensions.notice("Successfully installed extension '\(extensionID, privacy: .public)'. Total actions added: \(installedActions.count)")
        return installedActions
    }
    
    nonisolated static func sha256Hex(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func expectedChecksum(_ expectedSHA256: String?, requireChecksum: Bool) throws -> String? {
        let normalized = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if requireChecksum && (normalized?.isEmpty ?? true) {
            throw NSError(
                domain: "RemoteExtensionInstaller",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "The extension is missing its checksum and was not installed.")]
            )
        }
        guard let normalized, !normalized.isEmpty else { return nil }
        return normalized
    }

    nonisolated static func verifyChecksum(fileAt url: URL, expectedSHA256: String?) throws {
        guard let expected = try expectedChecksum(expectedSHA256, requireChecksum: false) else { return }
        let actual = try sha256Hex(fileAt: url)
        guard actual == expected else {
            throw NSError(
                domain: "RemoteExtensionInstaller",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "The downloaded extension failed checksum verification and was not installed.")]
            )
        }
    }

    nonisolated static func verifyChecksumInBackground(
        fileAt url: URL,
        expectedSHA256: String?,
        requireChecksum: Bool
    ) async throws {
        let expected = try expectedChecksum(expectedSHA256, requireChecksum: requireChecksum)
        guard let expected else { return }
        let actual = try await Task.detached(priority: .utility) {
            try sha256Hex(fileAt: url)
        }.value
        guard actual == expected else {
            throw NSError(
                domain: "RemoteExtensionInstaller",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "The downloaded extension failed checksum verification and was not installed.")]
            )
        }
    }

    nonisolated static func isAllowedSource(_ url: URL) -> Bool {
        guard isHTTPS(url), let host = url.host?.lowercased() else { return false }
        if storeDownloadHosts.contains(host) { return true }
        return isOfficialGitHubReleaseURL(url)
    }

    /// Redirects may land on the store hosts or, only when the original source was the official
    /// GitHub release path, GitHub's asset CDNs.
    nonisolated static func isAllowedRedirect(_ url: URL, allowsGitHubAssets: Bool) -> Bool {
        guard isHTTPS(url), let host = url.host?.lowercased() else { return false }
        if host == githubReleaseHost {
            return isOfficialGitHubReleaseURL(url)
        }
        if storeDownloadHosts.contains(host) { return true }
        return allowsGitHubAssets && githubAssetHosts.contains(host)
    }

    /// Rejects dot segments after repeated percent-decoding, so `..`, `%2e%2e`, and double-encoded
    /// variants cannot escape the official release path before the server normalizes them.
    nonisolated static func isOfficialGitHubReleaseURL(_ url: URL) -> Bool {
        guard url.host?.lowercased() == githubReleaseHost else { return false }

        var decodedPath = url.path
        for _ in 0..<3 {
            guard let next = decodedPath.removingPercentEncoding, next != decodedPath else { break }
            decodedPath = next
        }

        let segments = decodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count >= officialGitHubReleaseSegments.count,
              Array(segments.prefix(officialGitHubReleaseSegments.count)) == officialGitHubReleaseSegments else {
            return false
        }
        return segments.allSatisfy { segment in
            !segment.isEmpty
                && segment != "."
                && segment != ".."
                && !segment.contains("\\")
                && !segment.contains("%")
                && !segment.contains("\0")
        }
    }

    nonisolated private static func isAllowedResponse(_ response: URLResponse, allowsGitHubAssets: Bool) -> Bool {
        guard let url = response.url else { return false }
        return isAllowedRedirect(url, allowsGitHubAssets: allowsGitHubAssets)
    }

    nonisolated private static func isHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        return url.port == nil || url.port == 443
    }
    
}

/// Refuses redirects that leave the HTTPS allowlist.
final class AllowlistRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowsGitHubAssets: OSAllocatedUnfairLock<Bool>

    var currentAllowsGitHubAssets: Bool {
        allowsGitHubAssets.withLock { $0 }
    }

    init(allowsGitHubAssets: Bool) {
        self.allowsGitHubAssets = OSAllocatedUnfairLock(initialState: allowsGitHubAssets)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url else {
            completionHandler(nil)
            return
        }
        let allowed = allowsGitHubAssets.withLock { canFollowAssets in
            guard RemoteExtensionInstaller.isAllowedRedirect(url, allowsGitHubAssets: canFollowAssets) else {
                return false
            }
            if RemoteExtensionInstaller.isOfficialGitHubReleaseURL(url) {
                canFollowAssets = true
            }
            return true
        }
        completionHandler(allowed ? request : nil)
    }
}
