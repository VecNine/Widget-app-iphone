import Foundation
import TransitDomain

/// Read-only SQLite repository querying the compact `krakow_transit.sqlite` schedule database.
/// Handles Polish diacritic-insensitive search, GTFS calendar/calendar_dates resolution in
/// `Europe/Warsaw`, and after-midnight service-day trips (`departure_sec >= 86400`).
public final class KrakowSQLiteRepository: Sendable {
    private let database: SQLiteReadOnlyDatabase
    private let warsawTimeZone: TimeZone

    public init(database: SQLiteReadOnlyDatabase) {
        self.database = database
        self.warsawTimeZone = TimeZone(identifier: "Europe/Warsaw") ?? .current
    }

    /// Reads database metadata (e.g. `generated_at_iso`, `valid_until_yyyymmdd`).
    public func metadata() throws -> [String: String] {
        let rows = try database.query("SELECT key, value FROM metadata") { row in
            (row.string(0), row.string(1))
        }
        return Dictionary(uniqueKeysWithValues: rows)
    }

    /// Searches stops by Polish-normalized stop name or line number, optionally filtered by mode.
    public func searchStops(
        query: String,
        modeFilter: TransportMode?,
        limit: Int
    ) throws -> [TransitStop] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedQuery = Self.normalizePolish(trimmed)

        var conditions: [String] = []
        var bindings: [SQLiteBindValue] = []

        if let modeFilter {
            conditions.append("transport_mode = ?")
            bindings.append(.text(modeFilter.rawValue))
        }

        if !normalizedQuery.isEmpty {
            let pattern = "%\(normalizedQuery)%"
            conditions.append("(normalized_name LIKE ? OR LOWER(line_summary) LIKE ?)")
            bindings.append(.text(pattern))
            bindings.append(.text(pattern))
        }

        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let sql: String
        if !normalizedQuery.isEmpty {
            let prefixPattern = "\(normalizedQuery)%"
            bindings.append(.text(prefixPattern))
            bindings.append(.int(Int64(max(1, limit))))
            sql = """
                SELECT stop_uid, name, platform_code, transport_mode, direction_hint,
                       line_summary, source_feeds, lat, lon
                FROM stops
                \(whereClause)
                ORDER BY CASE WHEN normalized_name LIKE ? THEN 0 ELSE 1 END,
                         normalized_name ASC
                LIMIT ?
                """
        } else {
            bindings.append(.int(Int64(max(1, limit))))
            sql = """
                SELECT stop_uid, name, platform_code, transport_mode, direction_hint,
                       line_summary, source_feeds, lat, lon
                FROM stops
                \(whereClause)
                ORDER BY normalized_name ASC
                LIMIT ?
                """
        }

