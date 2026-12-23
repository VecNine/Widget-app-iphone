import Foundation
import HubCore
import TransitDomain

/// Krakow implementation of `TransitCityProvider` (`StopCatalogProviding & LiveDepartureProviding`).
/// Composes `KrakowSQLiteRepository` + `KrakowLiveFeedClient` + `DepartureMergeEngine` cleanly.
public final class KrakowTransitProvider: TransitCityProvider, Sendable {
    public let city: TransitCity = .krakow

    private let repository: KrakowSQLiteRepository
    private let liveClient: KrakowLiveFeedClient
    private let mergeEngine: DepartureMergeEngine

    public init(
        repository: KrakowSQLiteRepository,
        liveClient: KrakowLiveFeedClient,
        mergeEngine: DepartureMergeEngine = DepartureMergeEngine()
    ) {
        self.repository = repository
        self.liveClient = liveClient
        self.mergeEngine = mergeEngine
    }

    /// Convenience factory locating `krakow_transit.sqlite` from a bundle or explicit path.
    public convenience init(
        databasePath: String,
        httpClient: any HTTPClient,
        dateProvider: any DateProviding = SystemDateProvider()
    ) throws {
        let db = try SQLiteReadOnlyDatabase(path: databasePath)
        let repo = KrakowSQLiteRepository(database: db)
        let liveClient = KrakowLiveFeedClient(httpClient: httpClient, dateProvider: dateProvider)
        self.init(repository: repo, liveClient: liveClient)
    }

    public func databaseMetadata() -> [String: String] {
        (try? repository.metadata()) ?? [:]
    }

    // MARK: - StopCatalogProviding

    public func searchStops(
        query: String,
        modeFilter: TransportMode?,
        limit: Int
    ) async throws -> [TransitStop] {
        try repository.searchStops(query: query, modeFilter: modeFilter, limit: limit)
    }

    public func stop(byID stopID: String) async throws -> TransitStop? {
        try repository.stop(byID: stopID)
    }

    public func availableLines(forStopID stopID: String) async throws -> [TransitLine] {
        try repository.availableLines(forStopID: stopID)
    }

    // MARK: - LiveDepartureProviding

    public func fetchDepartures(
        for slots: [MonitoredStopSlot],
        at referenceDate: Date,
        limitPerSlot: Int
    ) async throws -> [StopDepartureBoard] {
        guard !slots.isEmpty else { return [] }

        // 1. Query SQLite for candidate scheduled trips per slot (< 2 ms)
        var candidatesBySlot: [UUID: [ScheduledDepartureCandidate]] = [:]
        var neededFeeds: Set<KrakowFeed> = []
        var tripIDsByFeed: [KrakowFeed: Set<String>] = [:]

        for slot in slots {
            let candidates = try repository.scheduledCandidates(
                stopUID: slot.stopID,
                activeLines: slot.activeLines,
                referenceDate: referenceDate
            )
            candidatesBySlot[slot.id] = candidates
            for candidate in candidates {
                neededFeeds.insert(candidate.feed)
                tripIDsByFeed[candidate.feed, default: []].insert(candidate.tripID)
            }
        }

        // 2. Selectively fetch ONLY the GTFS-RT feeds needed for the user's active lines!
        let liveFeeds = await liveClient.fetchFeeds(neededFeeds, tripIDsByFeed: tripIDsByFeed)

        // 3. Merge live predictions with static timetable per slot
        return slots.map { slot in
            let candidates = candidatesBySlot[slot.id] ?? []
            let merged = mergeEngine.merge(
                candidates: candidates,
                liveFeeds: liveFeeds,
                referenceDate: referenceDate,
                limit: limitPerSlot
            )
            return StopDepartureBoard(
                slot: slot,
                departures: merged.departures,
                fetchedAt: referenceDate,
                usedLiveFeed: merged.usedLiveFeed
            )
        }
    }

    public func nextScheduledDeparture(
        for slots: [MonitoredStopSlot],
        after referenceDate: Date
    ) async throws -> Date? {
        var earliest: Date?
        for slot in slots {
            if let candidate = try repository.earliestScheduledDeparture(
                stopUID: slot.stopID,
                activeLines: slot.activeLines,
                after: referenceDate
            ) {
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
