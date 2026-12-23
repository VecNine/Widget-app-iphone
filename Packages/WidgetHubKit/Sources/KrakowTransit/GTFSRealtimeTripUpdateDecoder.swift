import Foundation

/// Schedule relationship values from `gtfs-realtime.proto` `TripDescriptor.ScheduleRelationship`.
public enum GTFSTripScheduleRelationship: Int, Sendable, Equatable {
    case scheduled = 0
    case added = 1
    case unscheduled = 2
    case canceled = 3
    case duplicated = 5
    case deleted = 6
}

/// Schedule relationship values from `gtfs-realtime.proto` `StopTimeUpdate.ScheduleRelationship`.
public enum GTFSStopScheduleRelationship: Int, Sendable, Equatable {
    case scheduled = 0
    case skipped = 1
    case noData = 2
    case unscheduled = 3
}

/// Decoded `StopTimeEvent` (arrival or departure prediction).
public struct GTFSStopTimeEvent: Sendable, Equatable {
    public let delaySeconds: Int?
    public let unixTimestamp: Int64?

    public init(delaySeconds: Int? = nil, unixTimestamp: Int64? = nil) {
        self.delaySeconds = delaySeconds
        self.unixTimestamp = unixTimestamp
    }

    /// True when the event carries either a real POSIX timestamp (> 0) or an explicit delay without a bogus 0 timestamp.
    public var hasValidPrediction: Bool {
        if let unixTimestamp, unixTimestamp > 0 {
            return true
        }
        return unixTimestamp == nil && delaySeconds != nil
    }
}

/// Decoded `StopTimeUpdate` entry for a stop along an active trip.
public struct GTFSStopTimeUpdate: Sendable, Equatable {
    public let stopSequence: Int?
    public let stopID: String?
    public let arrival: GTFSStopTimeEvent?
    public let departure: GTFSStopTimeEvent?
    public let scheduleRelationship: GTFSStopScheduleRelationship

    public init(
        stopSequence: Int? = nil,
        stopID: String? = nil,
        arrival: GTFSStopTimeEvent? = nil,
        departure: GTFSStopTimeEvent? = nil,
        scheduleRelationship: GTFSStopScheduleRelationship = .scheduled
    ) {
        self.stopSequence = stopSequence
        self.stopID = stopID
        self.arrival = arrival
        self.departure = departure
        self.scheduleRelationship = scheduleRelationship
    }

    /// Prefers arrival prediction with valid timestamp/delay, falling back to departure
    /// (ZTP Krakow encodes `arrival.time = 0` on origin stops where only `departure.time` is set).
    public var preferredEvent: GTFSStopTimeEvent? {
        if let arrival, arrival.hasValidPrediction {
            return arrival
        }
        if let departure, departure.hasValidPrediction {
            return departure
        }
        return arrival ?? departure
    }
}

/// Decoded `TripUpdate` relevant to departure calculation.
public struct GTFSTripUpdate: Sendable, Equatable {
    public let tripID: String
    public let routeID: String?
    public let startDate: String?
    public let scheduleRelationship: GTFSTripScheduleRelationship
    public let tripDelaySeconds: Int?
    public let timestamp: UInt64?
    public let stopTimeUpdates: [GTFSStopTimeUpdate]

    public init(
        tripID: String,
        routeID: String? = nil,
        startDate: String? = nil,
        scheduleRelationship: GTFSTripScheduleRelationship = .scheduled,
        tripDelaySeconds: Int? = nil,
        timestamp: UInt64? = nil,
        stopTimeUpdates: [GTFSStopTimeUpdate] = []
    ) {
        self.tripID = tripID
        self.routeID = routeID
        self.startDate = startDate
        self.scheduleRelationship = scheduleRelationship
        self.tripDelaySeconds = tripDelaySeconds
        self.timestamp = timestamp
        self.stopTimeUpdates = stopTimeUpdates
    }
}

/// Decoded GTFS-Realtime `FeedMessage` containing trip updates indexed by `trip_id`.
public struct GTFSRealtimeTripFeed: Sendable, Equatable {
    public let headerTimestamp: UInt64?
    public let updatesByTripID: [String: GTFSTripUpdate]

