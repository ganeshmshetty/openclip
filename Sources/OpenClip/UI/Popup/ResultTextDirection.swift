// ResultTextDirection.swift
// OpenClip
//
// Choose a base layout direction for result-card text from its first strong character, like
// HTML's dir="auto". The card chrome stays left-to-right because the app UI is not localized RTL.

import Darwin
import Foundation
import SwiftUI

enum ResultTextDirection {
    private typealias CharDirectionFunction = @convention(c) (UInt32) -> Int32

    // ICU's UCharDirection: strong left-to-right (L) is 0, strong right-to-left (R) is 1, and strong
    // Arabic letter (AL) is 13. All other classes (numbers, punctuation, neutrals, marks) are skipped.
    private static let icuCharDirection: CharDirectionFunction? = {
        guard let handle = dlopen("/usr/lib/libicucore.dylib", RTLD_NOW | RTLD_LOCAL),
              let symbol = dlsym(handle, "u_charDirection") else { return nil }
        return unsafeBitCast(symbol, to: CharDirectionFunction.self)
    }()

    static func layoutDirection(for text: String) -> LayoutDirection {
        firstStrongDirection(in: text) == .rightToLeft ? .rightToLeft : .leftToRight
    }

    static func layoutDirection(forMarkdown text: String) -> LayoutDirection {
        if let visible = try? AttributedString(markdown: text) {
            return layoutDirection(for: String(visible.characters))
        }
        return layoutDirection(for: text)
    }

    private enum StrongDirection {
        case leftToRight
        case rightToLeft
    }

    private static func firstStrongDirection(in text: String) -> StrongDirection {
        for scalar in text.unicodeScalars {
            if let icuCharDirection {
                switch icuCharDirection(scalar.value) {
                case 0:
                    return .leftToRight
                case 1, 13:
                    return .rightToLeft
                default:
                    continue
                }
            } else if let direction = fallbackDirection(for: scalar) {
                return direction
            }
        }
        return .leftToRight
    }

    private static func fallbackDirection(for scalar: Unicode.Scalar) -> StrongDirection? {
        switch scalar.value {
        case 0x200E:
            return .leftToRight
        case 0x061C, 0x200F:
            return .rightToLeft
        default:
            break
        }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .letterNumber:
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFB4F, 0xFB50...0xFDFF, 0xFE70...0xFEFF,
                 0x10840...0x10BAF, 0x10D00...0x10D3F, 0x10E80...0x10EBF, 0x10F00...0x10F6F,
                 0x1E800...0x1E8DF, 0x1E900...0x1E95F, 0x1EE00...0x1EEFF:
                return .rightToLeft
            default:
                return .leftToRight
            }
        default:
            return nil
        }
    }
}
