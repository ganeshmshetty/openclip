// AppMatching.swift
// OpenSelection
//
// Catalog of bundle identifier patterns and categorization rules for browsers,
// office applications, and native apps.
import Foundation

public enum AppMatching: Sendable {
    /// `process:<name>` and `path:<executable>` target apps by process name or executable path;
    /// plain entries match bundle IDs.
    public static let processNamePrefix = "process:"
    public static let executablePathPrefix = "path:"

    /// Wildcard-aware bundle-id match: exact equality, or a trailing-`.*` / `*` prefix rule
    public static func matches(pattern: String, bundleID: String) -> Bool {
        if pattern == "*" { return true }
        if pattern == bundleID { return true }
        if pattern.hasSuffix(".*") {
            let prefix = String(pattern.dropLast(2))
            return bundleID == prefix || bundleID.hasPrefix(prefix + ".")
        }
        if pattern.hasSuffix("*") {
            let prefix = String(pattern.dropLast(1))
            return bundleID.hasPrefix(prefix)
        }
        return false
    }

    public static func matchesAny(_ patterns: [String], bundleID: String) -> Bool {
        patterns.contains { matches(pattern: $0, bundleID: bundleID) }
    }

    /// `process:`/`path:` patterns match case-insensitively; a lone `*` also matches apps without a bundle ID.
    public static func matches(pattern: String, identity: AppIdentity) -> Bool {
        func scoped(_ prefix: String) -> String? {
            pattern.hasPrefix(prefix) ? String(pattern.dropFirst(prefix.count)).lowercased() : nil
        }
        if let name = scoped(processNamePrefix), let target = identity.processName?.lowercased() {
            return matches(pattern: name, bundleID: target)
        }
        if let path = scoped(executablePathPrefix), let target = identity.executablePath?.lowercased() {
            return matches(pattern: path, bundleID: target)
        }
        if let bundleID = identity.bundleIdentifier, !bundleID.isEmpty {
            return matches(pattern: pattern, bundleID: bundleID)
        }
        return pattern == "*"
    }

    public static let safariGroup: [String] = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.kagi.kagimacOS"
    ]

    public static let chromiumGroup: [String] = [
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

    public static let firefoxGroup: [String] = [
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

    public static let arcGroup: [String] = [
        "company.thebrowser.*"
    ]

    public static let otherBrowserPatterns: [String] = [
        "com.duckduckgo.macos.browser",
        "net.imput.SigmaOS"
    ]

    public static let electronGroup: [String] = [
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
        "com.tencent.WeChat*"
    ]

    public static let browserPatterns: [String] = safariGroup + chromiumGroup + firefoxGroup + arcGroup + otherBrowserPatterns

    public static func isBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return matchesAny(browserPatterns, bundleID: bundleID)
    }

    public static func isMultiProcess(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return isBrowser(bundleID) || matchesAny(electronGroup, bundleID: bundleID)
    }

    public static let microsoftOfficeGroup: [String] = [
        "com.microsoft.Word",
        "com.microsoft.Excel",
        "com.microsoft.Powerpoint"
    ]

    public static func isMicrosoftOffice(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return microsoftOfficeGroup.contains(bundleID)
    }

    public static let terminalGroup: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Gnome",
        "dev.warp.Warp",
        "co.zeit.hyper",
        "io.alacritty",
        "net.kovidgoyal.kitty",
        "com.mitchellh.ghostty"
    ]

    public static func isTerminal(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return matchesAny(terminalGroup, bundleID: bundleID)
    }

    /// Apps whose AX tree never exposes a text selection, so the only way to read them is to post a
    /// synthetic copy. The copy-evidence gate is waived for these: with no cursor class, no
    /// `AXSelectedText`/range, and no text-control role in the snapshot, the gate would skip the
    /// copy strategy and retrieval would always return nil. Verified against Microsoft OneNote
    /// (`com.microsoft.onenote.mac`), whose canvas exposes no `AXSelectedText` for a mouse selection
    /// while ⌘C copies it correctly.
    ///
    /// The coordinator also waives the gate structurally for any target with no AX text surface
    /// (no text roles/range and no containing AXWebArea), so new OneNote-class native canvases are
    /// covered without an entry here. Only add an app when its target *is* text-bearing yet still
    /// needs the copy. Keep this list tight — every entry fires a real ⌘C on drag.
    public static let copyFallbackApps: Set<String> = [
        "com.microsoft.onenote.mac"
    ]

    public static func isCopyFallbackApp(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return copyFallbackApps.contains(bundleID)
    }

    public static let nativeApps: [String] = [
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

    public static let strictlyNativeApps: Set<String> = Set(nativeApps)

    public static func isStrictlyNative(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return strictlyNativeApps.contains(bundleID)
    }

    public static let richDocumentApps: Set<String> = [
        "com.apple.Notes",
        "com.apple.TextEdit",
        "com.apple.iWork.Pages",
        "com.apple.iWork.Numbers",
        "com.apple.iWork.Keynote",
        "com.apple.mail"
    ]

    public static func isRichDocumentApp(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return richDocumentApps.contains(bundleID)
    }

    public static let keyboardCopyApps: [String] = [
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
        // Pages' text engine does not expose a usable AX selection.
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

    public static let menuCopyApps: [String] = [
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

    /// VMs, remote desktops, emulators, and canvas-first apps that expose no selectable text by default.
    public static let disabledApps: [String] = [
        // Virtual machines and remote desktops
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
        // Emulators, game engines, and canvas-first apps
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

    public static let denyPasteApps: [String] = [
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

    /// Universal macOS non-targets that never own user-selectable text (system chrome, input methods,
    /// and headless helper tools).
    public static let universalExcludedBundleIDs: Set<String> = [
        "com.apple.CharacterPaletteIM",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "net.java.openjdk.cmd"
    ]
}
