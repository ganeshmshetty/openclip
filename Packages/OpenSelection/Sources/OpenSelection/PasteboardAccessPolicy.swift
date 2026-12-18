// PasteboardAccessPolicy.swift
// OpenSelection
//
// Read consent for `NSPasteboard.general`. The system reports it as an access behavior on
// macOS 15.4+; older systems have no per-process setting, so reads keep their old behavior.
internal import AppKit
internal import Foundation

internal struct PasteboardAccessPolicy: Sendable {
    enum Status: Equatable, Sendable {
        case unknown
        case unconfigured
        case allowed
        case asks
        case denied
    }

    typealias Reader = @Sendable () -> Status

    private let read: Reader

    init(read: Reader? = nil) {
        self.read = read ?? Self.systemStatus
    }

    var status: Status { read() }

    /// Only an explicit always-deny blocks the read. Ask/default/unknown keep the existing path.
    var deniesReads: Bool { status == .denied }

    /// True on macOS 15.4+ when the user has not yet chosen an access behavior for this app.
    var isUnconfigured: Bool { status == .unconfigured }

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