    public init(headerTimestamp: UInt64?, updatesByTripID: [String: GTFSTripUpdate]) {
        self.headerTimestamp = headerTimestamp
        self.updatesByTripID = updatesByTripID
    }
}

/// Memory-efficient decoder for `gtfs-realtime.proto` `TripUpdates_*.pb` feeds.
/// Supports optional `tripIDFilter` so the Widget Extension skips irrelevant city-wide trips
/// without allocating `StopTimeUpdate` arrays for them.
public struct GTFSRealtimeTripUpdateDecoder: Sendable {
    public init() {}

    public func decode(
        data: Data,
        tripIDFilter: Set<String>? = nil
    ) throws -> GTFSRealtimeTripFeed {
        var reader = ProtobufWireReader(data: data)
        var headerTimestamp: UInt64?
        var updatesByTripID: [String: GTFSTripUpdate] = [:]

        while let (fieldNumber, wireType) = try reader.nextTag() {
            switch (fieldNumber, wireType) {
            case (1, 2): // FeedMessage.header
                let slice = try reader.readLengthDelimitedSlice()
                headerTimestamp = try parseFeedHeaderTimestamp(slice)
            case (2, 2): // FeedMessage.entity
                let slice = try reader.readLengthDelimitedSlice()
                if let update = try parseFeedEntity(slice, tripIDFilter: tripIDFilter) {
                    updatesByTripID[update.tripID] = update
                }
            default:
                try reader.skipField(wireType: wireType)
            }
        }

        return GTFSRealtimeTripFeed(
            headerTimestamp: headerTimestamp,
            updatesByTripID: updatesByTripID
        )
    }

    private func parseFeedHeaderTimestamp(_ slice: ArraySlice<UInt8>) throws -> UInt64? {
        var reader = ProtobufWireReader(slice: slice)
        var timestamp: UInt64?
        while let (fieldNumber, wireType) = try reader.nextTag() {
            switch (fieldNumber, wireType) {
            case (3, 0): // FeedHeader.timestamp
                timestamp = try reader.readVarint()
            default:
                try reader.skipField(wireType: wireType)
            }
        }
        return timestamp
    }

    private func parseFeedEntity(
        _ slice: ArraySlice<UInt8>,
        tripIDFilter: Set<String>?
    ) throws -> GTFSTripUpdate? {
        var reader = ProtobufWireReader(slice: slice)
        var isDeleted = false
        var tripUpdateSlice: ArraySlice<UInt8>?

        while let (fieldNumber, wireType) = try reader.nextTag() {
            switch (fieldNumber, wireType) {
            case (2, 0): // FeedEntity.is_deleted
                isDeleted = try reader.readBool()
            case (3, 2): // FeedEntity.trip_update
                tripUpdateSlice = try reader.readLengthDelimitedSlice()
            default:
                try reader.skipField(wireType: wireType)
            }
        }

        guard !isDeleted, let tripUpdateSlice else { return nil }
        return try parseTripUpdate(tripUpdateSlice, tripIDFilter: tripIDFilter)
    }

    private func parseTripUpdate(
        _ slice: ArraySlice<UInt8>,
        tripIDFilter: Set<String>?
    ) throws -> GTFSTripUpdate? {
        var reader = ProtobufWireReader(slice: slice)
        var descriptor: ParsedTripDescriptor?
        var stopUpdates: [GTFSStopTimeUpdate] = []
        var deferredStopUpdateSlices: [ArraySlice<UInt8>] = []
        var timestamp: UInt64?
        var tripDelay: Int?

        while let (fieldNumber, wireType) = try reader.nextTag() {
            switch (fieldNumber, wireType) {
            case (1, 2): // TripUpdate.trip
                let tripSlice = try reader.readLengthDelimitedSlice()
                let parsed = try parseTripDescriptor(tripSlice)
                if let filter = tripIDFilter, !filter.contains(parsed.tripID) {
                    // Fast exit: skip entire TripUpdate without decoding stop_time_update entries.
                    return nil
                }
                descriptor = parsed
            case (2, 2): // TripUpdate.stop_time_update
                let stuSlice = try reader.readLengthDelimitedSlice()
                if descriptor != nil || tripIDFilter == nil {
                    stopUpdates.append(try parseStopTimeUpdate(stuSlice))
                } else {
                    // Protobuf allows fields in any wire order; defer until TripDescriptor arrives.
                    deferredStopUpdateSlices.append(stuSlice)
                }
            case (4, 0): // TripUpdate.timestamp
                timestamp = try reader.readVarint()
            case (5, 0): // TripUpdate.delay
                tripDelay = Int(try reader.readInt32())
            default:
                try reader.skipField(wireType: wireType)
            }
        }

        guard let descriptor, !descriptor.tripID.isEmpty else { return nil }
        if let filter = tripIDFilter, !filter.contains(descriptor.tripID) {
            return nil
        }
        for deferred in deferredStopUpdateSlices {
            stopUpdates.append(try parseStopTimeUpdate(deferred))
        }

        return GTFSTripUpdate(
            tripID: descriptor.tripID,
            routeID: descriptor.routeID,
            startDate: descriptor.startDate,
            scheduleRelationship: descriptor.scheduleRelationship,
            tripDelaySeconds: tripDelay,
            timestamp: timestamp,
            stopTimeUpdates: stopUpdates
        )
    }

