// PermissionRecoveryView.swift
// OpenClip
//
// Compact, polished permission recovery view presented when an existing installation has been updated
// or reinstalled, or when Accessibility permissions have been revoked.
import SwiftUI
import AppKit
import Core
import OpenSelection

@MainActor
public struct PermissionRecoveryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var permissionManager = PermissionManager.shared
    public let isUpdate: Bool
    public let onComplete: @MainActor () -> Void
    public let onDismiss: @MainActor () -> Void

    @State private var hasAutoDismissed = false
    @State private var autoDismissTask: Task<Void, Never>?

    public init(
        isUpdate: Bool,
        onComplete: @escaping @MainActor () -> Void,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.isUpdate = isUpdate
        self.onComplete = onComplete
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 12) {
                heroIcon
                    .padding(.bottom, 6)

                Text(isUpdate ? LocalizedStringKey("OpenClip Has Been Updated") : PermissionCopy.requiredTitle)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)

                if hasFullAccess {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(PermissionCopy.grantedTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    .padding(.top, 6)
                    .transition(.opacity.combined(with: .scale))
                } else {
                    stepsView
                        .padding(.top, 8)
                }
            }

            Spacer(minLength: 0)

            HStack {
                Button {
                    onDismiss()
                } label: {
                    Text("Later")
                        .padding(.horizontal, 8)
                }
                .settingsCapsuleButton(prominent: false)

                Spacer()

                if !hasFullAccess {
                    Button {
                        permissionManager.requestAccessibilityPermission()
                    } label: {
                        Text("Open System Settings…")
                            .font(.system(size: 13.5, weight: .semibold))
                            .padding(.horizontal, 8)
                    }
                    .settingsCapsuleButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 30)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .background {
            FrostedWindowBackground()
        }
        .onAppear {
            permissionManager.startMonitoring()
            scheduleAutoDismissIfGranted(permissionManager.accessibilityGrantScope)
        }
        .onDisappear {
            autoDismissTask?.cancel()
            autoDismissTask = nil
            permissionManager.stopMonitoring()
        }
        .onChange(of: permissionManager.accessibilityGrantScope) { _, scope in
            scheduleAutoDismissIfGranted(scope)
        }
    }

    private func scheduleAutoDismissIfGranted(_ scope: Permissions.AccessibilityScope) {
        guard scope == .full, !hasAutoDismissed else { return }
        hasAutoDismissed = true
        autoDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s visual confirmation
            guard !Task.isCancelled else { return }
            onComplete()
        }
    }

    @ViewBuilder
    private var stepsView: some View {
        let isScoped = permissionManager.isAccessibilityScopedOnly
        let items = isScoped ? PermissionCopy.scopedAccessStepItems : PermissionCopy.grantStepItems
        if items.count == 1, let only = items.first {
            Text(only)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 9) {
                        Text("\(index + 1)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isScoped ? Color.orange : Color.secondary)
                            .frame(width: 18, height: 18)
                            .background(
                                Circle()
                                    .fill(isScoped ? Color.orange.opacity(0.16) : Color.primary.opacity(0.08))
                            )
                        Text(item)
                            .font(.system(size: 12.5))
                            .foregroundStyle(isScoped && index == 0 ? Color.orange : Color.secondary)
                    }
                }
            }
        }
    }

    private var hasFullAccess: Bool {
        permissionManager.accessibilityGrantScope == .full
    }

    private var heroIcon: some View {
        let isDark = colorScheme == .dark
        let symbolName = hasFullAccess
            ? "checkmark.shield.fill"
            : (permissionManager.isAccessibilityScopedOnly
               ? "exclamationmark.triangle.fill"
               : (isUpdate ? "arrow.triangle.2.circlepath.circle.fill" : "hand.raised.fill"))
        let baseColor: Color = hasFullAccess ? .green : (permissionManager.isAccessibilityScopedOnly ? .orange : .accentColor)

        return Image(systemName: symbolName)
            .renderingMode(.template)
            .symbolRenderingMode(.monochrome)
            .resizable()
            .scaledToFit()
            .frame(width: 42, height: 42)
            .foregroundStyle(
                hasFullAccess || permissionManager.isAccessibilityScopedOnly
                    ? LinearGradient(colors: [baseColor.opacity(0.9), baseColor], startPoint: .top, endPoint: .bottom)
                    : LinearGradient(
                        colors: [
                            Color(red: 0.34, green: 0.69, blue: 1.0),
                            Color(red: 0.05, green: 0.45, blue: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
            )
            .shadow(color: baseColor.opacity(isDark ? 0.22 : 0.12), radius: 8, y: 2)
            .background {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                baseColor.opacity(isDark ? 0.11 : 0.06),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 4,
                            endRadius: 38
                        )
                    )
                    .frame(width: 72, height: 72)
                    .blur(radius: 10)
                    .allowsHitTesting(false)
            }
    }
}
