// RichTextCoding.swift
// Core
//
// Byte-faithful bridging between pasteboard RTF Data and OpenClip's String representation.
import Foundation

public enum RichTextCoding: Sendable {
    public static func string(from data: Data) -> String? {
        String(data: data, encoding: .isoLatin1)
    }

    public static func data(from string: String) -> Data? {
        if string.unicodeScalars.allSatisfy({ $0.value <= 0xFF }), let latin1 = string.data(using: .isoLatin1) {
            return latin1
        }
        return string.data(using: .utf8)
    }
}
