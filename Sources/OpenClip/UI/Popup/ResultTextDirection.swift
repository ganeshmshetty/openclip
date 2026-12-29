// ResultTextDirection.swift
// OpenClip
//
// Choose a base layout direction for result-card text from its first strong character, like
// HTML's dir="auto". The card chrome stays left-to-right because the app UI is not localized RTL.

import SwiftUI

enum ResultTextDirection {
    static func layoutDirection(for text: String) -> LayoutDirection {
        firstStrongDirection(in: text) == .rightToLeft ? .rightToLeft : .leftToRight
    }

    private enum StrongDirection {
        case leftToRight
        case rightToLeft
    }

    private static func firstStrongDirection(in text: String) -> StrongDirection {
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                return isRightToLeftScript(scalar) ? .rightToLeft : .leftToRight
            default:
                continue
            }
        }
        return .leftToRight
    }

    private static func isRightToLeftScript(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0590...0x05FF, // Hebrew
             0x0600...0x06FF, // Arabic
             0x0700...0x074F, // Syriac
             0x0750...0x077F, // Arabic Supplement
             0x0780...0x07BF, // Thaana
             0x07C0...0x07FF, // NKo
             0x0800...0x083F, // Samaritan
             0x0840...0x085F, // Mandaic
             0x0860...0x086F, // Syriac Supplement
             0x0870...0x089F, // Arabic Extended-B
             0x08A0...0x08FF, // Arabic Extended-A
             0xFB1D...0xFB4F, // Hebrew presentation forms
             0xFB50...0xFDFF, // Arabic presentation forms A
             0xFE70...0xFEFF, // Arabic presentation forms B
             0x10840...0x1085F, // Imperial Aramaic
             0x10860...0x1087F, // Palmyrene
             0x10880...0x108AF, // Nabataean
             0x108E0...0x108FF, // Hatran
             0x10900...0x1091F, // Phoenician
             0x10920...0x1093F, // Lydian
             0x10980...0x1099F, // Meroitic Hieroglyphs
             0x109A0...0x109FF, // Meroitic Cursive
             0x10A60...0x10A7F, // Old South Arabian
             0x10A80...0x10A9F, // Old North Arabian
             0x10AC0...0x10AFF, // Manichaean
             0x10B00...0x10B3F, // Avestan
             0x10B40...0x10B5F, // Inscriptional Parthian
             0x10B60...0x10B7F, // Inscriptional Pahlavi
             0x10B80...0x10BAF, // Psalter Pahlavi
             0x10D00...0x10D3F, // Hanifi Rohingya
             0x10E80...0x10EBF, // Yezidi
             0x10F00...0x10F2F, // Old Sogdian
             0x10F30...0x10F6F, // Sogdian
             0x1E800...0x1E8DF, // Mende Kikakui
             0x1E900...0x1E95F, // Adlam
             0x1EE00...0x1EEFF: // Arabic Mathematical Alphabetic Symbols
            return true
        default:
            return false
        }
    }
}
