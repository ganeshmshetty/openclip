// AppRules.swift
// OpenSelectionCore
//
// Built-in macOS compatibility catalog, wildcard matching, and composable rule layering.
internal import Foundation

public struct AppRules: Sendable {
    private let resolver: @Sendable (TargetApp) -> AppRule

    private init(_ resolver: @escaping @Sendable (TargetApp) -> AppRule) {
        self.resolver = resolver
    }

    public static let builtIn = AppRules { app in
        AppCatalog.builtInRule(for: app)
    }

    public static let none = AppRules { _ in .default }

    /// Universal macOS non-target exclusions (Dock, SystemUIServer, CharacterPaletteIM, password managers).
    public static let defaultExcludedBundleIDs: Set<String> = AppCatalog.universalExcludedBundleIDs.union([
        "com.1password.1password",
        "com.1password.1password7",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess"
    ])

    /// Terminal/SSH patterns that use the Edit menu for copy and are never pasted into directly.
    public static let terminalAndRemoteCopyPatterns: [String] = [
        "com.mitchellh.ghostty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "co.zeit.hyper",
        "dev.warp.*",
        "com.github.wez.wezterm",
        "org.tabby",
        "com.raphaelamorim.rio",
        "com.waveterm.terminal",
        "org.contour-terminal.contour",
        "com.github.swordfeng.cool-retro-term",
        "cool-retro-term",
        "org.qtermy",
        "com.termius.*",
        "com.crystallogic.termius",
        "io.coressh.shell",
        "com.panic.Prompt",
        "com.panic.Prompt3",
        "com.lemonmojo.RoyalTSX.*",
        "com.vandyke.SecureCRT",
        "com.emtec.*",
        "com.decentsockets.Serial",
        "org.xquartz.*",
        "org.macosforge.xquartz.X11",
        "com.carnationsoftware.macwise",
        "com.subsquid.extraterm",
        "extraterm"
    ]

    /// Terminal/SSH apps where pasting directly into the terminal is never safe.
    public static let denyPastePatterns: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2"
    ] + terminalAndRemoteCopyPatterns

    /// Wildcard-aware bundle-id match: exact equality, or a trailing `.*` / `*` prefix rule.
    public static func matches(pattern: String, bundleID: String) -> Bool {
        if pattern == "*" { return true }
        if pattern == bundleID { return true }
        if pattern.hasSuffix(".*") {
            let prefix = pattern.dropLast(2)
            let dotPrefix = pattern.dropLast(1)
            return bundleID == prefix || bundleID.hasPrefix(dotPrefix)
        }
        if pattern.hasSuffix("*") {
            return bundleID.hasPrefix(pattern.dropLast(1))
        }
        return false
    }

    /// `process:`/`path:` patterns match case-insensitively; a lone `*` also matches apps without a bundle ID.
    public static func matches(pattern: String, app: TargetApp) -> Bool {
        if pattern.hasPrefix(AppCatalog.processNamePrefix) {
            guard let target = app.processName else { return false }
            return matches(
                caseInsensitivePattern: pattern.dropFirst(AppCatalog.processNamePrefix.count),
                value: target[...]
            )
        }
        if pattern.hasPrefix(AppCatalog.executablePathPrefix) {
            guard let target = app.executablePath else { return false }
            return matches(
                caseInsensitivePattern: pattern.dropFirst(AppCatalog.executablePathPrefix.count),
                value: target[...]
            )
        }
        if let bundleID = app.bundleID, !bundleID.isEmpty {
            return matches(pattern: pattern, bundleID: bundleID)
        }
        return pattern == "*"
    }

    private static func matches(caseInsensitivePattern pattern: Substring, value: Substring) -> Bool {
        if pattern == "*" { return true }
        if pattern.caseInsensitiveCompare(value) == .orderedSame { return true }
        if pattern.hasSuffix(".*") {
            let prefix = pattern.dropLast(2)
            let dotPrefix = pattern.dropLast(1)
            if value.caseInsensitiveCompare(prefix) == .orderedSame { return true }
            return value.range(of: dotPrefix, options: [.anchored, .caseInsensitive]) != nil
        }
        if pattern.hasSuffix("*") {
            return value.range(of: pattern.dropLast(1), options: [.anchored, .caseInsensitive]) != nil
        }
        return false
    }

    /// Layer host-app or user overrides on top of built-in profiles.
    /// Returning nil falls through to the underlying rule.
    public func overriding(_ resolver: @escaping @Sendable (TargetApp) -> AppRule?) -> AppRules {
        let base = self
        return AppRules { app in
            resolver(app) ?? base.rule(for: app)
        }
    }

    public func rule(for app: TargetApp) -> AppRule {
        resolver(app)
    }
}

