// ExtensionOption.swift
// OpenClip
//
// Defines configurable option specifications and value models for extension-provided actions.
// Supports string inputs, booleans, option pickers, and secure secret entries for extension configuration.
import Foundation

public enum ExtensionOptionType: String, Codable, Sendable {
    case string
    case boolean
    case multiple
    case secret
}

public struct ExtensionOptionChoice: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: String { value }
    public let value: String
    public let label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

public struct ExtensionOption: Identifiable, Codable, Sendable {
    public var id: String { identifier }
    public let identifier: String
    public let label: String
    public let type: ExtensionOptionType
    public let defaultValue: String?
    public let options: [String]? // For 'multiple' picker choices
    public let choices: [ExtensionOptionChoice]? // Optional localized value/label picker choices
    
    public init(
        identifier: String,
        label: String,
        type: ExtensionOptionType = .string,
        defaultValue: String? = nil,
        options: [String]? = nil,
        choices: [ExtensionOptionChoice]? = nil
    ) {
        self.identifier = identifier
        self.label = label
        self.type = type
        self.defaultValue = defaultValue
        self.options = options
        self.choices = choices
    }
    
    enum CodingKeys: String, CodingKey {
        case identifier
        case label
        case type
        case defaultValue = "default"
        case options
        case choices
    }
}
