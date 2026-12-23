import Foundation
import HubCore
import Observation
import TransitDomain

/// ViewModel driving the "Przystanki" Control Panel:
/// - Manages up to 2 monitored stops (`MonitoredStopSlot`).
/// - Loads available lines for each chosen stop so the user can activate only selected lines (e.g. 173, 179).
/// - Runs a foreground-only 30-second live refresh for the embedded widget preview.
@Observable
@MainActor
final class TransitControlPanelViewModel {
    private let container: AppContainer
    private let hubViewModel: HubViewModel

    private(set) var availableLinesByStopID: [String: [TransitLine]] = [:]
    private(set) var previewBoards: [StopDepartureBoard] = []
    private(set) var previewReferenceDate: Date = Date()
    private(set) var isRefreshingPreview = false

    var transitConfig: TransitModuleConfig {
        hubViewModel.configuration.transitConfig
    }

    var isModuleActive: Bool {
        hubViewModel.configuration.isModuleActive(.transit, defaultValue: true)
    }

    var canAddAnotherSlot: Bool {
        transitConfig.slots.count < TransitModuleConfig.maxSlots
    }

    init(container: AppContainer, hubViewModel: HubViewModel) {
        self.container = container
        self.hubViewModel = hubViewModel
    }

    func loadAllLinesForConfiguredSlots() async {
        for slot in transitConfig.slots {
            await loadLines(forStopID: slot.stopID, cityID: slot.cityID)
        }
    }

    func loadLines(forStopID stopID: String, cityID: String) async {
        guard let provider = container.transitRegistry.provider(forCityID: cityID) else { return }
        if let lines = try? await provider.availableLines(forStopID: stopID) {
            availableLinesByStopID[stopID] = lines
        }
    }

    func selectStop(_ stop: TransitStop, forSlotIndex index: Int) async {
        await loadLines(forStopID: stop.id, cityID: stop.cityID)
        let allLines = (availableLinesByStopID[stop.id] ?? []).map(\.code)
        // Deduplicate preserving natural order; preselect all initially so the user immediately sees buses
        // and can quickly narrow down (e.g. keep only 173 and 179).
        var seen: Set<String> = []
        let uniqueLineCodes = allLines.filter { seen.insert($0).inserted }

        let newSlot = MonitoredStopSlot(from: stop, activeLines: uniqueLineCodes)
        var updated = transitConfig
        updated.upsertSlot(newSlot, at: index)
        hubViewModel.updateTransitConfig(updated)
        await refreshPreview()
    }

    func removeSlot(at index: Int) async {
        var updated = transitConfig
        updated.removeSlot(at: index)
        hubViewModel.updateTransitConfig(updated)
        await refreshPreview()
    }

    func updateShortLabel(_ newLabel: String, forSlotIndex index: Int) {
        var updated = transitConfig
        guard updated.slots.indices.contains(index) else { return }
        updated.slots[index].shortLabel = newLabel
        hubViewModel.updateTransitConfig(updated)
    }

    func toggleLine(_ lineCode: String, forSlotIndex index: Int) async {
        var updated = transitConfig
        guard updated.slots.indices.contains(index) else { return }

        var current = updated.slots[index].activeLines
        if let existingIndex = current.firstIndex(of: lineCode) {
            current.remove(at: existingIndex)
        } else {
            current.append(lineCode)
            current.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        updated.slots[index].activeLines = current
        hubViewModel.updateTransitConfig(updated)
        await refreshPreview()
    }

    func selectAllLines(forSlotIndex index: Int) async {
        var updated = transitConfig
        guard updated.slots.indices.contains(index) else { return }
        let stopID = updated.slots[index].stopID
        var seen: Set<String> = []
        let all = (availableLinesByStopID[stopID] ?? [])
            .map(\.code)
            .filter { seen.insert($0).inserted }
        updated.slots[index].activeLines = all
        hubViewModel.updateTransitConfig(updated)
        await refreshPreview()
    }

    func clearAllLines(forSlotIndex index: Int) async {
        var updated = transitConfig
        guard updated.slots.indices.contains(index) else { return }
        updated.slots[index].activeLines = []
        hubViewModel.updateTransitConfig(updated)
        await refreshPreview()
    }

    func refreshPreview() async {
        let slots = transitConfig.slots
        let now = container.dateProvider.now
        previewReferenceDate = now

        guard !slots.isEmpty else {
            previewBoards = []
            return
        }

        isRefreshingPreview = true
        defer { isRefreshingPreview = false }

        previewBoards = await container.departureService.fetchBoards(
            for: slots,
            at: now,
            limitPerSlot: transitConfig.maxDeparturesPerStop
        )
    }
}
