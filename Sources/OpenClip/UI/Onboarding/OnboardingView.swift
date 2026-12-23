// OnboardingView.swift
// OpenClip
//
// Native macOS onboarding flow following System Settings conventions: solid window background,
// hierarchical SF Symbols, flat system inset cards, no web drop-shadows.
import SwiftUI
import AppKit
import Core

public enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome = 0
    case permission = 1
    case extensions = 2

    public var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: return "Welcome"
        case .permission: return "Access"
        case .extensions: return "Extensions"
        }
    }
}

// MARK: - Tactile Button Styles

public struct MacPrimaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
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

public struct MacSecondaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(.primary.opacity(0.85))
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
            .settingsGlassCapsule()
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

extension View {
    @ViewBuilder
    func macCapsulePrimaryButton(controlSize: ControlSize = .large) -> some View {
        if #available(macOS 26.0, *) {
            self
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(controlSize)
        } else {
            self.buttonStyle(MacPrimaryButtonStyle())
        }
    }

    @ViewBuilder
    func macCapsuleSecondaryButton(controlSize: ControlSize = .large) -> some View {
        if #available(macOS 26.0, *) {
            self
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(controlSize)
        } else {
            self.buttonStyle(MacSecondaryButtonStyle())
        }
    }
}

// MARK: - Onboarding View

@MainActor
public struct OnboardingView: View {
    @ObservedObject private var permissionManager = PermissionManager.shared
    public var onComplete: @MainActor () -> Void

    @State private var step: OnboardingStep = .welcome
    @State private var slideEdge: Edge = .trailing
    @State private var isSkipHovered = false
    @State private var didRequestScreenRecording = false

    public init(onComplete: @escaping @MainActor () -> Void) {
        self.onComplete = onComplete
    }

    public var body: some View {
        VStack(spacing: 0) {
            // ── Top Header ─────────────────────────────────────────────
            if step != .permission {
                topBar
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                    .padding(.bottom, 4)
            } else {
                Spacer()
                    .frame(height: 18)
            }

            // ── Center Content Area ────────────────────────────────────
            VStack {
                Spacer(minLength: 0)

                Group {
                    switch step {
                    case .welcome: welcomeStep
                    case .permission: permissionStep
                    case .extensions: extensionsStep
                    }
                }
                .transition(.push(from: slideEdge))

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)

            // ── Bottom Navigation Bar ──────────────────────────────────
            bottomBar
                .padding(.horizontal, 28)
                .padding(.bottom, 18)
                .padding(.top, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Same translucent surface as the Settings window.
            ZStack {
                VisualEffectView(material: .sidebar, blendingMode: .behindWindow, state: .active)
                SettingsDesignTokens.windowScrim
            }
            .ignoresSafeArea()
        }
        .onAppear { permissionManager.startMonitoring() }
        .onDisappear { permissionManager.stopMonitoring() }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Spacer()

            if step != .permission {
                if #available(macOS 26.0, *) {
                    Button("Skip") {
                        completeOnboarding()
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                } else {
                    Button {
                        completeOnboarding()
                    } label: {
                        Text("Skip")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(isSkipHovered ? .primary : .primary.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4.5)
                            .settingsGlassCapsule()
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .onHover { isSkipHovered = $0 }
                }
            }
        }
        .frame(minHeight: 24)
    }

    // MARK: - Bottom Navigation Bar

    private var bottomBar: some View {
        HStack {
            if step != .welcome {
                Button {
                    slideEdge = .leading
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        step = OnboardingStep(rawValue: step.rawValue - 1) ?? .welcome
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("Back")
                    }
                }
                .macCapsuleSecondaryButton()
            }

            Spacer()

            Button {
                if step == .extensions {
                    completeOnboarding()
                } else {
                    slideEdge = .trailing
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        step = OnboardingStep(rawValue: step.rawValue + 1) ?? .extensions
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(continueTitle)
                    Image(systemName: "return")
                        .font(.system(size: 9.5, weight: .bold))
                }
            }
            .macCapsulePrimaryButton()
            .keyboardShortcut(.defaultAction)
        }
    }

    private var continueTitle: String {
        switch step {
        case .extensions: return String(localized: "Get Started")
        case .permission where !permissionManager.isAccessibilityGranted: return String(localized: "Continue without access")
        default: return String(localized: "Continue")
        }
    }

    private func completeOnboarding() {
        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let currentBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        DefaultSettingsStore.shared.set(.lastRunVersion, value: currentVersion)
        DefaultSettingsStore.shared.set(.lastRunBuild, value: currentBuild)
        DefaultSettingsStore.shared.set(.hasCompletedOnboarding, value: true)
        let completedAt = Date().timeIntervalSince1970
        DefaultSettingsStore.shared.set(.onboardingCompletedAt, value: completedAt)
        onComplete()
    }

