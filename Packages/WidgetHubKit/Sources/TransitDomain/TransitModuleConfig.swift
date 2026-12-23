import Foundation
import HubCore

/// Configuration of a single monitored stop slot (up to 2 slots in the Stops module).
public struct MonitoredStopSlot: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var cityID: String
    public var stopID: String
    public var stopName: String
    public var shortLabel: String
    public var transportMode: TransportMode
    public var directionHint: String
    public var sourceFeeds: [String]
    /// Active line codes selected by the user (e.g. ["173", "179"]).
    /// Only departures matching these lines are displayed on the widget.
    public var activeLines: [String]

    public init(
        id: UUID = UUID(),
        cityID: String,
        stopID: String,
        stopName: String,
        shortLabel: String? = nil,
        transportMode: TransportMode,
        directionHint: String = "",
        sourceFeeds: [String] = [],
        activeLines: [String] = []
    ) {
        self.id = id
        self.cityID = cityID
        self.stopID = stopID
        self.stopName = stopName
        self.shortLabel = shortLabel?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? (shortLabel ?? stopName)
            : stopName
        self.transportMode = transportMode
        self.directionHint = directionHint
        self.sourceFeeds = sourceFeeds
        self.activeLines = activeLines
    }

    public init(from stop: TransitStop, activeLines: [String]) {
        self.init(
            cityID: stop.cityID,
            stopID: stop.id,
            stopName: stop.name,
            shortLabel: stop.defaultShortLabel,
            transportMode: stop.transportMode,
            directionHint: stop.directionHint,
            sourceFeeds: stop.sourceFeeds,
            activeLines: activeLines
        )
    }

    /// Label rendered on the left column of the widget.
    public var widgetLabel: String {
        let trimmed = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? stopName : trimmed
    }
}

/// Persistent configuration for the "Przystanki" (Stops) widget module.
public struct TransitModuleConfig: Equatable, Codable, Sendable {
    public static let maxSlots = 2
    public static let defaultMaxDeparturesPerStop = 3

    public var slots: [MonitoredStopSlot]
    public var maxDeparturesPerStop: Int

    public init(
        slots: [MonitoredStopSlot] = [],
        maxDeparturesPerStop: Int = TransitModuleConfig.defaultMaxDeparturesPerStop
    ) {
        self.slots = Array(slots.prefix(Self.maxSlots))
        self.maxDeparturesPerStop = max(1, min(3, maxDeparturesPerStop))
    }

    public mutating func upsertSlot(_ slot: MonitoredStopSlot, at index: Int) {
        if index < slots.count {
            slots[index] = slot
        } else if slots.count < Self.maxSlots {
            slots.append(slot)
        }
    }

    public mutating func removeSlot(at index: Int) {
        guard slots.indices.contains(index) else { return }
        slots.remove(at: index)
    }
}

/// Result board for a single monitored stop slot rendered in the app preview or widget.
public struct StopDepartureBoard: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID { slot.id }
    public let slot: MonitoredStopSlot
    public let departures: [TransitDeparture]
    public let fetchedAt: Date
    public let usedLiveFeed: Bool
    public let errorMessage: String?

    public init(
        slot: MonitoredStopSlot,
        departures: [TransitDeparture],
        fetchedAt: Date,
        usedLiveFeed: Bool,
        errorMessage: String? = nil
    ) {
        self.slot = slot
        self.departures = departures
        self.fetchedAt = fetchedAt
        self.usedLiveFeed = usedLiveFeed
        self.errorMessage = errorMessage
    }

    /// Returns a view of this board filtered to departures that haven't passed yet at `referenceDate`.
    public func upcomingDepartures(at referenceDate: Date, limit: Int) -> [TransitDeparture] {
        let cutoff = referenceDate.addingTimeInterval(-30)
        return Array(
            departures
                .filter { $0.expectedTime >= cutoff }
                .prefix(limit)
        )
    }
}

public extension HubConfiguration {
    var transitConfig: TransitModuleConfig {
        moduleConfig(for: .transit, as: TransitModuleConfig.self) ?? TransitModuleConfig()
    }

    mutating func setTransitConfig(_ config: TransitModuleConfig) throws {
        try setModuleConfig(config, for: .transit)
    }
}
