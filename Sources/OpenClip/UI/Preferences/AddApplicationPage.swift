// AddApplicationPage.swift
// OpenClip
//
// Picking the application an App Rule applies to, as a page reached from App Rules: the running
// and installed applications in a searchable list, or a bundle identifier typed by hand.
import SwiftUI
import AppKit
import Core

@MainActor
private final class ApplicationIconCache {
    private var icons: [String: NSImage] = [:]
    private var missing = Set<String>()

    func icon(for bundleIdentifier: String) -> NSImage? {
        if let icon = icons[bundleIdentifier] { return icon }
        if missing.contains(bundleIdentifier) { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            missing.insert(bundleIdentifier)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[bundleIdentifier] = icon
        return icon
    }
}

@MainActor
struct PrecomputedAppRulePresentation {
    let identifier: String
    let appName: String?
    let displayName: String
    let isDisabled: Bool
    let appURL: URL?
    let icon: NSImage?

    init(rule: UserAppRule) {
        let identifier = rule.bundleIdentifiers.first ?? String(localized: "Unknown App")
        self.identifier = identifier
        var displayName = identifier
        for prefix in [DefaultAppRules.processNamePrefix, DefaultAppRules.executablePathPrefix] where identifier.hasPrefix(prefix) {
            let rest = String(identifier.dropFirst(prefix.count))
            let name = URL(fileURLWithPath: rest).lastPathComponent
            displayName = name.isEmpty ? rest : name
            break
        }
        self.displayName = displayName
        let scoped = identifier.hasPrefix(DefaultAppRules.processNamePrefix)
            || identifier.hasPrefix(DefaultAppRules.executablePathPrefix)
        if scoped || identifier.contains("*") {
            isDisabled = rule.disabled == true
        } else {
            isDisabled = RuleEngine.shared.resolvePolicies(for: identifier).disabled
        }
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
        self.appURL = appURL
        self.icon = appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
        if let appURL, let bundle = Bundle(url: appURL) {
            appName = (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        } else {
            appName = nil
        }
    }
}

@MainActor
public struct AddApplicationPage: View {
    @ObservedObject private var router = SettingsRouter.shared

    @State private var selectedTab = 0
    @State private var searchText = ""
    @State private var customBundleID = ""
    @State private var allApps: [InstalledAppInfo] = []
    @State private var filteredApps: [InstalledAppInfo] = []
    @State private var iconCache = ApplicationIconCache()

    @StateObject private var scanner = InstalledAppsScanner()

    public init() {}

    private func rebuildAllApps() {
        var map = [String: InstalledAppInfo]()
        for app in scanner.installedApps {
            map[app.bundleIdentifier] = app
        }
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let identifier = TargetApp(app).ruleIdentifier,
                  !identifier.hasPrefix("com.openclip."),
                  map[identifier] == nil else { continue }
            let name = app.localizedName ?? TargetApp(app).processName ?? identifier
            map[identifier] = InstalledAppInfo(
                name: name,
                bundleIdentifier: identifier,
                path: app.bundleURL?.path ?? app.executableURL?.path ?? ""
            )
        }
        allApps = Array(map.values).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        rebuildFilteredApps()
    }

    private func rebuildFilteredApps() {
        if searchText.isEmpty {
            filteredApps = allApps
        } else {
            filteredApps = allApps.filter {
                $0.name.localizedCaseInsensitiveContains(searchText)
                    || $0.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
            }
        }
    }

    private func add(_ identifier: String) {
        RuleEngine.shared.addOrUpdateRule(UserAppRule(bundleIdentifiers: [identifier]))
        router.pop()
    }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                Text("Applications").tag(0)
                Text("Custom").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            .padding(.top, 12)
            .padding(.bottom, 10)

            if selectedTab == 1 {
                customEntry
            } else {
                applicationList
            }
        }
        .onChange(of: searchText) { _, _ in
            rebuildFilteredApps()
        }
        .onChange(of: scanner.installedApps) { _, _ in
            rebuildAllApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            rebuildAllApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            rebuildAllApps()
        }
    }

    private var customEntry: some View {
        SettingsEditorPage {
            VStack(alignment: .leading, spacing: 14) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Bundle Identifier")
                            .font(.subheadline)
                        TextField("e.g. com.apple.Terminal", text: $customBundleID)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { submitCustom() }
                        Text("Use process:<name> or path:<executable> to target apps without a bundle ID. Use * to match several apps.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                }
            }
        } footer: {
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel") { router.pop() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Rule") { submitCustom() }
                    .buttonStyle(.borderedProminent)
                    .disabled(customBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func submitCustom() {
        let trimmed = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        add(trimmed)
    }

    private var applicationList: some View {
        VStack(spacing: 0) {
            NativeSearchField(
                text: $searchText,
                placeholder: String(localized: "Search applications...")
            )
            .frame(height: 24)
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            Divider()

            Group {
                if scanner.isLoading && scanner.installedApps.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading applications...").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(filteredApps) { app in
                        let icon = iconCache.icon(for: app.bundleIdentifier)
                        Button {
                            add(app.bundleIdentifier)
                        } label: {
                            HStack(spacing: 10) {
                                if let icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 26, height: 26)
                                } else if !app.path.isEmpty {
                                    Image(systemName: "app.dashed")
                                        .font(.system(size: 20))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26, height: 26)
                                } else {
                                    Image(systemName: "app.fill")
                                        .font(.system(size: 20))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26, height: 26)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name)
                                        .font(.system(size: 13, weight: .medium))
                                    Text(app.bundleIdentifier)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle")
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Add a rule for \(app.name)"))
                    }
                    .listStyle(.inset)
                    .alternatingRowBackgrounds()
                }
            }
            .task {
                if scanner.installedApps.isEmpty {
                    _ = await scanner.scanInstalledApps()
                }
                rebuildAllApps()
            }

            Divider()

            HStack {
                Text("Choose an application to add a rule for it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { router.pop() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }
}
