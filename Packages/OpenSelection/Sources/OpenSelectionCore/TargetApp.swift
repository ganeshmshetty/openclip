// TargetApp.swift
// OpenSelectionCore
//
// Pure value identity of a target macOS application without AppKit references.
public import Foundation

public struct TargetApp: Sendable, Equatable, Hashable, Codable {
    public let bundleID: String?
    public let name: String?
    public let pid: pid_t?
    public let executablePath: String?

    public init(
        bundleID: String? = nil,
        name: String? = nil,
        pid: pid_t? = nil,
        executablePath: String? = nil
    ) {
        self.bundleID = bundleID
        self.name = name
        self.pid = pid
        self.executablePath = executablePath
    }

    /// The executable's file name (authoritative for bundle-less processes), falling back to `name`.
    public var processName: String? {
        if let executablePath, !executablePath.isEmpty {
            let component = URL(fileURLWithPath: executablePath).lastPathComponent
            if !component.isEmpty { return component }
        }
        return name
    }

    /// Whether both targets refer to the same app via bundle ID or, for bundle-less processes, executable path.
    public func isSameApp(as other: TargetApp) -> Bool {
        if let bundleID, !bundleID.isEmpty {
            return bundleID == other.bundleID
        }
        if let executablePath, !executablePath.isEmpty {
            return executablePath == other.executablePath
        }
        return false
    }
}
