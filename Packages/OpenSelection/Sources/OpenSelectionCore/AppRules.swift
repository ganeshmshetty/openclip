// AppRules.swift
// OpenSelectionCore
//
// Built-in macOS compatibility catalog, wildcard matching, and composable rule layering.
package import Foundation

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

    package static let electronGroup: [String] = [
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.vscodium",
        "com.visualstudio.code.oss",
        "com.cursor.*",
        "com.exafunction.windsurf",
        "com.codeium.windsurf",
        "cn.trae.app",
        "com.byteplus.trae",
        "md.obsidian",
        "notion.id",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord*",
        "com.linear*",
        "com.figma.Desktop",
        "com.postmanlabs.mac",
        "com.github.GitHubClient",
        "org.whispersystems.signal-desktop",
        "com.mattermost.Mattermost",
        "com.todesktop.*",
        "net.whatsapp.WhatsApp*",
        "com.spotify.client",
        "com.microsoft.teams*",
        "com.insomnia.app",
        "com.tencent.xinWeChat*",
        "com.tencent.WeChat*",
        "com.openai.codex"
    ]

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

    package static let keyboardCopyApps: [String] = [
        // Code Editors & IDEs
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.vscodium",
        "com.visualstudio.code.oss",
        "com.todesktop.230313mzl4w4u92",
        "com.cursor.*",
        "com.exafunction.windsurf",
        "com.codeium.windsurf",
        "cn.trae.app",
        "com.byteplus.trae",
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

        // Notes, Knowledge & Markdown
        "com.apple.Notes",
        "com.apple.iWork.Pages",
        "notion.id",
        "md.obsidian",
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

        // Communication & Collaboration
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "com.hnc.DiscordCanary",
        "com.hnc.DiscordPTB",
        "ru.keepcoder.Telegram",
        "com.tdesktop.Telegram",
        "org.whispersystems.signal-desktop",
        "net.whatsapp.WhatsApp*",
        "com.tencent.xinWeChat*",
        "com.tencent.WeChat*",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "us.zoom.xos",
        "com.mattermost.Mattermost",
        "Mattermost.Desktop",
        "im.riot.app",

        // Design & Productivity
        "com.linear",
        "com.linear.Linear",
        "com.postmanlabs.mac",
        "com.insomnia.app",
        "com.1password.1password",
        "com.spotify.client",
        "com.google.GeminiMacOS"
    ]

    package static let menuCopyApps: [String] = [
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

    package static let denyPasteApps: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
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

    package static let universalExcludedBundleIDs: Set<String> = [
        "com.apple.CharacterPaletteIM",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "net.java.openjdk.cmd"
    ]

    private static let disabledAppsIndex = PatternIndex(disabledApps)
    private static let menuCopyAppsIndex = PatternIndex(menuCopyApps)
    private static let keyboardCopyAppsIndex = PatternIndex(keyboardCopyApps)
    private static let microsoftOfficeGroupIndex = PatternIndex(microsoftOfficeGroup)
    private static let nativeAppsIndex = PatternIndex(nativeApps)

    package enum BrowserEngine: String, Sendable, Equatable {
        case webKit
        case chromium
        case gecko
        case other
    }

    private static let safariPatterns: [String] = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.kagi.kagimacOS"
    ]

    private static let chromiumPatterns: [String] = [
        "com.google.Chrome.*",
        "org.chromium.*",
        "com.brave.Browser.*",
        "com.microsoft.edgemac.*",
        "com.pushplaylabs.sidekick",
        "com.vivaldi.Vivaldi.*",
        "com.operasoftware.Opera",
        "com.operasoftware.OperaNext",
        "com.operasoftware.OperaDeveloper",
        "com.operasoftware.OperaGX",
        "com.sigmaos.sigmaos.macos",
        "com.quark.desktop",
        "net.imput.helium",
        "ai.perplexity.comet",
        "com.openai.atlas",
        "org.ecosia.browser"
    ]

    private static let geckoPatterns: [String] = [
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "net.waterfox.waterfox",
        "org.waterfoxproject.waterfox",
        "org.mozilla.librewolf",
        "io.gitlab.librewolf-community.librewolf",
        "app.zen-browser.zen",
        "org.torproject.torbrowser",
        "net.mullvad.mullvadbrowser",
        "one.ablaze.floorp",
        "com.ghostery.dawn"
    ]

    private static let arcPatterns: [String] = [
        "company.thebrowser.*"
    ]

    private static let otherBrowserPatterns: [String] = [
        "com.duckduckgo.macos.browser",
        "net.imput.SigmaOS",
        "dk.kildahl.cra.*"
    ]

    private static let allBrowserPatterns: [String] =
        safariPatterns + chromiumPatterns + geckoPatterns + arcPatterns + otherBrowserPatterns

    package static func isBrowser(bundleID: String?) -> Bool {
        guard let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        return matchesAny(allBrowserPatterns, bundleID: trimmed)
    }

    package static func isBrowser(for app: TargetApp, rule: AppRule?) -> Bool {
        rule?.isBrowser ?? isBrowser(bundleID: app.bundleID)
    }

    package static func allowsPaste(for app: TargetApp) -> Bool? {
        matchesAny(denyPasteApps, app: app) ? false : nil
    }

    package static func isWebKitBrowser(_ bundleID: String?) -> Bool {
        guard let trimmed = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        return matchesAny(safariPatterns, bundleID: trimmed)
    }

    package static func engine(forBundleURL bundleURL: URL) -> BrowserEngine {
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: contents.appendingPathComponent("Resources/omni.ja").path)
            || fileManager.fileExists(atPath: contents.appendingPathComponent("MacOS/XUL").path) {
            return .gecko
        }
        if hasChromiumVersion(in: contents) {
            return .chromium
        }
        if hasChromiumFrameworkLayout(in: contents, fileManager: fileManager) {
            return .chromium
        }
        return .other
    }

    private static func hasChromiumVersion(in contents: URL) -> Bool {
        let plistURL = contents.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let info = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any] else {
            return false
        }
        return info["Chromium version"] is String
    }

    private static func hasChromiumFrameworkLayout(in contents: URL, fileManager: FileManager) -> Bool {
        let frameworks = contents.appendingPathComponent("Frameworks", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: frameworks,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for framework in entries where framework.pathExtension == "framework" {
            let versions = framework.appendingPathComponent("Versions", isDirectory: true)
            guard let versionNames = try? fileManager.contentsOfDirectory(atPath: versions.path) else {
                continue
            }
            if versionNames.contains(where: isFourPartVersion) {
                return true
            }
        }
        return false
    }

    private static func isFourPartVersion(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    package static func isMultiProcess(_ bundleID: String?, isBrowser isBrowserOverride: Bool? = nil) -> Bool {
        if isBrowserOverride == true { return true }
        guard let bundleID else { return false }
        return (isBrowserOverride ?? isBrowser(bundleID: bundleID)) || matchesAny(electronGroup, bundleID: bundleID)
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
        } else if keyboardCopyAppsIndex.matches(app) {
            if isMultiProcess(app.bundleID) {
                // Electron/Chromium apps expose selections via AX once accessibility is active.
                capture = CapturePolicy(allowed: [.accessibility, .keyboardCopy], preferCopy: false)
            } else {
                capture = CapturePolicy(allowed: [.keyboardCopy], preferCopy: true)
            }
        } else if isBrowser(bundleID: app.bundleID) {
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
