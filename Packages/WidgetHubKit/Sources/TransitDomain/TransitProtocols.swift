import Foundation

/// ISP Protocol 1: Searching stops and listing lines serving a stop (used by the Control Panel).
public protocol StopCatalogProviding: Sendable {
    var city: TransitCity { get }

    func searchStops(
        query: String,
        modeFilter: TransportMode?,
        limit: Int
    ) async throws -> [TransitStop]

    func stop(byID stopID: String) async throws -> TransitStop?

    func availableLines(forStopID stopID: String) async throws -> [TransitLine]
}

/// ISP Protocol 2: Fetching upcoming scheduled + live departures (used by Widget & App preview).
public protocol LiveDepartureProviding: Sendable {
    var city: TransitCity { get }

    func fetchDepartures(
        for slots: [MonitoredStopSlot],
        at referenceDate: Date,
        limitPerSlot: Int
    ) async throws -> [StopDepartureBoard]

    /// Finds the earliest future scheduled departure across the given slots after `referenceDate`.
    /// Used by `TransitTimelinePolicyCalculator` to put the widget to sleep during night quiet hours.
    func nextScheduledDeparture(
        for slots: [MonitoredStopSlot],
        after referenceDate: Date
    ) async throws -> Date?
}

/// Combined city provider contract (Liskov-substitutable across cities with completely different APIs).
public typealias TransitCityProvider = StopCatalogProviding & LiveDepartureProviding

/// Open/Closed registry holding all configured city transit providers.
/// Adding a new city (e.g. Warsaw REST API) requires only registering a new provider instance here.
public struct TransitProviderRegistry: Sendable {
    private let providersByCityID: [String: any TransitCityProvider]
    public let cities: [TransitCity]

    public init(providers: [any TransitCityProvider]) {
        var map: [String: any TransitCityProvider] = [:]
        var orderedCities: [TransitCity] = []
        for provider in providers {
            map[provider.city.id] = provider
            orderedCities.append(provider.city)
        }
        self.providersByCityID = map
        self.cities = orderedCities
    }

    public func provider(forCityID cityID: String) -> (any TransitCityProvider)? {
        providersByCityID[cityID]
    }
}

/// Coordinates multi-city departure fetching across slots that may belong to different cities.
public struct MultiCityDepartureService: Sendable {
    private let registry: TransitProviderRegistry

    public init(registry: TransitProviderRegistry) {
        self.registry = registry
    }

    public func fetchBoards(
        for slots: [MonitoredStopSlot],
        at referenceDate: Date,
        limitPerSlot: Int
    ) async -> [StopDepartureBoard] {
        guard !slots.isEmpty else { return [] }

        let grouped = Dictionary(grouping: slots, by: \.cityID)
        var boardsBySlotID: [UUID: StopDepartureBoard] = [:]

        await withTaskGroup(of: [StopDepartureBoard].self) { group in
            for (cityID, citySlots) in grouped {
                group.addTask {
                    guard let provider = registry.provider(forCityID: cityID) else {
                        return citySlots.map {
                            StopDepartureBoard(
                                slot: $0,
                                departures: [],
                                fetchedAt: referenceDate,
                                usedLiveFeed: false,
                                errorMessage: "Nieobsługiwane miasto: \(cityID)"
                            )
                        }
                    }
                    do {
                        return try await provider.fetchDepartures(
                            for: citySlots,
                            at: referenceDate,
                            limitPerSlot: limitPerSlot
                        )
                    } catch {
                        return citySlots.map {
                            StopDepartureBoard(
                                slot: $0,
                                departures: [],
                                fetchedAt: referenceDate,
                                usedLiveFeed: false,
                                errorMessage: error.localizedDescription
                            )
                        }
                    }
                }
            }

            for await cityBoards in group {
                for board in cityBoards {
                    boardsBySlotID[board.slot.id] = board
                }
            }
        }

        // Preserve user-configured slot order (Slot 1, Slot 2)
        return slots.compactMap { boardsBySlotID[$0.id] }
    }

    public func nextScheduledDeparture(
        for slots: [MonitoredStopSlot],
        after referenceDate: Date
    ) async -> Date? {
        let grouped = Dictionary(grouping: slots, by: \.cityID)
        var earliest: Date?
        for (cityID, citySlots) in grouped {
            guard let provider = registry.provider(forCityID: cityID) else { continue }
            if let candidate = try? await provider.nextScheduledDeparture(for: citySlots, after: referenceDate) {
                if let current = earliest {
                    earliest = min(current, candidate)
                } else {
                    earliest = candidate
                }
            }
        }
        return earliest
    }
}
