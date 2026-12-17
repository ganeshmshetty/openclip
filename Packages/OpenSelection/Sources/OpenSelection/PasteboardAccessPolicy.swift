// PasteboardAccessPolicy.swift
// OpenSelection
//
// Read consent for `NSPasteboard.general`. The system reports it as an access behavior on
// macOS 15.4+; older systems have no per-process setting, so reads keep their old behavior.
import AppKit
import Foundation

public struct PasteboardAccessPolicy: Sendable {
    public enum Status: Equatable, Sendable {
        case unknown
        case unconfigured
        case allowed
        case asks
        case denied
    }

    public typealias Reader = @Sendable () -> Status

    private let read: Reader

    public init(read: Reader? = nil) {
        self.read = read ?? Self.systemStatus
    }

    public var status: Status { read() }

    /// Only an explicit always-deny blocks the read. Ask/default/unknown keep the existing path.
    public var deniesReads: Bool { status == .denied }

    /// True on macOS 15.4+ when the user has not yet chosen an access behavior for this app.
    public var isUnconfigured: Bool { status == .unconfigured }

    private static func systemStatus() -> Status {
        guard #available(macOS 15.4, *) else { return .unknown }
        switch NSPasteboard.general.accessBehavior {
        case .alwaysDeny: return .denied
        case .alwaysAllow: return .allowed
        case .ask: return .asks
        case .default: return .unconfigured
        @unknown default: return .unknown
        }
    }
}
