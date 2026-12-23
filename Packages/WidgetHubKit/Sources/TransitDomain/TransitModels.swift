import Foundation

/// Transport mode distinguishing bus poles from tram platforms (important in cities like Krakow).
public enum TransportMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case bus
    case tram

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .bus: return "Autobusy"
        case .tram: return "Tramwaje"
        }
    }

    public var shortLabel: String {
        switch self {
        case .bus: return "Bus"
        case .tram: return "Tram"
        }
    }

    public var systemImage: String {
        switch self {
        case .bus: return "bus.fill"
        case .tram: return "tram.fill"
        }
    }
}

/// Identifies a supported city transit network (Open/Closed: add cities without changing UI).
public struct TransitCity: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let supportsLiveData: Bool

    public init(id: String, name: String, supportsLiveData: Bool = true) {
        self.id = id
        self.name = name
        self.supportsLiveData = supportsLiveData
    }

    public static let krakow = TransitCity(id: "krakow", name: "Kraków", supportsLiveData: true)
}

/// City-agnostic model representing a single physical stop pole or tram platform.
public struct TransitStop: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let cityID: String
    public let name: String
    public let platformCode: String
    public let transportMode: TransportMode
    public let directionHint: String
    public let lineSummary: String
    public let sourceFeeds: [String]
    public let latitude: Double?
    public let longitude: Double?

    public init(
        id: String,
        cityID: String,
        name: String,
        platformCode: String,
        transportMode: TransportMode,
        directionHint: String,
        lineSummary: String,
        sourceFeeds: [String],
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.id = id
        self.cityID = cityID
        self.name = name
        self.platformCode = platformCode
        self.transportMode = transportMode
        self.directionHint = directionHint
        self.lineSummary = lineSummary
        self.sourceFeeds = sourceFeeds
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Generates a concise default label suitable for compact widget left columns.
    public var defaultShortLabel: String {
        if name.count <= 16 {
            return name
        }
        return name
            .replacingOccurrences(of: "Rondo ", with: "R. ")
            .replacingOccurrences(of: "Osiedle ", with: "Os. ")
            .replacingOccurrences(of: "Dworzec Główny", with: "Dw. Gł.")
            .replacingOccurrences(of: "Plac ", with: "Pl. ")
    }
}

/// Transit line serving a specific stop pole/platform.
public struct TransitLine: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let code: String
    public let transportMode: TransportMode
    public let feedCode: String
    public let headsigns: String

    public init(
        id: String? = nil,
        code: String,
        transportMode: TransportMode,
        feedCode: String,
        headsigns: String
    ) {
        self.id = id ?? "\(feedCode):\(code)"
        self.code = code
        self.transportMode = transportMode
        self.feedCode = feedCode
        self.headsigns = headsigns
    }
}

/// Single upcoming vehicle departure at a monitored stop.
public struct TransitDeparture: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let lineCode: String
    public let transportMode: TransportMode
    public let headsign: String
    public let scheduledTime: Date
    public let expectedTime: Date
    public let delaySeconds: Int
    public let isLive: Bool

    public init(
        id: String,
        lineCode: String,
        transportMode: TransportMode,
        headsign: String,
        scheduledTime: Date,
        expectedTime: Date,
        delaySeconds: Int = 0,
        isLive: Bool
    ) {
        self.id = id
        self.lineCode = lineCode
        self.transportMode = transportMode
        self.headsign = headsign
        self.scheduledTime = scheduledTime
        self.expectedTime = expectedTime
        self.delaySeconds = delaySeconds
        self.isLive = isLive
    }

    /// Whole minutes remaining until departure (clamped to >= 0).
    public func minutesUntil(from referenceDate: Date) -> Int {
        let seconds = expectedTime.timeIntervalSince(referenceDate)
        guard seconds > 0 else { return 0 }
        return Int(floor(seconds / 60.0))
    }

    /// Human-readable countdown label displayed above the line number on the widget.
    public func countdownLabel(from referenceDate: Date) -> String {
        let mins = minutesUntil(from: referenceDate)
        if mins <= 0 {
            return "<1 min"
        }
        if mins >= 60 {
            let hours = mins / 60
            let rem = mins % 60
            return rem == 0 ? "\(hours)h" : "\(hours)h \(rem)m"
        }
        return "\(mins) min"
    }
}
