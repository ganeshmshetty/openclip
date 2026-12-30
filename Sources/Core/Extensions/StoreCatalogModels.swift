// StoreCatalogModels.swift
// OpenClip
//
// Static store artifact models: the catalog manifest and per-extension details files
// published by openclip-extensions. Pure Core — no AppKit/SwiftUI.
import Foundation

public enum ExtensionCatalogError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedSchemaVersion(found: Int, supported: Int)
    case emptyCatalog
    case missingDetailsPath(id: String)
    case invalidDetailsPath(id: String, path: String)
    case httpStatus(code: Int, url: URL?)
    case invalidCatalog(reason: String)
    case invalidDetails(id: String, reason: String)
    case cacheUnavailable(reason: String)
    case networkFailure(url: URL?, reason: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let found, let supported):
            return String(localized: "Unsupported extension store schema version \(found) (supported: \(supported)).")
        case .emptyCatalog:
            return String(localized: "The extension catalog is empty.")
        case .missingDetailsPath(let id):
            return String(localized: "Extension \(id) has no details path in the catalog.")
        case .invalidDetailsPath(let id, let path):
            return String(localized: "Extension \(id) has an invalid details path: \(path).")
        case .httpStatus(let code, let url):
            if let url {
                return String(localized: "Extension store request failed with HTTP \(code) for \(url.absoluteString).")
            }
            return String(localized: "Extension store request failed with HTTP \(code).")
        case .invalidCatalog(let reason):
            return String(localized: "The extension catalog could not be decoded: \(reason)")
        case .invalidDetails(let id, let reason):
            return String(localized: "Details for extension \(id) could not be decoded: \(reason)")
        case .cacheUnavailable(let reason):
            return String(localized: "Cached extension store data is unavailable: \(reason)")
        case .networkFailure(let url, let reason):
            if let url {
                return String(localized: "Extension store request failed for \(url.absoluteString): \(reason)")
            }
            return String(localized: "Extension store request failed: \(reason)")
        }
    }
}

enum StoreSchema {
    static let currentVersion = 1

    /// Rejects anything other than v1, including newer versions, so an incompatible shape
    /// fails with a descriptive error instead of silently decoding with missing semantics.
    static func validate(_ version: Int) throws {
        guard version == currentVersion else {
            throw ExtensionCatalogError.unsupportedSchemaVersion(found: version, supported: currentVersion)
        }
    }
}

