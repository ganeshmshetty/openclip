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
            .padding(.horizontal, 22)
            .padding(.vertical, 5.5)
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var permissionManager = PermissionManager.shared
    public var onComplete: @MainActor () -> Void

    @State private var step: OnboardingStep = .welcome
    @State private var slideEdge: Edge = .trailing
    @State private var isSkipHovered = false
    @State private var didRequestScreenRecording = false
    @State private var isCelebrating = false
    @State private var showReadyState = false
    @State private var finishTask: Task<Void, Never>?

    public init(onComplete: @escaping @MainActor () -> Void) {
        self.onComplete = onComplete
    }

    public var body: some View {
        VStack(spacing: 0) {
            // ── Center Content Area ────────────────────────────────────
            if step == .welcome {
                welcomeStep
                    .padding(.horizontal, 28)
                    .padding(.top, 28)
                    .transition(.push(from: slideEdge))
            } else if step == .extensions {
                extensionsStep
                    .padding(.top, 26)
                    .transition(.push(from: slideEdge))

                // ── Bottom Navigation Bar ──────────────────────────────
                bottomBar
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                    .padding(.top, 12)
            } else {
                VStack {
                    Spacer(minLength: 0)

                    permissionStep
                        .transition(.push(from: slideEdge))

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 28)
                .padding(.top, 28)

                // ── Bottom Navigation Bar ──────────────────────────────
                bottomBar
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
                    .padding(.top, 10)
            }
        }
        .opacity(isCelebrating ? 0 : 1)
        .scaleEffect(isCelebrating ? 0.96 : 1)
        .allowsHitTesting(!isCelebrating)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if showReadyState {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 52, weight: .medium))
                        .foregroundStyle(.green)
                        .symbolEffect(.bounce, value: showReadyState)

                    Text("You're ready to go.")
                        .font(.title2.weight(.semibold))
                        .foregroundColor(.primary)
                }
                .transition(.scale(scale: 0.88).combined(with: .opacity))
            }
        }
        .overlay(alignment: .topTrailing) {
            if step == .welcome && !isCelebrating {
                skipButton
                    .padding(.top, 11)
                    .padding(.trailing, 18)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background {
            ZStack {
                VisualEffectView(material: .sidebar, blendingMode: .behindWindow, state: .active)
                Self.onboardingScrim
            }
            .ignoresSafeArea()
        }
        .onAppear { permissionManager.startMonitoring() }
        .onDisappear {
            finishTask?.cancel()
            finishTask = nil
            permissionManager.stopMonitoring()
        }
    }

    // MARK: - Top Bar

    private var skipButton: some View {
        Button {
            completeOnboarding()
        } label: {
            Text("Skip")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isSkipHovered ? Color.primary : Color.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isSkipHovered = $0 }
        .animation(.easeOut(duration: 0.15), value: isSkipHovered)
    }

    private var stepDots: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases) { item in
                let isActive = item == step
                Capsule()
                    .fill(isActive ? Color.primary.opacity(0.85) : Color.primary.opacity(0.2))
                    .frame(width: isActive ? 14 : 6, height: 6)
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: step)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Bottom Navigation Bar

    private var bottomBar: some View {
        HStack {
            Button {
                slideEdge = .leading
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                    step = OnboardingStep(rawValue: step.rawValue - 1) ?? .welcome
                }
            } label: {
                Text("Back")
                    .padding(.horizontal, 8)
            }
            .macCapsuleSecondaryButton()

            Spacer()

            stepDots

            Spacer()

            Button {
                if step == .extensions {
                    celebrateAndComplete()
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
                        .font(.system(size: 10.5, weight: .bold))
                }
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 10)
            }
            .macCapsulePrimaryButton()
            .keyboardShortcut(.defaultAction)
        }
    }

    private static var onboardingScrim: Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(white: 0.0, alpha: 0.36)
            }
            return NSColor(white: 1.0, alpha: 0.28)
        }))
    }

    private var continueTitle: String {
        switch step {
        case .extensions: return String(localized: "Get Started")
        case .permission where !permissionManager.isAccessibilityGranted: return String(localized: "Continue without access")
        default: return String(localized: "Continue")
        }
    }

    private func markOnboardingComplete() {
        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let currentBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        DefaultSettingsStore.shared.set(.lastRunVersion, value: currentVersion)
        DefaultSettingsStore.shared.set(.lastRunBuild, value: currentBuild)
        DefaultSettingsStore.shared.set(.hasCompletedOnboarding, value: true)
        DefaultSettingsStore.shared.set(.onboardingCompletedAt, value: Date().timeIntervalSince1970)
    }

    private func completeOnboarding() {
        markOnboardingComplete()
        onComplete()
    }

    private func celebrateAndComplete() {
        guard !isCelebrating else { return }
        markOnboardingComplete()
        guard !reduceMotion else {
            onComplete()
            return
        }
        withAnimation(.easeOut(duration: 0.25)) {
            isCelebrating = true
        }
        finishTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                showReadyState = true
            }
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled else { return }
            onComplete()
        }
    }

    private func glowingHeroIcon(_ icon: Image, size: CGFloat) -> some View {
        let isDark = colorScheme == .dark
        return icon
            .renderingMode(.template)
            .symbolRenderingMode(.monochrome)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(
                LinearGradient(
                    colors: [
                        Color(red: 0.34, green: 0.69, blue: 1.0),
                        Color(red: 0.05, green: 0.45, blue: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .shadow(color: Color.accentColor.opacity(isDark ? 0.22 : 0.12), radius: 8, y: 2)
            .background {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.accentColor.opacity(isDark ? 0.11 : 0.06),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 4,
                            endRadius: size * 0.9
                        )
                    )
                    .frame(width: size * 1.7, height: size * 1.7)
                    .blur(radius: 10)
                    .allowsHitTesting(false)
            }
    }

    /// The shared page header. Every step uses it so the icon, title and subtitle sit at the same
    /// place and size on every page.
    private func stepHero(icon: Image, title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil) -> some View {
        VStack(spacing: 6) {
            glowingHeroIcon(icon, size: 44)
                .padding(.bottom, 4)

            Text(title)
                .font(.title2.weight(.bold))

            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    // MARK: - Screen 1: Welcome & Value Concept

    private var welcomeStep: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 8) {
                HoverTiltAppIcon()
                    .frame(width: 104, height: 104)
                    .background {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        Color.accentColor.opacity(0.32),
                                        Color.accentColor.opacity(0.10),
                                        Color.clear
                                    ],
                                    center: .center,
                                    startRadius: 8,
                                    endRadius: 84
                                )
                            )
                            .frame(width: 168, height: 168)
                            .blur(radius: 16)
                            .allowsHitTesting(false)
                    }

                VStack(spacing: 5) {
                    Text("Welcome")
                        .font(.system(size: 25, weight: .bold))
                        .foregroundColor(.primary)

                    Text("Select text anywhere to get instant actions.")
                        .font(.system(size: 13.5))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            Spacer(minLength: 0)

            VStack(spacing: 14) {
                stepDots

                Button {
                    slideEdge = .trailing
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        step = .permission
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(continueTitle)
                        Image(systemName: "return")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 26)
                    .padding(.vertical, 3)
                }
                .macCapsulePrimaryButton()
                .keyboardShortcut(.defaultAction)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Screen 2: Permission & Privacy

    private var permissionStep: some View {
        VStack(spacing: 18) {
            stepHero(icon: Image(systemName: "lock.shield.fill"), title: "Two quick permissions")
                .padding(.bottom, 10)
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
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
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
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(SettingsDesignTokens.sectionCardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(SettingsDesignTokens.sectionCardBorder, lineWidth: 1)
        )
    }

    // MARK: - Screen 3: Extensions (Curated Defaults)

    private var extensionsStep: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                glowingHeroIcon(Image(systemName: "puzzlepiece.extension.fill"), size: 54)
                    .padding(.bottom, 4)

                Text("Essential Extensions")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.primary)
                    .multilineTextAlignment(.center)

                Text("Pick a few to start with. You can add more anytime.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
            .frame(width: 192)
            .padding(.horizontal, 14)

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
                .padding(.vertical, 12)

            VStack {
                Spacer(minLength: 0)
                RecommendedExtensionsView()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
