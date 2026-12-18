// PublicTypes.swift
// OpenSelection
//
// Core public value types, options, permissions, and errors exposed by the OpenSelection SDK.
public import CoreGraphics
public import Foundation
public import OpenSelectionCore
internal import ApplicationServices

public struct SelectionEvent: Sendable {
    public let outcome: CaptureOutcome
    public let gesture: Gesture
    public let anchor: CGPoint
    public let origin: CGPoint?
    public let app: TargetApp

    public init(
        outcome: CaptureOutcome,
        gesture: Gesture,
        anchor: CGPoint,
        origin: CGPoint? = nil,
        app: TargetApp
    ) {
        self.outcome = outcome
        self.gesture = gesture
        self.anchor = anchor
        self.origin = origin
        self.app = app
    }
}

public struct ReplaceOptions: Sendable, Equatable {
    public var matchStyle: Bool
    public var restorePasteboard: Bool
    public var restoreDelay: TimeInterval?

    public init(
        matchStyle: Bool = false,
        restorePasteboard: Bool = true,
        restoreDelay: TimeInterval? = nil
    ) {
        self.matchStyle = matchStyle
        self.restorePasteboard = restorePasteboard
        self.restoreDelay = restoreDelay
    }

    public static let `default` = ReplaceOptions()
}

public enum PasteboardPriority: Int, Comparable, Sendable {
    case backgroundCapture = 0
    case userAction = 1

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct Target: Sendable, Equatable {
    public let isEditable: Bool?
    public let canPaste: Bool?
    public let url: URL?

    public init(isEditable: Bool? = nil, canPaste: Bool? = nil, url: URL? = nil) {
        self.isEditable = isEditable
        self.canPaste = canPaste
        self.url = url
    }
}

public enum PasteboardAccess: String, Sendable, Equatable {
    case allowed, ask, denied, unknown
}

public struct Permissions: Sendable, Equatable {
    public let accessibility: Bool
    public let pasteboard: PasteboardAccess

    public init(accessibility: Bool, pasteboard: PasteboardAccess) {
        self.accessibility = accessibility
        self.pasteboard = pasteboard
    }

    public static var current: Permissions {
        let accessStatus: PasteboardAccess
        switch PasteboardAccessPolicy().status {
        case .allowed:
            accessStatus = .allowed
        case .asks, .unconfigured:
            accessStatus = .ask
        case .denied:
            accessStatus = .denied
        case .unknown:
            accessStatus = .unknown
        }
        return Permissions(
            accessibility: AXIsProcessTrusted(),
            pasteboard: accessStatus
        )
    }

    public static func changes(interval: Duration = .milliseconds(500)) -> AsyncStream<Permissions> {
        AsyncStream { continuation in
            let task = Task {
                var last = Self.current
                continuation.yield(last)
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: interval)
                    } catch {
                        break
                    }
                    guard !Task.isCancelled else { break }
                    let next = Self.current
                    if next != last {
                        last = next
                        continuation.yield(next)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

public enum OpenSelectionError: Error, Sendable, Equatable {
    case targetUnavailable
    case copyBlocked
    case commandUnavailable
    case timedOut
    case pasteboardDenied
    case cancelled
}
