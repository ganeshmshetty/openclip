// AppIdentity.swift
// OpenSelectionCore
//
// Represents external application identity (bundle identifier, localized name, PID, executable path).
import Foundation

public struct AppIdentity: Sendable, Equatable, Hashable {
    public let bundleIdentifier: String?
    public let localizedName: String?
    public let processIdentifier: pid_t?
    public let executablePath: String?

    public init(
        bundleIdentifier: String? = nil,
        localizedName: String? = nil,
        processIdentifier: pid_t? = nil,
        executablePath: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.localizedName = localizedName
        self.processIdentifier = processIdentifier
        self.executablePath = executablePath
    }
}
