// PopupSpinnerView.swift
// OpenClip
//
// Custom radial spinner: AppKit-backed `ProgressView` ignores foreground color and tint on macOS.
import SwiftUI

struct PopupSpinnerView: View {
    var size: CGFloat = 16
    var color: Color = .primary
    var lineWidth: CGFloat = 1.5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSpinning = false

    var body: some View {
        let spokeLength = size * (3.5 / 16.0)
        let spokeOffset = size * (5.25 / 16.0)
        let cornerRadius = lineWidth / 2
        let shouldSpin = isSpinning && !reduceMotion

        ZStack {
            ForEach(0..<8, id: \.self) { i in
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(color)
                    .opacity(0.20 + 0.80 * (Double(i) / 7.0))
                    .frame(width: lineWidth, height: spokeLength)
                    .offset(y: -spokeOffset)
                    .rotationEffect(.degrees(Double(i) * 45))
            }
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(shouldSpin ? 360 : 0))
        .animation(shouldSpin ? .linear(duration: 0.8).repeatForever(autoreverses: false) : nil, value: shouldSpin)
        .onAppear {
            isSpinning = !reduceMotion
        }
        .onChange(of: reduceMotion) { _, reduced in
            isSpinning = !reduced
        }
        .onDisappear {
            isSpinning = false
        }
    }
}
