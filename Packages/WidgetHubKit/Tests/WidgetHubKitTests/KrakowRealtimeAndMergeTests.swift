import Foundation
import Testing
@testable import HubCore
@testable import TransitDomain
@testable import KrakowTransit

/// Minimal Protobuf binary encoder helper for deterministic unit test fixtures.
private struct ProtobufTestEncoder {
    private(set) var bytes: [UInt8] = []

    mutating func writeVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            bytes.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        bytes.append(UInt8(v))
    }

    mutating func writeTag(fieldNumber: Int, wireType: Int) {
        writeVarint(UInt64((fieldNumber << 3) | wireType))
    }

    mutating func writeInt32(fieldNumber: Int, value: Int32) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        // Protobuf int32 negative values are encoded as 10-byte two's-complement 64-bit varints
        writeVarint(UInt64(bitPattern: Int64(value)))
    }

    mutating func writeInt64(fieldNumber: Int, value: Int64) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        writeVarint(UInt64(bitPattern: value))
    }

    mutating func writeUInt64(fieldNumber: Int, value: UInt64) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        writeVarint(value)
    }

    mutating func writeString(fieldNumber: Int, value: String) {
        let utf8 = Array(value.utf8)
        writeTag(fieldNumber: fieldNumber, wireType: 2)
        writeVarint(UInt64(utf8.count))
        bytes.append(contentsOf: utf8)
    }

    mutating func writeSubmessage(fieldNumber: Int, _ build: (inout ProtobufTestEncoder) -> Void) {
        var nested = ProtobufTestEncoder()
        build(&nested)
        writeTag(fieldNumber: fieldNumber, wireType: 2)
        writeVarint(UInt64(nested.bytes.count))
        bytes.append(contentsOf: nested.bytes)
    }
}

@Suite("GTFS-RT Protobuf & Departure Merge Tests")
struct KrakowRealtimeAndMergeTests {
    @Test("Decodes synthetic GTFS-RT protobuf with positive delay, negative delay, canceled trip, and tripIDFilter")
    func decodeSyntheticProtobuf() throws {
        var enc = ProtobufTestEncoder()
        enc.writeSubmessage(fieldNumber: 1) { header in
            header.writeString(fieldNumber: 1, value: "2.0")
            header.writeUInt64(fieldNumber: 3, value: 1_766_500_000)
        }
        // Entity 1: delayed +180s
        enc.writeSubmessage(fieldNumber: 2) { entity in
            entity.writeString(fieldNumber: 1, value: "e1")
            entity.writeSubmessage(fieldNumber: 3) { tu in
                tu.writeSubmessage(fieldNumber: 1) { td in
                    td.writeString(fieldNumber: 1, value: "trip_173")
                    td.writeString(fieldNumber: 5, value: "route_173")
                }
                tu.writeSubmessage(fieldNumber: 2) { stu in
                    stu.writeInt32(fieldNumber: 1, value: 12) // stop_sequence
                    stu.writeSubmessage(fieldNumber: 2) { arr in // arrival
                        arr.writeInt32(fieldNumber: 1, value: 180)
                    }
                    stu.writeString(fieldNumber: 4, value: "12988") // stop_id
                }
            }
        }
        // Entity 2: early -60s (tests negative two's-complement int32 varint!)
        enc.writeSubmessage(fieldNumber: 2) { entity in
            entity.writeString(fieldNumber: 1, value: "e2")
            entity.writeSubmessage(fieldNumber: 3) { tu in
                tu.writeSubmessage(fieldNumber: 1) { td in
                    td.writeString(fieldNumber: 1, value: "trip_179")
                }
                tu.writeSubmessage(fieldNumber: 2) { stu in
                    stu.writeInt32(fieldNumber: 1, value: 5) // stop_sequence
                    stu.writeSubmessage(fieldNumber: 2) { arr in // arrival
                        arr.writeInt32(fieldNumber: 1, value: -60)
                    }
                }
            }
        }
        // Entity 3: canceled trip (should be skipped when tripIDFilter excludes it)
        enc.writeSubmessage(fieldNumber: 2) { entity in
            entity.writeString(fieldNumber: 1, value: "e3")
            entity.writeSubmessage(fieldNumber: 3) { tu in
                tu.writeSubmessage(fieldNumber: 1) { td in
                    td.writeString(fieldNumber: 1, value: "trip_canceled")
                    td.writeInt32(fieldNumber: 4, value: 3) // CANCELED
                }
            }
        }

        let decoder = GTFSRealtimeTripUpdateDecoder()
        let full = try decoder.decode(data: Data(enc.bytes))
        #expect(full.headerTimestamp == 1_766_500_000)
        #expect(full.updatesByTripID.count == 3)
        #expect(full.updatesByTripID["trip_173"]?.stopTimeUpdates.first?.arrival?.delaySeconds == 180)
        #expect(full.updatesByTripID["trip_179"]?.stopTimeUpdates.first?.arrival?.delaySeconds == -60)
        #expect(full.updatesByTripID["trip_canceled"]?.scheduleRelationship == .canceled)

        let filtered = try decoder.decode(data: Data(enc.bytes), tripIDFilter: ["trip_173"])
        #expect(Set(filtered.updatesByTripID.keys) == ["trip_173"])
    }