package enum AppCatalog: Sendable {
    package static let processNamePrefix = "process:"
    package static let executablePathPrefix = "path:"

    private struct PatternIndex: Sendable {
        let exactBundleIDs: Set<String>
        let wildcardPatterns: [String]

        init(_ patterns: [String]) {
            var exact = Set<String>()
            var wildcard: [String] = []
            for pattern in patterns {
                if pattern.hasSuffix("*")
                    || pattern.hasPrefix(AppCatalog.processNamePrefix)
                    || pattern.hasPrefix(AppCatalog.executablePathPrefix) {
                    wildcard.append(pattern)
                } else {
                    exact.insert(pattern)
                }
            }
            self.exactBundleIDs = exact
            self.wildcardPatterns = wildcard
        }

        func matches(_ app: TargetApp) -> Bool {
            if let bundleID = app.bundleID, exactBundleIDs.contains(bundleID) {
                return true
            }
            return wildcardPatterns.contains { AppRules.matches(pattern: $0, app: app) }
        }

        func matches(bundleID: String?) -> Bool {
            guard let bundleID, !bundleID.isEmpty else { return false }
            if exactBundleIDs.contains(bundleID) { return true }
            return wildcardPatterns.contains { AppRules.matches(pattern: $0, bundleID: bundleID) }
        }
    }

    package static func matchesAny(_ patterns: [String], bundleID: String) -> Bool {
        patterns.contains { AppRules.matches(pattern: $0, bundleID: bundleID) }
    }

    package static func matchesAny(_ patterns: [String], app: TargetApp) -> Bool {
        patterns.contains { AppRules.matches(pattern: $0, app: app) }
    }

    package static let microsoftOfficeGroup: [String] = [
        "com.microsoft.Word",
        "com.microsoft.Excel",
        "com.microsoft.Powerpoint"
    ]

    package static let terminalGroup: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Gnome",
        "dev.warp.Warp",
        "co.zeit.hyper",
        "io.alacritty",
        "net.kovidgoyal.kitty",
        "com.mitchellh.ghostty"
    ]

    /// Apps whose AX tree never exposes a text selection, so only synthetic copy works.
    package static let copyFallbackApps: Set<String> = [
        "com.microsoft.onenote.mac"
    ]

    package static let nativeApps: [String] = [
        "com.apple.TextEdit",
        "com.apple.mail",
        "com.apple.finder",
        "com.apple.iWork.Pages",
        "com.apple.iWork.Numbers",
        "com.apple.iWork.Keynote",
        "com.apple.MobileSMS",
        "com.apple.reminders",
        "com.apple.Preview",
        "com.apple.calculator",
        "com.apple.systempreferences",
        "com.apple.SystemSettings"
    ]

    package static let strictlyNativeApps: Set<String> = Set(nativeApps)

    package static let richDocumentApps: Set<String> = [
        "com.apple.Notes",
        "com.apple.TextEdit",
        "com.apple.iWork.Pages",
        "com.apple.iWork.Numbers",
        "com.apple.iWork.Keynote",
        "com.apple.mail"
    ]

    package static let preferCopyApps: [String] = [
        // Terminals not handled by the menu-copy policy
        "com.apple.Terminal",
        "com.googlecode.iterm2",

        // Editors & IDEs that need synthetic copy instead of AX
        "dev.zed.*",
        "com.sublimetext.*",
        "com.sublimemerge",
        "com.github.atom",
        "com.panic.Nova",
        "com.barebones.bbedit",
        "com.macromates.TextMate",
        "com.coteditor.CotEditor",
        "org.vim.MacVim",
        "neovide",
        "com.jetbrains.*",
        "com.google.android.studio",
        "com.rstudio.positron",

        // Notes, knowledge & markdown
        "com.apple.Notes",
        "com.apple.iWork.Pages",
        "net.shinyfrog.bear",
        "com.lukilabs.lukiapp",
        "com.craft.Craft",
        "com.logseq.app",
        "io.anytype.anytype",
        "io.capacities.app",
        "com.upnote.app",
        "com.upnote",
        "abnerworks.Typora",
        "net.cozic.joplin-desktop",
        "com.supernotes.app",
        "app.supernotes",
        "com.roamresearch.desktop",
        "com.evernote.Evernote",
        "com.apple.iBooksX",
        "com.apple.iBooks",

        // Messaging, collaboration & utilities
        "ru.keepcoder.Telegram",
        "com.tdesktop.Telegram",
        "us.zoom.xos",
        "Mattermost.Desktop",
        "im.riot.app",
        "com.1password.1password",
        "com.google.GeminiMacOS"
    ]

    package static let menuCopyApps: [String] = AppRules.terminalAndRemoteCopyPatterns

    package static let disabledApps: [String] = [
        "com.parallels.*",
        "com.vmware.*",
        "com.utmapp.UTM",
        "org.virtualbox.app.VirtualBox",
        "com.microsoft.rdc.*",
        "com.citrix.*",
        "com.citrixonline.*",
        "com.amazon.workspaces",
        "com.apple.ScreenSharing",
        "com.apple.RemoteDesktop",
        "com.edovia.screens.*",
        "com.teamviewer.*",
        "com.anydesk.*",
        "tv.parsec.*",
        "com.parsecgaming.*",
        "com.jumpdesktop.*",
        "com.realvnc.*",
        "com.nomachine.*",
        "com.splashtop.*",
        "com.logmein.*",
        "com.apple.iphonesimulator",
        "com.google.android.emulator",
        "com.android.emulator",
        "com.unity3d.*",
        "com.blizzard.*",
        "com.codeweavers.*",
        "com.adobe.*",
        "com.adobe.aerendercore",
        "com.amazon.Kindle",
        "com.collectorz.*",
        "com.oracle.SQLDeveloper",
        "com.pixelmatorteam.*",
        "com.revolversoftware.office",
        "com.screencastomatic.app",
        "org.keepassx.keepassx"
    ]

    package static let denyPasteApps: [String] = AppRules.denyPastePatterns

    package static let universalExcludedBundleIDs: Set<String> = [
        "com.apple.CharacterPaletteIM",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "net.java.openjdk.cmd"
    ]

    private static let disabledAppsIndex = PatternIndex(disabledApps)
    private static let menuCopyAppsIndex = PatternIndex(menuCopyApps)
    private static let preferCopyAppsIndex = PatternIndex(preferCopyApps)
    private static let microsoftOfficeGroupIndex = PatternIndex(microsoftOfficeGroup)
    private static let nativeAppsIndex = PatternIndex(nativeApps)

    package static func isBrowser(bundleID: String?) -> Bool {
        BrowserClassifier.isBrowser(bundleIdentifier: bundleID)
    }

    package static func allowsPaste(for app: TargetApp) -> Bool? {
        matchesAny(denyPasteApps, app: app) ? false : nil
    }

    package static func isWebKitBrowser(_ bundleID: String?) -> Bool {
        BrowserClassifier.isWebKitBrowser(bundleIdentifier: bundleID)
    }

    package static func isMultiProcess(_ bundleID: String?) -> Bool {
        RuntimeClassifier.isMultiProcess(bundleIdentifier: bundleID)
    }

    package static func isMicrosoftOffice(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return microsoftOfficeGroup.contains(bundleID)
    }

    package static func isTerminal(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return matchesAny(terminalGroup, bundleID: bundleID)
    }

    package static func isCopyFallbackApp(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return copyFallbackApps.contains(bundleID)
    }

    package static func isStrictlyNative(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return strictlyNativeApps.contains(bundleID)
    }

    package static func isRichDocumentApp(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return richDocumentApps.contains(bundleID)
    }

    package static func builtInRule(for app: TargetApp) -> AppRule {
        if disabledAppsIndex.matches(app) {
            return AppRule(isDisabled: true)
        }

        let capture: CapturePolicy

        if menuCopyAppsIndex.matches(app) {
            capture = CapturePolicy(allowed: [.menuCopy], preferCopy: true)
        } else if preferCopyAppsIndex.matches(app) {
            capture = CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)
        } else if isBrowser(bundleID: app.bundleID) {
            capture = CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
        } else if RuntimeClassifier.family(forBundleIdentifier: app.bundleID) == .electron {
            capture = CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
        } else if microsoftOfficeGroupIndex.matches(app) {
            capture = CapturePolicy(allowed: [.script, .accessibility, .keyboardCopy], preferCopy: false)
        } else if nativeAppsIndex.matches(app) {
            if app.bundleID == "com.apple.Preview"
                || app.bundleID == "com.apple.mail"
                || isRichDocumentApp(app.bundleID) {
                capture = CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
            } else {
                capture = .accessibilityOnly
            }
        } else {
            capture = .automatic
        }

        return AppRule(
            capture: capture,
            isDisabled: false
        )
    }
}
