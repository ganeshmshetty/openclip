// CocoaWindowFrameIndex.swift
// OpenSelection
//
// Precomputed window geometry used to keep AX probes away from host overlay surfaces.
import CoreGraphics

/// Frames and points are in Cocoa screen coordinates: origin at the bottom-left of the primary
/// display, y increasing upward, the convention `NSWindow.frame` and `NSEvent.mouseLocation` use.
public struct CocoaWindowFrameIndex: Sendable {
    public let cocoaFrames: [CGRect]

    public init(cocoaFrames: [CGRect]) {
        self.cocoaFrames = cocoaFrames.filter { !$0.isEmpty }
    }

    public func contains(cocoaPoint point: CGPoint) -> Bool {
        cocoaFrames.contains { $0.contains(point) }
    }
}
