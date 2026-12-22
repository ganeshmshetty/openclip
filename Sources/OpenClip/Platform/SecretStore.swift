// SecretStore.swift
// OpenClip
//
// File-backed secrets storage (~/.openclip/secrets.json) with POSIX 0600 (owner-only)
// file permissions. Replaces macOS Keychain to avoid code-signing ACL prompts,
// build-signature mismatches, and user authorization dialogs.
import Foundation
import Core
import Security
#if canImport(Darwin)
import Darwin
#endif

public enum SecretStoreLegacyKeychainReadResult: Sendable, Equatable {
    case key(String)
    case missing
    case failed
}

public enum SecretStore {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var fileURL: URL = Constants.secretsFileURL
    private nonisolated(unsafe) static var _cache: [String: String]? = nil
    private static let legacyKeychainMigratedKey = SettingKey<Bool>(
        "openclip.secretStore.legacyKeychainMigrated",
        defaultValue: false
    )
    private nonisolated(unsafe) static var migrationStore: any SettingsStore = DefaultSettingsStore.shared
    private nonisolated(unsafe) static var legacyKeychainReaderOverride: (@Sendable () -> SecretStoreLegacyKeychainReadResult)?
    private nonisolated(unsafe) static var legacyKeychainDeleterOverride: (@Sendable () -> Void)?

    public static func setFileURLForTesting(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        fileURL = url
        _cache = nil
    }

    public static func clearCacheForTesting() {
        lock.lock()
        defer { lock.unlock() }
        _cache = nil
    }

    public static func setMigrationStoreForTesting(_ store: (any SettingsStore)?) {
        lock.lock()
        defer { lock.unlock() }
        migrationStore = store ?? DefaultSettingsStore.shared
    }

    public static func setLegacyKeychainReaderForTesting(_ reader: (@Sendable () -> SecretStoreLegacyKeychainReadResult)?) {
        lock.lock()
        defer { lock.unlock() }
        legacyKeychainReaderOverride = reader
    }

