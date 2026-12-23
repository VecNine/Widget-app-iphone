import Foundation
import HubCore
import TransitDomain
import WidgetKit

/// Single timeline snapshot rendered by `TransitStopsWidget`.
struct TransitWidgetEntry: TimelineEntry {
    let date: Date
    let isModuleActive: Bool
    let boards: [StopDepartureBoard]
    let maxDeparturesPerStop: Int
    let refreshSpinCount: Int
}

/// Battery-aware WidgetKit `TimelineProvider`:
/// - When module is Inactive -> returns `.never` with 0 network requests to ZTP.
/// - During daytime service -> generates 1-minute countdown entries for 15 min without network,
///   then schedules a single network reload after 15 minutes.
/// - During night quiet hours -> sleeps until 15 min before the first morning bus/tram.
struct TransitStopsTimelineProvider: TimelineProvider {
    private let container: WidgetContainer

    init(container: WidgetContainer = WidgetContainer()) {
        self.container = container
    }

    func placeholder(in context: Context) -> TransitWidgetEntry {
        Self.sampleEntry(now: container.dateProvider.now)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (TransitWidgetEntry) -> Void) {
        if context.isPreview {
            completion(Self.sampleEntry(now: container.dateProvider.now))
            return
        }

        let container = self.container
        Task {
            let entry = await Self.buildCurrentEntry(container: container)
            completion(entry)
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<TransitWidgetEntry>) -> Void) {
        let container = self.container
        Task {
            let now = container.dateProvider.now
            let config = (try? await container.configStore.load()) ?? HubConfiguration()
            let isModuleActive = config.isModuleActive(.transit, defaultValue: true)
            let transitConfig = config.transitConfig

            let spinCount = WidgetRefreshSignal.currentSpinCount()

            guard isModuleActive, !transitConfig.slots.isEmpty else {
                let entry = TransitWidgetEntry(
                    date: now,
                    isModuleActive: isModuleActive,
                    boards: [],
                    maxDeparturesPerStop: transitConfig.maxDeparturesPerStop,
                    refreshSpinCount: spinCount
                )
                completion(Timeline(entries: [entry], policy: .never))
                return
            }

            // Fetch a small buffer (+4) so minute-by-minute local timeline entries stay filled
            // even after the first bus departs during the 15-minute window!
            let boards = await container.departureService.fetchBoards(
                for: transitConfig.slots,
                at: now,
                limitPerSlot: transitConfig.maxDeparturesPerStop + 4
            )

            let hasUpcoming = boards.contains { !$0.upcomingDepartures(at: now, limit: 1).isEmpty }
            let nextFuture: Date? = hasUpcoming
                ? nil
                : await container.departureService.nextScheduledDeparture(
                    for: transitConfig.slots,
                    after: now
                )

            let plan = container.policyCalculator.makePlan(
                isModuleActive: isModuleActive,
                slots: transitConfig.slots,
                boards: boards,
                nextFutureScheduledDeparture: nextFuture,
                now: now
            )

            let entries = plan.entryDates.map { entryDate in
                TransitWidgetEntry(
                    date: entryDate,
                    isModuleActive: isModuleActive,
                    boards: boards,
                    maxDeparturesPerStop: transitConfig.maxDeparturesPerStop,
                    refreshSpinCount: spinCount
                )
            }

            let reloadPolicy: TimelineReloadPolicy
            if let nextReload = plan.nextNetworkReloadDate {
                reloadPolicy = .after(nextReload)
            } else {
                reloadPolicy = .never
            }

            completion(Timeline(entries: entries, policy: reloadPolicy))
        }
    }