    private struct ParsedTripDescriptor {
        var tripID: String = ""
        var startDate: String?
        var routeID: String?
        var scheduleRelationship: GTFSTripScheduleRelationship = .scheduled
    }

    private func parseTripDescriptor(_ slice: ArraySlice<UInt8>) throws -> ParsedTripDescriptor {
        var reader = ProtobufWireReader(slice: slice)
        var parsed = ParsedTripDescriptor()

        while let (fieldNumber, wireType) = try reader.nextTag() {
            switch (fieldNumber, wireType) {
            case (1, 2): // trip_id
                parsed.tripID = try reader.readString()
            case (3, 2): // start_date
                parsed.startDate = try reader.readString()
            case (4, 0): // schedule_relationship
                let raw = Int(try reader.readInt32())
                parsed.scheduleRelationship = GTFSTripScheduleRelationship(rawValue: raw) ?? .scheduled
            case (5, 2): // route_id
                parsed.routeID = try reader.readString()
            default:
                try reader.skipField(wireType: wireType)
            }
        }
        return parsed
    }

    private func parseStopTimeUpdate(_ slice: ArraySlice<UInt8>) throws -> GTFSStopTimeUpdate {
        var reader = ProtobufWireReader(slice: slice)
        var stopSequence: Int?
        var stopID: String?
        var arrival: GTFSStopTimeEvent?
        var departure: GTFSStopTimeEvent?
        var relationship: GTFSStopScheduleRelationship = .scheduled

        while let (fieldNumber, wireType) = try reader.nextTag() {
            switch (fieldNumber, wireType) {
            case (1, 0): // stop_sequence (uint32)
                stopSequence = Int(try reader.readUInt32())
            case (2, 2): // arrival (StopTimeEvent)
                arrival = try parseStopTimeEvent(try reader.readLengthDelimitedSlice())
            case (3, 2): // departure (StopTimeEvent)
                departure = try parseStopTimeEvent(try reader.readLengthDelimitedSlice())
            case (4, 2): // stop_id (string)
                stopID = try reader.readString()
            case (5, 0): // schedule_relationship (enum)
                let raw = Int(try reader.readInt32())
                relationship = GTFSStopScheduleRelationship(rawValue: raw) ?? .scheduled
            default:
                try reader.skipField(wireType: wireType)
            }
        }

        return GTFSStopTimeUpdate(
            stopSequence: stopSequence,
            stopID: stopID,
            arrival: arrival,
            departure: departure,
            scheduleRelationship: relationship
        )
    }

    private func parseStopTimeEvent(_ slice: ArraySlice<UInt8>) throws -> GTFSStopTimeEvent {
        var reader = ProtobufWireReader(slice: slice)
        var delay: Int?
        var timestamp: Int64?

        while let (fieldNumber, wireType) = try reader.nextTag() {
            switch (fieldNumber, wireType) {
            case (1, 0): // delay (int32)
                delay = Int(try reader.readInt32())
            case (2, 0): // time (int64)
                timestamp = try reader.readInt64()
            default:
                try reader.skipField(wireType: wireType)
            }
        }
        return GTFSStopTimeEvent(delaySeconds: delay, unixTimestamp: timestamp)
    }
}
