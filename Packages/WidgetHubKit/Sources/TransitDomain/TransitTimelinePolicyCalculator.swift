import Foundation

/// Battery-aware WidgetKit timeline schedule produced by `TransitTimelinePolicyCalculator`.
public struct TransitTimelinePlan: Equatable, Sendable {
    /// Timestamps at which WidgetKit should re-render the cached departure list (0 network calls!).
    public let entryDates: [Date]
    /// Next timestamp when WidgetKit should wake up to perform a network fetch.
    /// `nil` maps to `TimelineReloadPolicy.never` (e.g. module inactive or no stops configured).
    public let nextNetworkReloadDate: Date?

    public init(entryDates: [Date], nextNetworkReloadDate: Date?) {
        self.entryDates = entryDates
        self.nextNetworkReloadDate = nextNetworkReloadDate
    }
}

/// Single-responsibility calculator for battery-friendly WidgetKit refresh intervals:
/// - Inactive module or no configured stops -> 0 network wakeups (`.never`).
/// - Active daytime with upcoming departures -> 1-minute local countdown entries for 15 minutes
///   with a single network refresh after 15 minutes (stays comfortably inside iOS's daily budget).
/// - Night quiet hours (no departures within the next 45 min) -> sleeps until 15 min before
///   the earliest morning departure (0% overnight battery usage).
public struct TransitTimelinePolicyCalculator: Sendable {
    public let daytimeReloadInterval: TimeInterval
    public let leadTimeBeforeFirstDeparture: TimeInterval
    public let maxQuietSleepInterval: TimeInterval

    public init(
        daytimeReloadInterval: TimeInterval = 15 * 60,
        leadTimeBeforeFirstDeparture: TimeInterval = 15 * 60,
        maxQuietSleepInterval: TimeInterval = 6 * 3600
    ) {
        self.daytimeReloadInterval = daytimeReloadInterval
        self.leadTimeBeforeFirstDeparture = leadTimeBeforeFirstDeparture
        self.maxQuietSleepInterval = maxQuietSleepInterval
    }

    public func makePlan(
        isModuleActive: Bool,
        slots: [MonitoredStopSlot],
        boards: [StopDepartureBoard],
        nextFutureScheduledDeparture: Date?,
        now: Date
    ) -> TransitTimelinePlan {
        guard isModuleActive, !slots.isEmpty else {
            return TransitTimelinePlan(entryDates: [now], nextNetworkReloadDate: nil)
        }

        let activeSlotsWithLines = slots.filter { !$0.activeLines.isEmpty }
        guard !activeSlotsWithLines.isEmpty else {
            return TransitTimelinePlan(entryDates: [now], nextNetworkReloadDate: nil)
        }

        let upcomingDepartures = boards.flatMap { $0.upcomingDepartures(at: now, limit: 12) }

        if upcomingDepartures.isEmpty {
            // Night quiet hours / no service right now: sleep until 15 min before the next trip.
            let nextReload: Date
            if let nextDeparture = nextFutureScheduledDeparture {
                let wakeTarget = nextDeparture.addingTimeInterval(-leadTimeBeforeFirstDeparture)
                let minWake = now.addingTimeInterval(daytimeReloadInterval)
                let maxWake = now.addingTimeInterval(maxQuietSleepInterval)
                nextReload = min(max(wakeTarget, minWake), maxWake)
            } else {
                nextReload = now.addingTimeInterval(60 * 60)
            }
            return TransitTimelinePlan(entryDates: [now], nextNetworkReloadDate: nextReload)
        }

        // Generate 1-minute local entries across the 15-minute window so countdown minutes tick down
        // cleanly and departed vehicles disappear without triggering any network activity.
        let minuteStepCount = max(1, Int(daytimeReloadInterval / 60))
        var entryDates: [Date] = [now]

        let calendar = Calendar.current
        let nextWholeMinute = calendar.nextDate(
            after: now,
            matching: DateComponents(second: 0),
            matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(60)

        for offset in 0..<minuteStepCount {
            let tick = nextWholeMinute.addingTimeInterval(Double(offset) * 60)
            if tick.timeIntervalSince(now) <= daytimeReloadInterval {
                entryDates.append(tick)
            }
        }

        let reloadDate = now.addingTimeInterval(daytimeReloadInterval)
        return TransitTimelinePlan(entryDates: entryDates, nextNetworkReloadDate: reloadDate)
    }
}