    private static func buildCurrentEntry(container: WidgetContainer) async -> TransitWidgetEntry {
        let now = container.dateProvider.now
        let config = (try? await container.configStore.load()) ?? HubConfiguration()
        let isModuleActive = config.isModuleActive(.transit, defaultValue: true)
        let transitConfig = config.transitConfig

        let spinCount = WidgetRefreshSignal.currentSpinCount()

        guard isModuleActive, !transitConfig.slots.isEmpty else {
            return TransitWidgetEntry(
                date: now,
                isModuleActive: isModuleActive,
                boards: [],
                maxDeparturesPerStop: transitConfig.maxDeparturesPerStop,
                refreshSpinCount: spinCount
            )
        }

        let boards = await container.departureService.fetchBoards(
            for: transitConfig.slots,
            at: now,
            limitPerSlot: transitConfig.maxDeparturesPerStop
        )
        return TransitWidgetEntry(
            date: now,
            isModuleActive: isModuleActive,
            boards: boards,
            maxDeparturesPerStop: transitConfig.maxDeparturesPerStop,
            refreshSpinCount: spinCount
        )
    }

    static func sampleEntry(now: Date) -> TransitWidgetEntry {
        let slot1 = MonitoredStopSlot(
            cityID: TransitCity.krakow.id,
            stopID: "bus:646-09",
            stopName: "Bieżanowska 09",
            shortLabel: "Bieżanowska 09",
            transportMode: .bus,
            directionHint: "Nowy Bieżanów Południe",
            sourceFeeds: ["A"],
            activeLines: ["173", "179"]
        )
        let slot2 = MonitoredStopSlot(
            cityID: TransitCity.krakow.id,
            stopID: "tram:802-01",
            stopName: "Rondo Mogilskie 01",
            shortLabel: "R. Mogilskie 01",
            transportMode: .tram,
            directionHint: "Bronowice Małe",
            sourceFeeds: ["T"],
            activeLines: ["4", "52"]
        )

        let board1 = StopDepartureBoard(
            slot: slot1,
            departures: [
                TransitDeparture(
                    id: "s1",
                    lineCode: "173",
                    transportMode: .bus,
                    headsign: "Nowy Bieżanów",
                    scheduledTime: now.addingTimeInterval(3 * 60),
                    expectedTime: now.addingTimeInterval(3 * 60),
                    isLive: true
                ),
                TransitDeparture(
                    id: "s2",
                    lineCode: "179",
                    transportMode: .bus,
                    headsign: "Kurdwanów",
                    scheduledTime: now.addingTimeInterval(11 * 60),
                    expectedTime: now.addingTimeInterval(11 * 60),
                    isLive: true
                ),
                TransitDeparture(
                    id: "s3",
                    lineCode: "173",
                    transportMode: .bus,
                    headsign: "Nowy Bieżanów",
                    scheduledTime: now.addingTimeInterval(19 * 60),
                    expectedTime: now.addingTimeInterval(19 * 60),
                    isLive: false
                ),
            ],
            fetchedAt: now,
            usedLiveFeed: true
        )

        let board2 = StopDepartureBoard(
            slot: slot2,
            departures: [
                TransitDeparture(
                    id: "s4",
                    lineCode: "4",
                    transportMode: .tram,
                    headsign: "Bronowice Małe",
                    scheduledTime: now.addingTimeInterval(2 * 60),
                    expectedTime: now.addingTimeInterval(2 * 60),
                    isLive: true
                ),
                TransitDeparture(
                    id: "s5",
                    lineCode: "52",
                    transportMode: .tram,
                    headsign: "Czerwone Maki",
                    scheduledTime: now.addingTimeInterval(7 * 60),
                    expectedTime: now.addingTimeInterval(7 * 60),
                    isLive: true
                ),
                TransitDeparture(
                    id: "s6",
                    lineCode: "4",
                    transportMode: .tram,
                    headsign: "Bronowice Małe",
                    scheduledTime: now.addingTimeInterval(14 * 60),
                    expectedTime: now.addingTimeInterval(14 * 60),
                    isLive: false
                ),
            ],
            fetchedAt: now,
            usedLiveFeed: true
        )

        return TransitWidgetEntry(
            date: now,
            isModuleActive: true,
            boards: [board1, board2],
            maxDeparturesPerStop: 3,
            refreshSpinCount: 0
        )
    }
}