    /// The shared page header. Every step uses it so the icon, title and subtitle sit at the same
    /// place and size on every page.
    private func stepHero(icon: Image, title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil) -> some View {
        VStack(spacing: 6) {
            icon
                .renderingMode(.template)
                .symbolRenderingMode(.hierarchical)
                .resizable()
                .scaledToFit()
                .frame(width: 42, height: 42)
                .foregroundStyle(Color.accentColor)
                .padding(.bottom, 2)

            Text(title)
                .font(.title2.weight(.bold))

            if let subtitle {
                Text(subtitle)
                    .font(.body)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    // MARK: - Screen 1: Welcome & Value Concept

    private var welcomeStep: some View {
        VStack(spacing: 16) {
            HoverTiltAppIcon()
                .frame(width: 112, height: 112)

            VStack(spacing: 8) {
                Text("Welcome")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundColor(.primary)

                Text("Select text anywhere to get instant actions.")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Screen 2: Permission & Privacy

    private var permissionStep: some View {
        VStack(spacing: 18) {
            stepHero(icon: Image(systemName: "hand.raised.fill"), title: "Two quick permissions", subtitle: "Everything stays on your Mac.")
            VStack(spacing: 10) {
                permissionRow(
                    icon: "hand.raised.fill",
                    title: PermissionCopy.paneName,
                    reason: "Read the text you select",
                    tag: "Required",
                    isGranted: permissionManager.accessibilityGrantScope == .full,
                    isWarning: permissionManager.isAccessibilityScopedOnly,
                    isProminent: true,
                    buttonTitle: permissionManager.isAccessibilityScopedOnly ? "Open Settings" : "Grant"
                ) { permissionManager.requestAccessibilityPermission() }

                if permissionManager.isAccessibilityScopedOnly {
                    Text(PermissionCopy.scopedAccessWarning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !permissionManager.isAccessibilityGranted && PermissionCopy.usesManualAddSteps {
                    Text(PermissionCopy.grantSteps)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                permissionRow(
                    icon: "rectangle.dashed.badge.record",
                    title: "Screen Recording",
                    reason: "Capture text from your screen",
                    tag: "Optional",
                    isGranted: permissionManager.isScreenRecordingGranted,
                    isWarning: false,
                    isProminent: false,
                    buttonTitle: "Allow"
                ) {
                    didRequestScreenRecording = true
                    permissionManager.requestScreenRecordingPermission()
                }

                if didRequestScreenRecording && !permissionManager.isScreenRecordingGranted {
                    Text("Restart OpenClip to finish")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "lock.fill")
                Text("Text stays on your Mac unless you use cloud AI.")
            }
            .font(.system(size: 11.5))
            .foregroundColor(.secondary)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: permissionManager.accessibilityGrantScope)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: permissionManager.isScreenRecordingGranted)
    }

    /// One permission, one row. Both permissions share this layout; `isProminent` only changes how
    /// loudly the action button asks, so the optional one reads as quieter, not as a footnote.
    private func permissionRow(icon: String, title: LocalizedStringKey, reason: LocalizedStringKey,
                               tag: LocalizedStringKey, isGranted: Bool, isWarning: Bool = false,
                               isProminent: Bool, buttonTitle: LocalizedStringKey,
                               action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 18))
                .foregroundStyle(Color.accentColor)
                .frame(width: 36, height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13.5, weight: .semibold))
                    Text(tag)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                Text(reason)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            if isGranted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.green)
            } else {
                HStack(spacing: 6) {
                    if isWarning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.orange)
                            .accessibilityLabel(String(localized: "Limited Access"))
                    }
                    if #available(macOS 26.0, *) {
                        if isProminent {
                            Button(buttonTitle, action: action)
                                .buttonStyle(.glassProminent)
                                .buttonBorderShape(.capsule)
                                .controlSize(.regular)
                        } else {
                            Button(buttonTitle, action: action)
                                .buttonStyle(.glass)
                                .buttonBorderShape(.capsule)
                                .controlSize(.regular)
                        }
                    } else {
                        Button(action: action) {
                            Text(buttonTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.primary)
                                .padding(.horizontal, 14)
                                .frame(height: 26)
                                .settingsGlassCapsule(tint: isProminent ? Color.accentColor : nil)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(SettingsDesignTokens.sectionCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(SettingsDesignTokens.sectionCardBorder, lineWidth: 1)
        )
    }

    // MARK: - Screen 3: Extensions (Curated Defaults)

    private var extensionsStep: some View {
        VStack(spacing: 12) {
            stepHero(icon: Image(systemName: "puzzlepiece.extension.fill"), title: "Essential Extensions")

            RecommendedExtensionsView()
        }
    }
}

private struct HoverTiltAppIcon: View {
    @State private var tiltX: Double = 0
    @State private var tiltY: Double = 0
    @State private var isHovered = false

    var body: some View {
        GeometryReader { geo in
            Image(nsImage: AppIcon.image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .shadow(color: .black.opacity(isHovered ? 0.34 : 0.24), radius: isHovered ? 20 : 14, y: isHovered ? 12 : 8)
                .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
                .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                .scaleEffect(isHovered ? 1.03 : 1.0)
                .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.78), value: tiltX)
                .animation(.interactiveSpring(response: 0.28, dampingFraction: 0.78), value: tiltY)
                .animation(.easeOut(duration: 0.2), value: isHovered)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let nx = ((location.x / max(geo.size.width, 1)) - 0.5) * 2.0
                        let ny = ((location.y / max(geo.size.height, 1)) - 0.5) * 2.0
                        isHovered = true
                        tiltX = -ny * 7.0
                        tiltY = nx * 7.0
                    case .ended:
                        isHovered = false
                        tiltX = 0
                        tiltY = 0
                    }
                }
        }
    }
}
