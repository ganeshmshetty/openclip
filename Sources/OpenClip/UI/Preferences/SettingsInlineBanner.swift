// SettingsInlineBanner.swift
// OpenClip
//
// Severity-based inline banner for forms and editor pages (info, warning, error).
import SwiftUI

struct SettingsInlineBanner: View {
    enum Severity {
        case info
        case warning
        case error

        var defaultSystemImage: String {
            switch self {
            case .info: return "info.circle.fill"
            case .warning, .error: return "exclamationmark.triangle.fill"
            }
        }

        var iconColor: Color {
            switch self {
            case .info: return .secondary
            case .warning: return .orange
            case .error: return .red
            }
        }

        var backgroundColor: Color {
            switch self {
            case .info: return Color.primary.opacity(0.04)
            case .warning: return Color.orange.opacity(0.12)
            case .error: return Color.red.opacity(0.12)
            }
        }

        var textColor: Color {
            switch self {
            case .info: return .secondary
            case .warning, .error: return .primary
            }
        }

        var font: Font {
            switch self {
            case .info: return .caption
            case .warning, .error: return .callout
            }
        }
    }

    let message: String
    let severity: Severity
    var systemImage: String? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: severity == .info ? 10 : 8) {
            Image(systemName: systemImage ?? severity.defaultSystemImage)
                .foregroundStyle(severity.iconColor)
                .font(.system(size: 13))
                .padding(.top, severity == .info ? 1 : 0)

            Text(message)
                .font(severity.font)
                .foregroundStyle(severity.textColor)

            Spacer(minLength: 0)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Dismiss"))
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(severity.backgroundColor)
        )
    }
}
