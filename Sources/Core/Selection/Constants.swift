// Constants.swift
// OpenClip
//
// Defines system-wide configuration constants, timing thresholds, key codes, and default settings keys.
import Foundation
import CoreGraphics

public enum Constants {
    public static let maxTextLength: Int = 10_485_760
    public static let pasteboardRestoreDelay: TimeInterval = 0.8
    public static let deleteVirtualKey: CGKeyCode = 0x33
    public static let actionErrorDomain: String = "OpenClip.ActionError"
    public static let actionErrorCode: Int = 1

    /// Stricter than `.urlQueryAllowed`, which leaves `&`, `=`, `#`, `%` etc. unescaped and corrupts selection-built URLs.
    public static var queryValueAllowed: CharacterSet {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "%:#[]@!$&'()*+,;=?")
        return allowed
    }
    
    public static let symbolPrefix: String = "symbol("
    public static let symbolSuffix: String = ")"
    public static let imageExtensions: [String] = [".png", ".jpg", ".jpeg", ".icns", ".gif", ".svg"]
    
    public static let rulesFileURL: URL = URL(fileURLWithPath: ("~/.openclip/rules.json" as NSString).expandingTildeInPath)
    public static let secretsFileURL: URL = URL(fileURLWithPath: ("~/.openclip/secrets.json" as NSString).expandingTildeInPath)
    
    // Extension System Constants
    public static let extensionsDirectory: URL = URL(fileURLWithPath: ("~/.openclip/extensions" as NSString).expandingTildeInPath)
    public static let customIconsDirectory: URL = URL(fileURLWithPath: ("~/.openclip/custom_icons" as NSString).expandingTildeInPath)
    public static let customIconPrefix: String = "custom:"
    public static let manifestFileName: String = "openclip.json"
    public static let legacyManifestFileName: String = "manifest.json"
    public static let storePageLimit: Int = 12
    /// Page size for fetching the whole catalogue; `loadAll` keeps paging until the server is done.
    public static let storeFullCatalogLimit: Int = 500
    public static let extKeyIdentifier: String = "Identifier"
    public static let extKeyName: String = "Name"
    public static let extKeyActions: String = "Actions"
    public static let extKeyTitle: String = "Title"
    public static let extKeyIcon: String = "Icon"
    public static let extKeyScript: String = "Script"
    
    public static let defaultScriptName: String = "script.sh"
    public static let defaultIconSymbol: String = "plus"
    public static let defaultAIIconSymbol: String = "sparkle"
    public static let customIdentifierPrefix: String = "com.custom."
    public static let titlePrefixHash: String = "# Title:"
    public static let titlePrefixSlash: String = "// Title:"
    public static let iconPrefixHash: String = "# Icon:"
    public static let iconPrefixSlash: String = "// Icon:"
    public static let identifierPrefixHash: String = "# Identifier:"
    public static let identifierPrefixSlash: String = "// Identifier:"
    
    public static let actionTypePaste: String = "paste"
    public static let actionTypeCopy: String = "copy"
    public static let actionTypePasteContent: String = "pasteContent"
    public static let actionTypeCopyContent: String = "copyContent"
    public static let actionTypeOpenURL: String = "openURL"
    public static let actionTypeFile: String = "file"
    public static let actionTypeCopyFile: String = "copyFile"
    public static let actionTypeSaveFile: String = "saveFile"
    public static let outputsDirectory: URL = URL(fileURLWithPath: ("~/.openclip/cache/outputs" as NSString).expandingTildeInPath)
    public static let storeCacheDirectory: URL = URL(fileURLWithPath: ("~/.openclip/cache/store" as NSString).expandingTildeInPath)
    
    public static let envVarText: String = "OPENCLIP_TEXT"
    public static let envVarHTML: String = "OPENCLIP_HTML"
    public static let envVarRTF: String = "OPENCLIP_RTF"
    public static let envVarMatched: String = "OPENCLIP_MATCHED"
    public static let envVarCapturePrefix: String = "OPENCLIP_CAPTURE_"
    public static let envVarBundleID: String = "OPENCLIP_BUNDLE_ID"
    public static let envVarActionID: String = "OPENCLIP_ACTION_ID"
    public static let envVarLocale: String = "OPENCLIP_LOCALE"
    public static let envVarLanguage: String = "OPENCLIP_LANGUAGE"
    /// BCP-47-style tag of the selected text. Absent when the language cannot be told.
    /// `envVarLanguage` stays the macOS UI language.
    public static let envVarTextLanguage: String = "OPENCLIP_TEXT_LANGUAGE"
    public static let shortcutsBinaryPath: String = "/usr/bin/shortcuts"
    public static let maxHeaderLinesToScan: Int = 50

    /// Filename prefix for temporary .ics files handed to Calendar; shared by producer and cleaner.
    public static let icsFilenamePrefix: String = "OpenClipEvent-"

    /// Delay before a handed-off .ics file is deleted, long enough for Calendar to finish importing it.
    public static let icsCleanupDelay: TimeInterval = 20

    /// Throttle interval (seconds) for keyboard selection gestures (Cmd+A, Shift+arrow) to prevent rapid repeated retrievals while holding keys.
    public static let keyboardSelectionDebounceInterval: TimeInterval = 0.15

    /// Maximum age (seconds) for a monitored selection before it is treated as stale.
    public static let selectionMaxAge: TimeInterval = 30.0

    /// Default duration (seconds) of holding the mouse button down to trigger the popup.
    public static let defaultMouseHoldDuration: TimeInterval = 0.3

    /// Cap on in-flight synchronous JS evaluations: a CPU-bound script cannot be interrupted in JavaScriptCore, so each one parks a pool thread.
    public static let maxConcurrentSyncScriptEvaluations: Int = 4

    /// Zip-slip guard. Symlinks are resolved first because `standardizingPath` only normalizes text.
    public static func isPathSafe(destinationURL: URL, baseDirectory: URL) -> Bool {
        let destPath = (destinationURL.resolvingSymlinksInPath().path as NSString).standardizingPath
        let basePath = (baseDirectory.resolvingSymlinksInPath().path as NSString).standardizingPath
        guard destPath.hasPrefix(basePath) else { return false }
        // Ensure the next character is a separator so /foo/bar doesn't accept /foo/bar2
        let remainder = destPath.dropFirst(basePath.count)
        if remainder.isEmpty { return true }
        return remainder.hasPrefix("/")
    }

    private static let blockedOpenURLSchemes: Set<String> = [
        "about", "blob", "data", "file", "javascript"
    ]

    /// Rejects local-file and scripting URL schemes while keeping web and app deep-link schemes allowed.
    public static func isAllowedOpenURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
        return !blockedOpenURLSchemes.contains(scheme)
    }
    
    // Preferences Keys
    public static let disabledActionIDsKey: String = "disabledActionIDs"

    private static let nonSubstantialScalars: CharacterSet = {
        var set = CharacterSet()
        set.formUnion(.controlCharacters)
        set.formUnion(.whitespacesAndNewlines)
        let invisible: [Unicode.Scalar] = [
            "\u{0000}", "\u{00A0}", "\u{200B}", "\u{200C}", "\u{200D}",
            "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}",
            "\u{202D}", "\u{202E}", "\u{2060}", "\u{FEFF}", "\u{FFFC}",
            "\u{FFF9}", "\u{FFFA}", "\u{FFFB}"
        ]
        for scalar in invisible { set.insert(scalar) }
        return set
    }()

    /// True when `text` contains at least one visible, non-control character.
    public static func isSubstantialText(_ text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        return text.unicodeScalars.contains { !nonSubstantialScalars.contains($0) }
    }
}
