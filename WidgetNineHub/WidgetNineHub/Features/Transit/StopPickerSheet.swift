import SwiftUI
import TransitDomain

/// Multi-city stop search sheet separating bus poles and tram platforms cleanly.
struct StopPickerSheet: View {
    let registry: TransitProviderRegistry
    let onSelect: (TransitStop) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedCityID: String
    @State private var query = ""
    @State private var modeFilter: ModeFilter = .all
    @State private var results: [TransitStop] = []
    @State private var isSearching = false

    enum ModeFilter: String, CaseIterable, Identifiable {
        case all = "Wszystkie"
        case bus = "Autobusy"
        case tram = "Tramwaje"

        var id: String { rawValue }

        var transportMode: TransportMode? {
            switch self {
            case .all: return nil
            case .bus: return .bus
            case .tram: return .tram
            }
        }
    }

    init(registry: TransitProviderRegistry, onSelect: @escaping (TransitStop) -> Void) {
        self.registry = registry
        self.onSelect = onSelect
        _selectedCityID = State(initialValue: registry.cities.first?.id ?? TransitCity.krakow.id)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    if registry.cities.count > 1 {
                        Picker("Miasto", selection: $selectedCityID) {
                            ForEach(registry.cities) { city in
                                Text(city.name).tag(city.id)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    Picker("Typ przystanku", selection: $modeFilter) {
                        ForEach(ModeFilter.allCases) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                List {
                    if results.isEmpty && !isSearching {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ForEach(results) { stop in
                            Button {
                                onSelect(stop)
                            } label: {
                                StopResultRow(stop: stop)
                            }
                            .tint(.primary)
                        }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("Wybierz przystanek")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Nazwa przystanku lub linia (np. 173)"
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Anuluj") { dismiss() }
                }
            }
            .task(id: "\(selectedCityID)|\(modeFilter.rawValue)|\(query)") {
                await performSearch()
            }
        }
    }

    private func performSearch() async {
        guard let provider = registry.provider(forCityID: selectedCityID) else {
            results = []
            return
        }
        isSearching = true
        defer { isSearching = false }
        results = (try? await provider.searchStops(
            query: query,
            modeFilter: modeFilter.transportMode,
            limit: 60
        )) ?? []
    }
}

private struct StopResultRow: View {
    let stop: TransitStop

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: stop.transportMode.systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(stop.transportMode == .tram ? Color.blue : Color.indigo)
                )
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(stop.name)
                    .font(.body.weight(.semibold))

                if !stop.directionHint.isEmpty {
                    Text("kier. \(stop.directionHint)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !stop.lineSummary.isEmpty {
                    Text(stop.lineSummary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.indigo)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
