import Foundation
import TransitDomain

/// Official ZTP Krakow GTFS / GTFS-Realtime feed partitions.
public enum KrakowFeed: String, CaseIterable, Hashable, Codable, Sendable {
    /// Municipal MPK buses (includes lines 173, 179, etc.).
    case mpkBus = "A"
    /// Private operator Mobilis buses (includes lines 102, 129, 143, 152, 178, etc.).
    case mobilisBus = "M"
    /// MPK trams.
    case tram = "T"

    public var transportMode: TransportMode {
        switch self {
        case .mpkBus, .mobilisBus: return .bus
        case .tram: return .tram
        }
    }

    public var tripUpdatesURL: URL {
        // Static RFC-valid constant URLs
        let urlString: String
        switch self {
        case .mpkBus:
            urlString = "https://gtfs.ztp.krakow.pl/TripUpdates_A.pb"
        case .mobilisBus:
            urlString = "https://gtfs.ztp.krakow.pl/TripUpdates_M.pb"
        case .tram:
            urlString = "https://gtfs.ztp.krakow.pl/TripUpdates_T.pb"
        }
        guard let url = URL(string: urlString) else {
            preconditionFailure("Invalid static ZTP URL: \(urlString)")
        }
        return url
    }
}

/// Errors emitted by the Krakow transit data layer.
public enum KrakowTransitError: Error, LocalizedError, Sendable, Equatable {
    case databaseNotFound(String)
    case sqliteOpenFailed(String)
    case sqliteQueryFailed(String)
    case invalidProtobuf(String)

    public var errorDescription: String? {
        switch self {
        case .databaseNotFound(let path):
            return "Brak pliku bazy rozkładów Krakowa: \(path)"
        case .sqliteOpenFailed(let message):
            return "Nie udało się otworzyć bazy SQLite: \(message)"
        case .sqliteQueryFailed(let message):
            return "Błąd zapytania SQLite: \(message)"
        case .invalidProtobuf(let message):
            return "Błąd dekodowania danych LIVE GTFS-RT: \(message)"
        }
    }
}