        return try database.query(sql, bindings: bindings, mapRow: Self.mapStopRow)
    }

    public func stop(byID stopUID: String) throws -> TransitStop? {
        let sql = """
            SELECT stop_uid, name, platform_code, transport_mode, direction_hint,
                   line_summary, source_feeds, lat, lon
            FROM stops
            WHERE stop_uid = ?
            LIMIT 1
            """
        return try database.query(sql, bindings: [.text(stopUID)], mapRow: Self.mapStopRow).first
    }

    public func availableLines(forStopID stopUID: String) throws -> [TransitLine] {
        let sql = """
            SELECT sl.line_code, sl.feed, sl.transport_mode, sl.headsigns
            FROM stop_lines sl
            JOIN stops s ON s.stop_pk = sl.stop_pk
            WHERE s.stop_uid = ?
            """
        let lines = try database.query(sql, bindings: [.text(stopUID)]) { row in
            TransitLine(
                code: row.string(0),
                transportMode: TransportMode(rawValue: row.string(2)) ?? .bus,
                feedCode: row.string(1),
                headsigns: row.string(3)
            )
        }
        return lines.sorted { lhs, rhs in
            lhs.code.localizedStandardCompare(rhs.code) == .orderedAscending
        }
    }

    /// Loads candidate scheduled departures for a stop within `[now - lookback, now + lookahead]`.
    /// Checks both today's service day and yesterday's service day (for night trips >= 24:00:00).
    public func scheduledCandidates(
        stopUID: String,
        activeLines: [String],
        referenceDate: Date,
        lookbackSeconds: Int = 20 * 60,
        lookaheadSeconds: Int = 120 * 60
    ) throws -> [ScheduledDepartureCandidate] {
        guard !activeLines.isEmpty else { return [] }
        guard let stopPK = try stopPrimaryKey(forStopUID: stopUID) else { return [] }

        let rawIDsByFeed = try rawStopIDsByFeed(forStopPK: stopPK)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = warsawTimeZone

        let todayDay = calendar.startOfDay(for: referenceDate)
        let yesterdayDay = calendar.date(byAdding: .day, value: -1, to: todayDay) ?? todayDay.addingTimeInterval(-86_400)

        var candidates: [ScheduledDepartureCandidate] = []
        for serviceDay in [yesterdayDay, todayDay] {
            let serviceMidnight = gtfsServiceMidnight(for: serviceDay, calendar: calendar)
            let secondsSinceServiceMidnight = Int(referenceDate.timeIntervalSince(serviceMidnight))
            let minSec = secondsSinceServiceMidnight - lookbackSeconds
            let maxSec = secondsSinceServiceMidnight + lookaheadSeconds

            // Skip yesterday unless we are in early morning hours where >= 24:00 trips exist
            if maxSec < 0 || (serviceDay == yesterdayDay && minSec > 32 * 3600) {
                continue
            }

            let activeServicePKs = try activeServicePKs(for: serviceDay, calendar: calendar)
            guard !activeServicePKs.isEmpty else { continue }

            let dayCandidates = try queryCandidates(
                stopPK: stopPK,
                servicePKs: activeServicePKs,
                activeLines: activeLines,
                minSec: max(0, minSec),
                maxSec: maxSec,
                serviceMidnight: serviceMidnight,
                rawIDsByFeed: rawIDsByFeed
            )
            candidates.append(contentsOf: dayCandidates)
        }

        return candidates.sorted { $0.scheduledTime < $1.scheduledTime }
    }

    /// Finds the earliest future scheduled departure across today and tomorrow for quiet-hours wakeup.
    public func earliestScheduledDeparture(
        stopUID: String,
        activeLines: [String],
        after referenceDate: Date
    ) throws -> Date? {
        guard !activeLines.isEmpty else { return nil }
        guard let stopPK = try stopPrimaryKey(forStopUID: stopUID) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = warsawTimeZone

        let today = calendar.startOfDay(for: referenceDate)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)

        for serviceDay in [today, tomorrow] {
            let activeServicePKs = try activeServicePKs(for: serviceDay, calendar: calendar)
            guard !activeServicePKs.isEmpty else { continue }

            let serviceMidnight = gtfsServiceMidnight(for: serviceDay, calendar: calendar)
            let minSec = max(0, Int(referenceDate.timeIntervalSince(serviceMidnight)))

            let servicePlaceholders = Array(repeating: "?", count: activeServicePKs.count).joined(separator: ",")
            let linePlaceholders = Array(repeating: "?", count: activeLines.count).joined(separator: ",")

            let sql = """
                SELECT MIN(st.departure_sec)
                FROM stop_times st
                JOIN trips t ON t.trip_pk = st.trip_pk
                WHERE st.stop_pk = ?
                  AND st.departure_sec >= ?
                  AND t.service_pk IN (\(servicePlaceholders))
                  AND t.line_code IN (\(linePlaceholders))
                """

            var bindings: [SQLiteBindValue] = [.int(Int64(stopPK)), .int(Int64(minSec))]
            bindings.append(contentsOf: activeServicePKs.map { .int(Int64($0)) })
            bindings.append(contentsOf: activeLines.map { .text($0) })

            let results = try database.query(sql, bindings: bindings) { row -> Int? in
                row.optionalInt(0)
            }
            if let earliestSec = results.first ?? nil {
                return serviceMidnight.addingTimeInterval(TimeInterval(earliestSec))
            }
        }
        return nil
    }

    // MARK: - Private helpers

    private func stopPrimaryKey(forStopUID stopUID: String) throws -> Int? {
        let rows = try database.query(
            "SELECT stop_pk FROM stops WHERE stop_uid = ? LIMIT 1",
            bindings: [.text(stopUID)]
        ) { $0.int(0) }
        return rows.first
    }

    private func rawStopIDsByFeed(forStopPK stopPK: Int) throws -> [KrakowFeed: Set<String>] {
        let rows = try database.query(
            "SELECT feed, raw_stop_id FROM stop_feed_refs WHERE stop_pk = ?",
            bindings: [.int(Int64(stopPK))]
        ) { (KrakowFeed(rawValue: $0.string(0)), $0.string(1)) }

        var map: [KrakowFeed: Set<String>] = [:]
        for (feed, rawID) in rows {
            if let feed {
                map[feed, default: []].insert(rawID)
            }
        }
        return map
    }

    /// Computes GTFS-spec service midnight (`noon - 12h`) to stay exact across DST transitions.
    private func gtfsServiceMidnight(for dayStart: Date, calendar: Calendar) -> Date {
        let comps = calendar.dateComponents([.year, .month, .day], from: dayStart)
        var noonComps = comps
        noonComps.hour = 12
        noonComps.minute = 0
        noonComps.second = 0
        if let noon = calendar.date(from: noonComps) {
            return noon.addingTimeInterval(-12 * 3600)
        }
        return dayStart
    }

    private func activeServicePKs(for dayStart: Date, calendar: Calendar) throws -> [Int] {
        let comps = calendar.dateComponents([.year, .month, .day, .weekday], from: dayStart)
        guard let year = comps.year, let month = comps.month, let day = comps.day, let weekday = comps.weekday else {
            return []
        }
        let dateInt = Int64(year * 10_000 + month * 100 + day)
        // Foundation weekday: 1=Sun, 2=Mon .. 7=Sat -> GTFS mask: bit 0=Mon .. bit 6=Sun
        let gtfsWeekdayIndex = (weekday + 5) % 7
        let weekdayBit = Int64(1 << gtfsWeekdayIndex)

        let regular = try database.query(
            """
            SELECT service_pk FROM services
            WHERE (weekday_mask & ?) != 0 AND start_date <= ? AND end_date >= ?
            """,
            bindings: [.int(weekdayBit), .int(dateInt), .int(dateInt)]
        ) { $0.int(0) }

        let exceptions = try database.query(
            "SELECT service_pk, exception_type FROM service_exceptions WHERE date = ?",
            bindings: [.int(dateInt)]
        ) { ($0.int(0), $0.int(1)) }

        var active = Set(regular)
        for (servicePK, excType) in exceptions {
            if excType == 1 {
                active.insert(servicePK)
            } else if excType == 2 {
                active.remove(servicePK)
            }
        }
        return Array(active)
    }

    private func queryCandidates(
        stopPK: Int,
        servicePKs: [Int],
        activeLines: [String],
        minSec: Int,
        maxSec: Int,
        serviceMidnight: Date,
        rawIDsByFeed: [KrakowFeed: Set<String>]
    ) throws -> [ScheduledDepartureCandidate] {
        let servicePlaceholders = Array(repeating: "?", count: servicePKs.count).joined(separator: ",")
        let linePlaceholders = Array(repeating: "?", count: activeLines.count).joined(separator: ",")

        let sql = """
            SELECT t.feed, t.trip_id, t.line_code, t.transport_mode, t.headsign,
                   st.stop_sequence, st.departure_sec
            FROM stop_times st
            JOIN trips t ON t.trip_pk = st.trip_pk
            WHERE st.stop_pk = ?
              AND st.departure_sec BETWEEN ? AND ?
              AND t.service_pk IN (\(servicePlaceholders))
              AND t.line_code IN (\(linePlaceholders))
            ORDER BY st.departure_sec ASC
            LIMIT 40
            """

        var bindings: [SQLiteBindValue] = [
            .int(Int64(stopPK)),
            .int(Int64(minSec)),
            .int(Int64(maxSec)),
        ]
        bindings.append(contentsOf: servicePKs.map { .int(Int64($0)) })
        bindings.append(contentsOf: activeLines.map { .text($0) })

        return try database.query(sql, bindings: bindings) { row -> ScheduledDepartureCandidate? in
            guard let feed = KrakowFeed(rawValue: row.string(0)) else { return nil }
            let mode = TransportMode(rawValue: row.string(3)) ?? feed.transportMode
            let depSec = row.int(6)
            return ScheduledDepartureCandidate(
                feed: feed,
                tripID: row.string(1),
                lineCode: row.string(2),
                transportMode: mode,
                headsign: row.string(4),
                stopSequence: row.int(5),
                rawStopIDs: rawIDsByFeed[feed] ?? [],
                scheduledTime: serviceMidnight.addingTimeInterval(TimeInterval(depSec))
            )
        }.compactMap { $0 }
    }

    private static func mapStopRow(_ row: SQLiteRow) -> TransitStop {
        let feedsRaw = row.string(6)
        let feeds = feedsRaw
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return TransitStop(
            id: row.string(0),
            cityID: TransitCity.krakow.id,
            name: row.string(1),
            platformCode: row.string(2),
            transportMode: TransportMode(rawValue: row.string(3)) ?? .bus,
            directionHint: row.string(4),
            lineSummary: row.string(5),
            sourceFeeds: feeds,
            latitude: row.optionalDouble(7),
            longitude: row.optionalDouble(8)
        )
    }

    /// Diacritics-folded lowercase Polish text matching the SQLite `normalized_name` column.
    public static func normalizePolish(_ text: String) -> String {
        let replaced = text
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "Ł", with: "L")
        return replaced
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl_PL"))
            .lowercased()
    }
}
