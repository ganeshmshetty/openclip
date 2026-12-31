// SettingsFooterBar.swift
// OpenClip
//
// Shared Cancel / Primary footer bar for Settings editor pages, with an optional leading slot.
import SwiftUI

struct SettingsFooterBar<Leading: View>: View {
    let cancelTitle: LocalizedStringKey
    let primaryTitle: LocalizedStringKey
    var primaryDisabled: Bool = false
    let onCancel: () -> Void
    let onPrimary: () -> Void
    @ViewBuilder let leading: () -> Leading

    init(
        cancelTitle: LocalizedStringKey = "Cancel",
        primaryTitle: LocalizedStringKey,
        primaryDisabled: Bool = false,
        onCancel: @escaping () -> Void,
        onPrimary: @escaping () -> Void,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.cancelTitle = cancelTitle
        self.primaryTitle = primaryTitle
        self.primaryDisabled = primaryDisabled
        self.onCancel = onCancel
        self.onPrimary = onPrimary
        self.leading = leading
    }

    var body: some View {
        HStack(spacing: 12) {
            leading()
            Spacer()
            Button(cancelTitle, action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button(primaryTitle, action: onPrimary)
                .buttonStyle(.borderedProminent)
                .disabled(primaryDisabled)
                .keyboardShortcut(.defaultAction)
        }
    }
}

extension SettingsFooterBar where Leading == EmptyView {
    init(
        cancelTitle: LocalizedStringKey = "Cancel",
        primaryTitle: LocalizedStringKey,
        primaryDisabled: Bool = false,
        onCancel: @escaping () -> Void,
        onPrimary: @escaping () -> Void
    ) {
        self.init(
            cancelTitle: cancelTitle,
            primaryTitle: primaryTitle,
            primaryDisabled: primaryDisabled,
            onCancel: onCancel,
            onPrimary: onPrimary,
            leading: { EmptyView() }
        )
    }
}