/// Arbitrary JSON used for option defaults, whose wire type depends on the option kind.
public enum JSONValue: Sendable, Equatable {
    case string(String)
    case integer(Int)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Int.self) {
            self = .integer(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .number(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
            return
        }
        if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

public struct StoreCatalog: Sendable, Codable, Equatable {
    public static let supportedSchemaVersion = StoreSchema.currentVersion

    public let schemaVersion: Int
    public let generatedAt: String
    public let featured: [String]
    public let extensions: [ExtensionItem]

    public init(
        schemaVersion: Int = StoreCatalog.supportedSchemaVersion,
        generatedAt: String,
        featured: [String] = [],
        extensions: [ExtensionItem]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.featured = featured
        self.extensions = extensions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        try StoreSchema.validate(schemaVersion)
        self.schemaVersion = schemaVersion
        self.generatedAt = try container.decode(String.self, forKey: .generatedAt)
        self.featured = try container.decodeIfPresent([String].self, forKey: .featured) ?? []
        self.extensions = try container.decode([ExtensionItem].self, forKey: .extensions)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(generatedAt, forKey: .generatedAt)
        try container.encode(featured, forKey: .featured)
        try container.encode(extensions, forKey: .extensions)
    }

    public var generatedDate: Date? {
        ExtensionItem.parsePublishedAt(generatedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, featured, extensions
    }
}

public struct ExtensionDetails: Sendable, Codable, Equatable {
    public static let supportedSchemaVersion = StoreSchema.currentVersion

    public let schemaVersion: Int
    public let id: String
    public let name: String
    public let description: String
    public let author: String
    public let version: String
    public let minOpenClipVersion: String?
    public let actionType: String
    public let sourceURL: String?
    public let hasAuthoredReadme: Bool
    public let readmeMarkdown: String
    public let options: [ExtensionDetailOption]
    public let requirements: ExtensionRequirements?
    public let subActions: [ExtensionSubAction]
    public let files: [String]

    public init(
        schemaVersion: Int = ExtensionDetails.supportedSchemaVersion,
        id: String,
        name: String,
        description: String,
        author: String,
        version: String,
        minOpenClipVersion: String? = nil,
        actionType: String,
        sourceURL: String? = nil,
        hasAuthoredReadme: Bool = false,
        readmeMarkdown: String = "",
        options: [ExtensionDetailOption] = [],
        requirements: ExtensionRequirements? = nil,
        subActions: [ExtensionSubAction] = [],
        files: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.description = description
        self.author = author
        self.version = version
        self.minOpenClipVersion = minOpenClipVersion
        self.actionType = actionType
        self.sourceURL = sourceURL
        self.hasAuthoredReadme = hasAuthoredReadme
        self.readmeMarkdown = readmeMarkdown
        self.options = options
        self.requirements = requirements
        self.subActions = subActions
        self.files = files
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        try StoreSchema.validate(schemaVersion)
        self.schemaVersion = schemaVersion
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.description = try container.decode(String.self, forKey: .description)
        self.author = try container.decode(String.self, forKey: .author)
        self.version = try container.decode(String.self, forKey: .version)
        self.minOpenClipVersion = try container.decodeIfPresent(String.self, forKey: .minOpenClipVersion)
        self.actionType = try container.decode(String.self, forKey: .actionType)
        self.sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        self.hasAuthoredReadme = try container.decodeIfPresent(Bool.self, forKey: .hasAuthoredReadme) ?? false
        self.readmeMarkdown = try container.decodeIfPresent(String.self, forKey: .readmeMarkdown) ?? ""
        self.options = try container.decodeIfPresent([ExtensionDetailOption].self, forKey: .options) ?? []
        self.requirements = try container.decodeIfPresent(ExtensionRequirements.self, forKey: .requirements)
        self.subActions = try container.decodeIfPresent([ExtensionSubAction].self, forKey: .subActions) ?? []
        self.files = try container.decodeIfPresent([String].self, forKey: .files) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(description, forKey: .description)
        try container.encode(author, forKey: .author)
        try container.encode(version, forKey: .version)
        try container.encodeIfPresent(minOpenClipVersion, forKey: .minOpenClipVersion)
        try container.encode(actionType, forKey: .actionType)
        try container.encodeIfPresent(sourceURL, forKey: .sourceURL)
        try container.encode(hasAuthoredReadme, forKey: .hasAuthoredReadme)
        try container.encode(readmeMarkdown, forKey: .readmeMarkdown)
        try container.encode(options, forKey: .options)
        try container.encodeIfPresent(requirements, forKey: .requirements)
        try container.encode(subActions, forKey: .subActions)
        try container.encode(files, forKey: .files)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, description, author, version, minOpenClipVersion
        case actionType, sourceURL, hasAuthoredReadme, readmeMarkdown
        case options, requirements, subActions, files
    }
}

public struct ExtensionDetailOption: Sendable, Codable, Equatable {
    public let identifier: String
    public let label: String?
    public let type: String?
    /// Wire key `default`; arbitrary JSON because defaults follow the option type.
    public let defaultValue: JSONValue?
    public let values: [String]?
    public let description: String?

    public init(
        identifier: String,
        label: String? = nil,
        type: String? = nil,
        defaultValue: JSONValue? = nil,
        values: [String]? = nil,
        description: String? = nil
    ) {
        self.identifier = identifier
        self.label = label
        self.type = type
        self.defaultValue = defaultValue
        self.values = values
        self.description = description
    }

    private enum CodingKeys: String, CodingKey {
        case identifier, label, type, values, description
        case defaultValue = "default"
    }
}

public struct ExtensionRequirements: Sendable, Codable, Equatable {
    public let requiresSelection: Bool?
    public let requiresPasteTarget: Bool?
    public let input: String?
    public let regex: String?
    public let apps: [String]?
    public let appsMode: String?
    public let requiredOptions: [String]?

    public init(
        requiresSelection: Bool? = nil,
        requiresPasteTarget: Bool? = nil,
        input: String? = nil,
        regex: String? = nil,
        apps: [String]? = nil,
        appsMode: String? = nil,
        requiredOptions: [String]? = nil
    ) {
        self.requiresSelection = requiresSelection
        self.requiresPasteTarget = requiresPasteTarget
        self.input = input
        self.regex = regex
        self.apps = apps
        self.appsMode = appsMode
        self.requiredOptions = requiredOptions
    }
}

public struct ExtensionSubAction: Sendable, Codable, Equatable {
    public let id: String?
    public let title: String
    public let type: String
    public let icon: String?

    public init(id: String? = nil, title: String, type: String, icon: String? = nil) {
        self.id = id
        self.title = title
        self.type = type
        self.icon = icon
    }
}
