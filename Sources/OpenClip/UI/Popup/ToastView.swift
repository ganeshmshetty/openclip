// ToastView.swift
// OpenClip
//
// The one-line floating toast rendered by ToastPanelController: `[spinner | icon] message`,
// capped to a single line and themed through PopupThemeModel so it matches the bar.
import SwiftUI
import Core

struct ToastView: View {
    let feedback: StatusFeedback
    var onCancel: (() -> Void)? = nil
    var onCopy: (() -> Void)? = nil
    var reservedWidth: CGFloat? = nil
    /// Pointer enter/leave; the controller holds the toast while hovered.
    var onHover: ((Bool) -> Void)? = nil

    @State private var isHovered = false

    @Setting(SettingKey.popupTheme) private var selectedTheme
    @Setting(SettingKey.popupThemeColor) private var themeColor
    @Setting(SettingKey.popupScale) private var popupScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(feedback: StatusFeedback, onCancel: (() -> Void)? = nil,
         onCopy: (() -> Void)? = nil,
         reservedWidth: CGFloat? = nil, onHover: ((Bool) -> Void)? = nil,
         settingsStore: SettingsStore = DefaultSettingsStore.shared) {
        self.feedback = feedback
        self.onCancel = onCancel
        self.onCopy = onCopy
        self.reservedWidth = reservedWidth
        self.onHover = onHover
        _selectedTheme = Setting(SettingKey.popupTheme, store: settingsStore)
        _themeColor = Setting(SettingKey.popupThemeColor, store: settingsStore)
        _popupScale = Setting(SettingKey.popupScale, store: settingsStore)
    }

    /// Same popup scale factor `PopupView` applies to the bar.
    private var scale: CGFloat { PopupMetrics.scaleMultiplier(for: popupScale) }

    private var cornerRadius: CGFloat { PopupMetrics.toastCornerRadius * scale }

    private var effectiveTheme: String {
        PopupThemeModel.effectiveTheme(
            storedTheme: selectedTheme,
            appearance: themeColor,
            systemIsDark: colorScheme == .dark
        )
    }

    private var effectiveColorScheme: ColorScheme {
        PopupThemeModel.effectiveScheme(appearance: themeColor, systemIsDark: colorScheme == .dark)
    }

    private var textColor: Color {
        switch feedback.style {
        case .error:
            return Color.red
        case .success, .info:
            return PopupThemeModel.restForeground(for: effectiveTheme)
        }
    }

    /// Flattens newlines and truncates with an ellipsis past `limit`.
    static func formatMessage(_ message: String, limit: Int = PopupMetrics.toastMaxCharacterLength) -> String {
        let singleLine = message
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard singleLine.count > limit else { return singleLine }
        guard limit > 1 else { return String(singleLine.prefix(limit)) }
        return String(singleLine.prefix(limit - 1)) + "…"
    }

    var body: some View {
        let isInteractive = feedback.isLoading && onCancel != nil
        let isCopyable = !isInteractive && onCopy != nil
        let formattedMessage = Self.formatMessage(feedback.message)
        let isCancelHovered = isInteractive && isHovered
        let isCopyHovered = isCopyable && isHovered
        let displayedMessage = isCancelHovered ? String(localized: "Cancel Task") : formattedMessage
        let activeForeground = textColor

        let content = HStack(spacing: 6 * scale) {
            if isCancelHovered {
                Image(systemName: "xmark")
                    .font(.system(size: 10 * scale, weight: .medium))
                    .frame(width: 16 * scale, height: 16 * scale)
            } else if feedback.isLoading {
                ToastLoadingIndicator(color: activeForeground, scale: scale, reduceMotion: reduceMotion)
            } else if let symbol = feedback.symbolName {
                Image(systemName: symbol)
                    .font(.system(size: 10 * scale, weight: .medium))
                    .foregroundColor(feedback.style == .error ? Color.red : (feedback.style == .success ? Color.accentColor : activeForeground))
            }
            Text(displayedMessage)
                .font(.system(size: 11 * scale, weight: .regular))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundColor(activeForeground)
        .padding(.horizontal, 11 * scale)
        .padding(.vertical, 5 * scale)
        .frame(minWidth: reservedWidth, alignment: isCancelHovered ? .center : .leading)
        .background {
            RoundedRectangle(cornerRadius: max(0, cornerRadius - 2 * scale), style: .continuous)
                .fill(effectiveColorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                .padding(2 * scale)
                .opacity((isCancelHovered || isCopyHovered) ? 1 : 0)
                .allowsHitTesting(false)
        }

        content
            .popupCardChrome(
                cornerRadius: cornerRadius,
                effectiveTheme: effectiveTheme,
                colorScheme: effectiveColorScheme,
                compactShadow: true
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
            onHover?(hovering)
        }
        .onTapGesture {
            if isInteractive {
                onCancel?()
            } else if isCopyable {
                onCopy?()
            }
        }
        .accessibilityAddTraits(isInteractive || isCopyable ? .isButton : [])
        .accessibilityHint(isCopyable ? String(localized: "Click to copy") : "")
        .onChange(of: feedback) { _, _ in
            isHovered = false
        }
        .environment(\.colorScheme, effectiveColorScheme)
    }
}

struct ToastLoadingIndicator: View {
    let color: Color
    let scale: CGFloat
    let reduceMotion: Bool

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: "hourglass")
                    .font(.system(size: 10 * scale, weight: .medium))
                    .foregroundStyle(color)
                    .transition(.identity)
            } else {
                PopupSpinnerView(size: 16 * scale, color: color, lineWidth: 1.5 * scale)
                    .transition(.identity)
            }
        }
        .frame(width: 16 * scale, height: 16 * scale)
        .accessibilityHidden(true)
    }
}