    public static func setLegacyKeychainDeleterForTesting(_ deleter: (@Sendable () -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        legacyKeychainDeleterOverride = deleter
    }

    public static func resetLegacyKeychainMigrationForTesting() {
        lock.lock()
        defer { lock.unlock() }
        migrationStore.set(legacyKeychainMigratedKey, value: false)
    }

    public static func resetForTesting(with initialData: [String: String] = [:]) {
        lock.lock()
        defer { lock.unlock() }
        _cache = initialData
        saveToDiskLocked(initialData)
    }

    public static func get(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let store = loadCacheLocked()
        return store?[account]
    }

    @discardableResult
    public static func set(_ value: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var store = loadCacheLocked() else { return false }
        store[account] = value
        guard saveToDiskLocked(store) else { return false }
        _cache = store
        return true
    }

    @discardableResult
    public static func delete(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var store = loadCacheLocked() else { return false }
        guard store.removeValue(forKey: account) != nil else { return true }
        guard saveToDiskLocked(store) else { return false }
        _cache = store
        return true
    }

    // MARK: - Private Disk Storage

    private static func loadCacheLocked() -> [String: String]? {
        if let cache = _cache {
            return cache
        }

        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                let data = try Data(contentsOf: fileURL)
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: String] else {
                    Log.settings.error("Secrets file at \(fileURL.path) is not a valid JSON dictionary of strings")
                    handleCorruptedSecretsFileLocked()
                    _cache = [:]
                    return [:]
                }
                _cache = json
                return json
            } catch {
                Log.settings.error("Failed to read secrets file at \(fileURL.path): \(error.localizedDescription)")
                handleCorruptedSecretsFileLocked()
                _cache = [:]
                return [:]
            }
        }

        var loaded: [String: String] = [:]
        if !migrationStore.get(legacyKeychainMigratedKey) {
            switch readLegacyKeychainLocked() {
            case .key(let migrated):
                loaded["aiCloudAPIKey"] = migrated
                if saveToDiskLocked(loaded) {
                    migrationStore.set(legacyKeychainMigratedKey, value: true)
                    deleteLegacyKeychainLocked()
                }
            case .missing:
                migrationStore.set(legacyKeychainMigratedKey, value: true)
            case .failed:
                break
            }
        }

        _cache = loaded
        return loaded
    }

    /// Moves an unparseable secrets file aside so the user can keep saving credentials.
    private static func handleCorruptedSecretsFileLocked() {
        let timestamp = Int(Date().timeIntervalSince1970)
        var corruptBackupURL = fileURL.deletingLastPathComponent().appendingPathComponent("\(fileURL.lastPathComponent).corrupt.\(timestamp)")
        if FileManager.default.fileExists(atPath: corruptBackupURL.path) {
            let nano = DispatchTime.now().uptimeNanoseconds
            corruptBackupURL = fileURL.deletingLastPathComponent().appendingPathComponent("\(fileURL.lastPathComponent).corrupt.\(timestamp).\(nano)")
        }

        if rename(fileURL.path, corruptBackupURL.path) == 0 {
            Log.settings.warning("Backed up corrupted secrets file to \(corruptBackupURL.path, privacy: .public)")
        } else {
            let err = errno
            Log.settings.error("Failed to rename corrupted secrets file at \(fileURL.path, privacy: .public) to \(corruptBackupURL.path, privacy: .public): \(String(cString: strerror(err)))")
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    @discardableResult
    private static func saveToDiskLocked(_ data: [String: String]) -> Bool {
        let directory = fileURL.deletingLastPathComponent()
        do {
            if !FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [FileAttributeKey.posixPermissions: 0o700]
                )
            }
        } catch {
            Log.settings.error("Failed to create secrets directory \(directory.path): \(error.localizedDescription)")
            return false
        }

        let tempFileURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
        let tempPath = tempFileURL.path

        defer {
            if FileManager.default.fileExists(atPath: tempPath) {
                unlink(tempPath)
            }
        }

        do {
            let jsonData = try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])

            // Create with mode 0600 up front: chmod afterwards leaves a window where the file is readable.
            let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_TRUNC, S_IRUSR | S_IWUSR)
            guard fd >= 0 else {
                let err = errno
                Log.settings.error("Failed to open staged secrets file at \(tempPath): \(String(cString: strerror(err)))")
                return false
            }

            fchmod(fd, S_IRUSR | S_IWUSR)

            var writeSucceeded = false
            defer {
                close(fd)
                if !writeSucceeded {
                    unlink(tempPath)
                }
            }

            let writeResult = jsonData.withUnsafeBytes { rawBuffer -> Bool in
                guard let baseAddress = rawBuffer.baseAddress else { return true }
                var bytesRemaining = rawBuffer.count
                var currentPtr = baseAddress
                while bytesRemaining > 0 {
                    let bytesWritten = write(fd, currentPtr, bytesRemaining)
                    if bytesWritten < 0 {
                        let err = errno
                        if err == EINTR { continue }
                        Log.settings.error("Failed to write staged secrets data to \(tempPath): \(String(cString: strerror(err)))")
                        return false
                    }
                    bytesRemaining -= bytesWritten
                    currentPtr = currentPtr.advanced(by: bytesWritten)
                }
                return true
            }

            guard writeResult else { return false }

            #if canImport(Darwin)
            if fcntl(fd, F_FULLFSYNC) < 0 {
                _ = fsync(fd)
            }
            #else
            _ = fsync(fd)
            #endif

            writeSucceeded = true

            guard rename(tempPath, fileURL.path) == 0 else {
                let err = errno
                Log.settings.error("Failed to atomically install secrets file at \(fileURL.path): \(String(cString: strerror(err)))")
                return false
            }

            return true
        } catch {
            Log.settings.error("Failed to write secrets to \(fileURL.path): \(error.localizedDescription)")
            return false
        }
    }

    private static func legacyKeychainQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.openclip.app",
            kSecAttrAccount as String: "aiCloudAPIKey"
        ]
    }

    /// Best-effort one-time read of legacy Keychain credential without deleting it.
    private static func readLegacyKeychainLocked() -> SecretStoreLegacyKeychainReadResult {
        if let legacyKeychainReaderOverride {
            return legacyKeychainReaderOverride()
        }
        var query = legacyKeychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let key = String(data: data, encoding: .utf8),
                  !key.isEmpty else { return .failed }
            return .key(key)
        case errSecItemNotFound:
            return .missing
        default:
            return .failed
        }
    }

    /// Deletes legacy Keychain entry only after file persistence has succeeded.
    private static func deleteLegacyKeychainLocked() {
        if let legacyKeychainDeleterOverride {
            legacyKeychainDeleterOverride()
            return
        }
        SecItemDelete(legacyKeychainQuery() as CFDictionary)
    }
}