    @Test("DepartureMergeEngine applies live delays, drops canceled trips, and falls back cleanly")
    func mergeLiveAndStatic() {
        let now = Date(timeIntervalSince1970: 1_766_500_000)
        let candidates = [
            // Scheduled 4 min ago, but delayed +8 min -> should still appear at +4 min LIVE!
            ScheduledDepartureCandidate(
                feed: .mpkBus,
                tripID: "t_delayed",
                lineCode: "173",
                transportMode: .bus,
                headsign: "Azory",
                stopSequence: 10,
                rawStopIDs: ["12988"],
                scheduledTime: now.addingTimeInterval(-4 * 60)
            ),
            // Canceled trip -> must be excluded
            ScheduledDepartureCandidate(
                feed: .mpkBus,
                tripID: "t_canceled",
                lineCode: "179",
                transportMode: .bus,
                headsign: "Dworzec",
                stopSequence: 10,
                rawStopIDs: ["12988"],
                scheduledTime: now.addingTimeInterval(2 * 60)
            ),
            // No live update -> fallback to static schedule with isLive == false
            ScheduledDepartureCandidate(
                feed: .mpkBus,
                tripID: "t_static_only",
                lineCode: "179",
                transportMode: .bus,
                headsign: "Dworzec",
                stopSequence: 10,
                rawStopIDs: ["12988"],
                scheduledTime: now.addingTimeInterval(9 * 60)
            ),
        ]

        let liveFeed = GTFSRealtimeTripFeed(
            headerTimestamp: UInt64(now.timeIntervalSince1970),
            updatesByTripID: [
                "t_delayed": GTFSTripUpdate(
                    tripID: "t_delayed",
                    stopTimeUpdates: [
                        GTFSStopTimeUpdate(
                            stopSequence: 10,
                            stopID: "12988",
                            arrival: GTFSStopTimeEvent(delaySeconds: 8 * 60)
                        ),
                    ]
                ),
                "t_canceled": GTFSTripUpdate(
                    tripID: "t_canceled",
                    scheduleRelationship: .canceled
                ),
            ]
        )

        let engine = DepartureMergeEngine()
        let result = engine.merge(
            candidates: candidates,
            liveFeeds: [.mpkBus: liveFeed],
            referenceDate: now,
            limit: 3
        )

        #expect(result.usedLiveFeed == true)
        #expect(result.departures.count == 2)
        #expect(result.departures[0].lineCode == "173")
        #expect(result.departures[0].isLive == true)
        #expect(result.departures[0].minutesUntil(from: now) == 4)
        #expect(result.departures[1].lineCode == "179")
        #expect(result.departures[1].isLive == false)
        #expect(result.departures[1].minutesUntil(from: now) == 9)
    }

    @Test("Decodes REAL ZTP Krakow TripUpdates_A/M/T.pb samples and queries REAL krakow_transit.sqlite")
    func verifyAgainstRealKrakowArtifactsIfPresent() async throws {
        // Locate repository root relative to this test source file
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // WidgetHubKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // WidgetHubKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root

        let decoder = GTFSRealtimeTripUpdateDecoder()
        for feed in KrakowFeed.allCases {
            let pbURL = repoRoot.appendingPathComponent("Tools/gtfs-builder/.cache/TripUpdates_\(feed.rawValue).pb")
            guard FileManager.default.fileExists(atPath: pbURL.path) else { continue }
            let data = try Data(contentsOf: pbURL)
            let decoded = try decoder.decode(data: data)
            #expect(decoded.headerTimestamp != nil)
            #expect(!decoded.updatesByTripID.isEmpty)
        }

        let dbURL = repoRoot.appendingPathComponent("WidgetNineHub/SharedResources/krakow_transit.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return }

        let db = try SQLiteReadOnlyDatabase(path: dbURL.path)
        let repo = KrakowSQLiteRepository(database: db)

        // Polish diacritic-insensitive bus search
        let busStops = try repo.searchStops(query: "biezanowska", modeFilter: .bus, limit: 20)
        #expect(!busStops.isEmpty)
        #expect(busStops.allSatisfy { $0.transportMode == .bus })
        let biez09 = busStops.first { $0.name == "Bieżanowska 09" }
        #expect(biez09 != nil)

        // Separate tram stops for Bieżanowska
        let tramStops = try repo.searchStops(query: "biezanowska", modeFilter: .tram, limit: 20)
        #expect(!tramStops.isEmpty)
        #expect(tramStops.allSatisfy { $0.transportMode == .tram })

        // Verify line 173 is available at Bieżanowska 09 and selective fetch only hits MPK feed A!
        if let stop = biez09 {
            let lines = try repo.availableLines(forStopID: stop.id)
            #expect(lines.contains { $0.code == "173" })

            let mockHTTP = MockHTTPClient { request in
                // Should ONLY ever request TripUpdates_A.pb for line 173 (not M or T!)
                #expect(request.url == KrakowFeed.mpkBus.tripUpdatesURL)
                let pbURL = repoRoot.appendingPathComponent("Tools/gtfs-builder/.cache/TripUpdates_A.pb")
                let body = (try? Data(contentsOf: pbURL)) ?? Data()
                return HTTPResponse(statusCode: 200, headers: [:], body: body)
            }
            let liveClient = KrakowLiveFeedClient(httpClient: mockHTTP)
            let provider = KrakowTransitProvider(repository: repo, liveClient: liveClient)

            let slot = MonitoredStopSlot(from: stop, activeLines: ["173"])
            let boards = try await provider.fetchDepartures(for: [slot], at: Date(), limitPerSlot: 3)
            #expect(boards.count == 1)
            #expect(mockHTTP.recordedRequests.count <= 1)
            if let req = mockHTTP.recordedRequests.first {
                #expect(req.url == KrakowFeed.mpkBus.tripUpdatesURL)
            }
        }
    }
}
