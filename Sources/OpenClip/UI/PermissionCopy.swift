// PermissionCopy.swift
// OpenClip
//
// macOS 27.0 renamed Accessibility to Device Control and Data Access; macOS 27.3 split out
// System & App Protection Override. The Settings deep link is unchanged, so only copy follows the OS.
import SwiftUI

enum PermissionCopy {
    static var usesManualAddSteps: Bool {
        if #available(macOS 27.3, *) {
            return true
        }
        return false
    }

    static var paneName: LocalizedStringKey {
        if #available(macOS 27.3, *) {
            return "System & App Protection Override"
        } else if #available(macOS 27.0, *) {
            return "Device Control and Data Access"
        }
        return "Accessibility"
    }

    static var accessTitle: LocalizedStringKey {
        if #available(macOS 27.3, *) {
            return "System & App Protection Override"
        } else if #available(macOS 27.0, *) {
            return "Device Control and Data Access"
        }
        return "Accessibility Access"
    }

    /// English catalog key for the settings search index, which stores plain strings.
    static var accessTitleKey: String {
        if #available(macOS 27.3, *) {
            return "System & App Protection Override"
        } else if #available(macOS 27.0, *) {
            return "Device Control and Data Access"
        }
        return "Accessibility Access"
    }

    static var requiredTitle: LocalizedStringKey {
        if #available(macOS 27.3, *) {
            return "System & App Protection Override Required"
        } else if #available(macOS 27.0, *) {
            return "Device Control and Data Access Required"
        }
        return "Accessibility Access Required"
    }

    static var grantedTitle: LocalizedStringKey {
        if #available(macOS 27.3, *) {
            return "System & App Protection Override Granted"
        } else if #available(macOS 27.0, *) {
            return "Device Control and Data Access Granted"
        }
        return "Accessibility Permission Granted"
    }

    static var grantPrompt: LocalizedStringKey {
        if #available(macOS 27.3, *) {
            return "Grant System & App Protection Override to detect your text selections."
        } else if #available(macOS 27.0, *) {
            return "Grant Device Control and Data Access to detect your text selections."
        }
        return "Grant Accessibility to detect your text selections."
    }

    static var needsAccessDescription: LocalizedStringKey {
        if #available(macOS 27.3, *) {
            return "OpenClip needs System & App Protection Override to detect selected text and display action bars."
        } else if #available(macOS 27.0, *) {
            return "OpenClip needs Device Control and Data Access to detect selected text and display action bars."
        }
        return "OpenClip needs Accessibility access to detect selected text and display action bars."
    }

    static var reEnableDescription: LocalizedStringKey {
        if #available(macOS 27.3, *) {
            return "macOS requires re-enabling System & App Protection Override to continue detecting text selections."
        } else if #available(macOS 27.0, *) {
            return "macOS requires re-enabling Device Control and Data Access to continue detecting text selections."
        }
        return "macOS requires re-enabling Accessibility to continue detecting text selections."
    }

    static var grantSteps: LocalizedStringKey {
        if #available(macOS 27.3, *) {
            return "In System Settings, click +, choose OpenClip, and select Override System Protections."
        }
        return "Flip the switch next to OpenClip to ON in System Settings."
    }

    static var grantStepItems: [LocalizedStringKey] {
        if #available(macOS 27.3, *) {
            return [
                "Click + in System Settings",
                "Choose OpenClip",
                "Select Override System Protections"
            ]
        }
        return [grantSteps]
    }

    static var scopedAccessStepItems: [LocalizedStringKey] {
        [
            "Click ⓘ → Remove Access",
            "Click + in System Settings",
            "Choose OpenClip",
            "Select Override System Protections"
        ]
    }

    static var scopedAccessWarning: LocalizedStringKey {
        "Limited to specific apps. Click ⓘ → Remove Access, then + → OpenClip → Override System Protections."
    }
}
