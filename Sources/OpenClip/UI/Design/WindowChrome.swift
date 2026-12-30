// WindowChrome.swift
// OpenClip
//
// Shared capsule button styles for utility windows (Onboarding, Permission Recovery).

import SwiftUI

struct CapsulePrimaryButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, compact ? 14 : 22)
            .padding(.vertical, compact ? 4.5 : 5.5)
            .frame(minHeight: compact ? 26 : nil)
            .contentShape(Capsule())

        Group {
            if #available(macOS 26.0, *) {
                label
                    .glassEffect(.regular.tint(Color.accentColor).interactive(), in: .capsule)
            } else {
                label
                    .background(Capsule().fill(Color.accentColor))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))
            }
        }
        .opacity(configuration.isPressed ? 0.88 : 1.0)
        .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct CapsuleSecondaryButtonStyle: ButtonStyle {
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: compact ? .semibold : .medium))
            .foregroundColor(.primary.opacity(0.85))
            .padding(.horizontal, compact ? 14 : 18)
            .padding(.vertical, compact ? 4.5 : 7)
            .frame(minHeight: compact ? 26 : nil)
            .settingsGlassCapsule()
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension View {
    @ViewBuilder
    func settingsCapsuleButton(prominent: Bool, compact: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(compact ? .regular : .large)
            } else {
                self
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(compact ? .regular : .large)
            }
        } else {
            if prominent {
                self.buttonStyle(CapsulePrimaryButtonStyle(compact: compact))
            } else {
                self.buttonStyle(CapsuleSecondaryButtonStyle(compact: compact))
            }
        }
    }
}
