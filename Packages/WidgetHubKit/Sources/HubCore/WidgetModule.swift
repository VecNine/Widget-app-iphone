import Foundation

/// Unique identifier for a pluggable widget module (e.g. "transit", future "weather", "habits").
public struct WidgetModuleID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public static let transit = WidgetModuleID(rawValue: "transit")
}

/// Static metadata describing a widget module shown on the main Hub list.
/// Conforms to Open/Closed Principle: adding new widget modules requires only registering
/// a new descriptor without modifying existing core screens.
public struct WidgetModuleDescriptor: Identifiable, Hashable, Sendable {
    public let id: WidgetModuleID
    public let title: String
    public let subtitle: String
    public let systemImage: String
    public let defaultActive: Bool

    public init(
        id: WidgetModuleID,
        title: String,
        subtitle: String,
        systemImage: String,
        defaultActive: Bool = true
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.defaultActive = defaultActive
    }
}

/// Registry holding all installed widget modules in display order.
public struct ModuleRegistry: Sendable {
    public let modules: [WidgetModuleDescriptor]

    public init(modules: [WidgetModuleDescriptor]) {
        self.modules = modules
    }

    public func descriptor(for id: WidgetModuleID) -> WidgetModuleDescriptor? {
        modules.first { $0.id == id }
    }
}

/// Versioned root configuration shared between the main app and Widget Extension.
/// Each module stores its own payload under `moduleConfigs[moduleID.rawValue]`, keeping
/// `HubCore` completely decoupled from module-specific types.
public struct HubConfiguration: Equatable, Codable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var activeModules: [String: Bool]
    public var moduleConfigs: [String: JSONValue]

    public init(
        schemaVersion: Int = HubConfiguration.currentSchemaVersion,
        activeModules: [String: Bool] = [WidgetModuleID.transit.rawValue: true],
        moduleConfigs: [String: JSONValue] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.activeModules = activeModules
        self.moduleConfigs = moduleConfigs
    }

    public func isModuleActive(_ id: WidgetModuleID, defaultValue: Bool = true) -> Bool {
        activeModules[id.rawValue] ?? defaultValue
    }

    public mutating func setModuleActive(_ active: Bool, for id: WidgetModuleID) {
        activeModules[id.rawValue] = active
    }

    public func moduleConfig<T: Decodable>(for id: WidgetModuleID, as type: T.Type) -> T? {
        guard let raw = moduleConfigs[id.rawValue] else { return nil }
        return try? raw.decode(as: type)
    }

    public mutating func setModuleConfig<T: Encodable>(_ value: T, for id: WidgetModuleID) throws {
        moduleConfigs[id.rawValue] = try JSONValue.fromEncodable(value)
    }
}
