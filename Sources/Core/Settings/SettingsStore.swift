// SettingsStore.swift
// OpenClip
//
// Defines the central SettingsStore protocol and DefaultSettingsStore adapter for typed application configuration management through the Settings Door.
import Foundation
import Combine

public protocol SettingsStore: AnyObject, Sendable {
    func get<T>(_ key: SettingKey<T>) -> T
    func set<T>(_ key: SettingKey<T>, value: T)
    func publisher<T>(for key: SettingKey<T>) -> AnyPublisher<T, Never>
    /// Change-tracking info, or `nil` if never written through this store.
    func metadata<T>(for key: SettingKey<T>) -> SettingMetadata?
    /// Raw stored value, bypassing typed decoding. Escape hatch for third-party-owned keys only;
    /// prefer typed `get`/`set`.
    func rawObject(forKey name: String) -> Any?
    /// Writes a raw value, or removes the key when `nil`.
    func setRawObject(_ value: Any?, forKey name: String)
}

public final class DefaultSettingsStore: SettingsStore, @unchecked Sendable {
    private enum CachedNil: Sendable {
        case sentinel
    }
    private static let cachedNil = CachedNil.sentinel

    public static let shared = DefaultSettingsStore(backend: UserDefaultsBackend())
    private let backend: SettingsBackend
    // PassthroughSubject is not thread-safe, so sends are serialized under a recursive `lock`
    // (subscribers may call `set` during dispatch). The backend is thread-safe and stays unlocked.
    private let lock = NSRecursiveLock()
    private let subject = PassthroughSubject<String, Never>()
    private var valueCache: [String: Any] = [:]
    private var cachedMetadata: [String: SettingMetadata]?
    private let jsonDecoder = JSONDecoder()
    private let jsonEncoder = JSONEncoder()
    private var writeDepth = 0
    private var defaultsObserver: NSObjectProtocol?

    public init(backend: SettingsBackend) {
        self.backend = backend
        if let backend = backend as? UserDefaultsBackend {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: backend.userDefaults,
                queue: nil
            ) { [weak self] _ in
                self?.invalidateAfterExternalDefaultsChange()
            }
        }
    }

    public convenience init(userDefaults: UserDefaults = .standard) {
        self.init(backend: UserDefaultsBackend(userDefaults: userDefaults))
    }

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    public func get<T>(_ key: SettingKey<T>) -> T {
        lock.lock()
        defer { lock.unlock() }

        if let cached = valueCache[key.name] {
            if cached is CachedNil {
                return key.defaultValue
            }
            if T.self == Data?.self, let data = cached as? Data, let typed = data as? T {
                return typed
            }
            if let value = cached as? T {
                return value
            }
            return key.defaultValue
        }

        // Conditional casts with defaultValue fallback: stored prefs may be corrupt; never crash.
        let value: T
        if T.self == Set<String>.self {
            if let array = backend.stringArray(forKey: key.name), let typed = Set(array) as? T {
                value = typed
                valueCache[key.name] = typed
            } else {
                value = key.defaultValue
                valueCache[key.name] = Self.cachedNil
            }
        } else if T.self == Data?.self {
            if let data = backend.data(forKey: key.name), let typed = data as? T {
                value = typed
                valueCache[key.name] = data
            } else {
                value = key.defaultValue
                valueCache[key.name] = Self.cachedNil
            }
        } else {
            if let raw = backend.object(forKey: key.name), let typed = raw as? T {
                value = typed
                valueCache[key.name] = typed
            } else {
                value = key.defaultValue
                valueCache[key.name] = Self.cachedNil
            }
        }
        return value
    }

    public func set<T>(_ key: SettingKey<T>, value: T) {
        lock.lock()
        defer { lock.unlock() }
        writeDepth += 1
        defer { writeDepth -= 1 }

        if T.self == Data?.self {
            if let data = value as? Data {
                backend.set(data, forKey: key.name)
                valueCache[key.name] = data
            } else {
                backend.set(nil, forKey: key.name)
                valueCache[key.name] = Self.cachedNil
            }
        } else {
            if let setVal = value as? Set<String> {
                backend.set(Array(setVal), forKey: key.name)
            } else {
                backend.set(value, forKey: key.name)
            }
            valueCache[key.name] = value
        }

        var metadata = loadMetadataLocked()
        metadata[key.name] = SettingMetadata(version: key.schemaVersion, lastModified: Date())
        cachedMetadata = metadata
        saveMetadataLocked(metadata)
        subject.send(key.name)
    }

    public func metadata<T>(for key: SettingKey<T>) -> SettingMetadata? {
        lock.lock()
        defer { lock.unlock() }
        return loadMetadataLocked()[key.name]
    }

    public func rawObject(forKey name: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return backend.object(forKey: name)
    }

    public func setRawObject(_ value: Any?, forKey name: String) {
        lock.lock()
        defer { lock.unlock() }
        writeDepth += 1
        defer { writeDepth -= 1 }
        backend.set(value, forKey: name)
        valueCache.removeValue(forKey: name)
        if name == SettingMetadata.storageKey {
            cachedMetadata = nil
        }
    }

    public func invalidateCache() {
        lock.lock()
        defer { lock.unlock() }
        valueCache.removeAll(keepingCapacity: true)
        cachedMetadata = nil
    }

    private func invalidateAfterExternalDefaultsChange() {
        lock.lock()
        defer { lock.unlock() }
        guard writeDepth == 0 else { return }
        valueCache.removeAll(keepingCapacity: true)
        cachedMetadata = nil
    }

    private func loadMetadataLocked() -> [String: SettingMetadata] {
        if let cachedMetadata {
            return cachedMetadata
        }
        let metadata: [String: SettingMetadata]
        if let data = backend.data(forKey: SettingMetadata.storageKey),
           let decoded = try? jsonDecoder.decode([String: SettingMetadata].self, from: data) {
            metadata = decoded
        } else {
            metadata = [:]
        }
        cachedMetadata = metadata
        return metadata
    }

    private func saveMetadataLocked(_ metadata: [String: SettingMetadata]) {
        guard let data = try? jsonEncoder.encode(metadata) else { return }
        backend.set(data, forKey: SettingMetadata.storageKey)
        cachedMetadata = metadata
    }

    public func publisher<T>(for key: SettingKey<T>) -> AnyPublisher<T, Never> {
        subject
            .filter { $0 == key.name }
            .map { [weak self] _ in self?.get(key) ?? key.defaultValue }
            .eraseToAnyPublisher()
    }
}
