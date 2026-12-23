import Foundation
import TransitDomain

/// Candidate static departure loaded from SQLite before merging with GTFS-RT live updates.
public struct ScheduledDepartureCandidate: Sendable, Equatable {
    public let feed: KrakowFeed
    public let tripID: String
    public let lineCode: String
    public let transportMode: TransportMode
    public let headsign: String
    public let stopSequence: Int
    public let rawStopIDs: Set<String>
    public let scheduledTime: Date

    public init(
        feed: KrakowFeed,
        tripID: String,
        lineCode: String,
        transportMode: TransportMode,
        headsign: String,
        stopSequence: Int,
        rawStopIDs: Set<String>,
        scheduledTime: Date
    ) {
        self.feed = feed
        self.tripID = tripID
        self.lineCode = lineCode
        self.transportMode = transportMode
        self.headsign = headsign
        self.stopSequence = stopSequence
        self.rawStopIDs = rawStopIDs
        self.scheduledTime = scheduledTime
    }
}

/// Pure, deterministic engine merging static SQLite timetable candidates with live GTFS-RT updates.
/// Single Responsibility: no networking, no SQLite I/O.
public struct DepartureMergeEngine: Sendable {
    /// Vehicles whose expected departure passed more than 30 seconds ago are hidden.
    public let departedGracePeriod: TimeInterval

    public init(departedGracePeriod: TimeInterval = 30) {
        self.departedGracePeriod = departedGracePeriod
    }

    public func merge(
        candidates: [ScheduledDepartureCandidate],
        liveFeeds: [KrakowFeed: GTFSRealtimeTripFeed],
        referenceDate: Date,
        limit: Int
    ) -> (departures: [TransitDeparture], usedLiveFeed: Bool) {
        let cutoff = referenceDate.addingTimeInterval(-departedGracePeriod)
        var merged: [TransitDeparture] = []
        var anyLiveMatched = false

        for candidate in candidates {
            let liveUpdate = liveFeeds[candidate.feed]?.updatesByTripID[candidate.tripID]

            if let liveUpdate {
                if liveUpdate.scheduleRelationship == .canceled || liveUpdate.scheduleRelationship == .deleted {
                    continue
                }
                if let resolved = resolveLiveTiming(for: candidate, update: liveUpdate) {
                    if resolved.isSkipped {
                        continue
                    }
                    if resolved.expectedTime >= cutoff {
                        anyLiveMatched = true
                        merged.append(
                            TransitDeparture(
                                id: "\(candidate.feed.rawValue):\(candidate.tripID):\(candidate.stopSequence)",
                                lineCode: candidate.lineCode,
                                transportMode: candidate.transportMode,
                                headsign: candidate.headsign,
                                scheduledTime: candidate.scheduledTime,
                                expectedTime: resolved.expectedTime,
                                delaySeconds: resolved.delaySeconds,
                                isLive: true
                            )
                        )
                    }
                    continue
                }
            }

            // Fallback to scheduled static departure (no red live dot)
            if candidate.scheduledTime >= cutoff {
                merged.append(
                    TransitDeparture(
                        id: "\(candidate.feed.rawValue):\(candidate.tripID):\(candidate.stopSequence)",
                        lineCode: candidate.lineCode,
                        transportMode: candidate.transportMode,
                        headsign: candidate.headsign,
                        scheduledTime: candidate.scheduledTime,
                        expectedTime: candidate.scheduledTime,
                        delaySeconds: 0,
                        isLive: false
                    )
                )
            }
        }

        merged.sort { lhs, rhs in
            if lhs.expectedTime != rhs.expectedTime {
                return lhs.expectedTime < rhs.expectedTime
            }
            return lhs.lineCode.localizedStandardCompare(rhs.lineCode) == .orderedAscending
        }

        let limited = Array(merged.prefix(max(0, limit)))
        return (limited, anyLiveMatched)
    }

    private struct LiveResolution {
        let isSkipped: Bool
        let expectedTime: Date
        let delaySeconds: Int
    }

    private func resolveLiveTiming(
        for candidate: ScheduledDepartureCandidate,
        update: GTFSTripUpdate
    ) -> LiveResolution? {
        // 1. Exact stop match by stop_sequence or raw stop_id
        let exactMatch = update.stopTimeUpdates.first { stu in
            if let seq = stu.stopSequence, seq == candidate.stopSequence {
                return true
            }
            if let stopID = stu.stopID, candidate.rawStopIDs.contains(stopID) {
                return true
            }
            return false
        }

        if let exactMatch {
            if exactMatch.scheduleRelationship == .skipped {
                return LiveResolution(isSkipped: true, expectedTime: candidate.scheduledTime, delaySeconds: 0)
            }
            if exactMatch.scheduleRelationship == .noData {
                return nil
            }
            if let event = exactMatch.preferredEvent {
                return resolveEvent(event, scheduledTime: candidate.scheduledTime)
            }
        }

        // 2. GTFS-RT delay propagation from the latest preceding StopTimeUpdate along the trip
        let preceding = update.stopTimeUpdates
            .filter { stu in
                guard stu.scheduleRelationship == .scheduled, let seq = stu.stopSequence else {
                    return false
                }
                return seq < candidate.stopSequence && stu.preferredEvent?.delaySeconds != nil
            }
            .max { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }

        if let propagatedDelay = preceding?.preferredEvent?.delaySeconds {
            let expected = candidate.scheduledTime.addingTimeInterval(TimeInterval(propagatedDelay))
            return LiveResolution(isSkipped: false, expectedTime: expected, delaySeconds: propagatedDelay)
        }

        // 3. Trip-level delay fallback (TripUpdate.delay)
        if let tripDelay = update.tripDelaySeconds {
            let expected = candidate.scheduledTime.addingTimeInterval(TimeInterval(tripDelay))
            return LiveResolution(isSkipped: false, expectedTime: expected, delaySeconds: tripDelay)
        }

        return nil
    }

    private func resolveEvent(_ event: GTFSStopTimeEvent, scheduledTime: Date) -> LiveResolution? {
        if let unix = event.unixTimestamp, unix > 0 {
            let expected = Date(timeIntervalSince1970: TimeInterval(unix))
            let delay = event.delaySeconds ?? Int(expected.timeIntervalSince(scheduledTime).rounded())
            return LiveResolution(isSkipped: false, expectedTime: expected, delaySeconds: delay)
        }
        if let delay = event.delaySeconds {
            let expected = scheduledTime.addingTimeInterval(TimeInterval(delay))
            return LiveResolution(isSkipped: false, expectedTime: expected, delaySeconds: delay)
        }
        return nil
    }
}
