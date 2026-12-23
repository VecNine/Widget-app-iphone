import HubCore
import SwiftUI
import TransitDomain
import TransitUI

/// Control Panel for the "Przystanki" module:
/// - Live widget preview (auto-refreshes every 30s ONLY while in foreground).
/// - Configure up to 2 monitored stops and select active lines per stop (e.g. only 173 & 179).
struct TransitControlPanelView: View {
    let container: AppContainer
    let hubViewModel: HubViewModel

    @State private var viewModel: TransitControlPanelViewModel
    @State private var pickerTargetSlotIndex: Int?
    @State private var refreshSpinTurns: Double = 0
    @Environment(\.scenePhase) private var scenePhase

    init(container: AppContainer, hubViewModel: HubViewModel) {
        self.container = container
        self.hubViewModel = hubViewModel
        _viewModel = State(
            initialValue: TransitControlPanelViewModel(container: container, hubViewModel: hubViewModel)
        )
    }

    var body: some View {
        List {
            previewSection

            ForEach(Array(viewModel.transitConfig.slots.enumerated()), id: \.element.id) { index, slot in
                slotSection(slot: slot, index: index)
            }

            if viewModel.canAddAnotherSlot {
                Section {
                    Button {
                        pickerTargetSlotIndex = viewModel.transitConfig.slots.count
                    } label: {
                        Label(
                            viewModel.transitConfig.slots.isEmpty
                                ? "Dodaj pierwszy przystanek"
                                : "Dodaj drugi przystanek",
                            systemImage: "plus.circle.fill"
                        )
                        .font(.body.weight(.semibold))
                    }
                } footer: {
                    Text("Na jednym widgecie możesz wyświetlać jednocześnie do \(TransitModuleConfig.maxSlots) przystanków.")
                }
            }
        }
        .navigationTitle("Przystanki")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await viewModel.refreshPreview()
        }
        .sheet(isPresented: Binding(
            get: { pickerTargetSlotIndex != nil },
            set: { if !$0 { pickerTargetSlotIndex = nil } }
        )) {
            if let slotIndex = pickerTargetSlotIndex {
                StopPickerSheet(registry: container.transitRegistry) { selectedStop in
                    pickerTargetSlotIndex = nil
                    Task {
                        await viewModel.selectStop(selectedStop, forSlotIndex: slotIndex)
                    }
                }
            }
        }
        .task {
            await viewModel.loadAllLinesForConfiguredSlots()
            await viewModel.refreshPreview()
        }
        // Foreground-only 30-second live refresh loop (stops automatically when app leaves foreground).
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                await viewModel.refreshPreview()
            }
        }
    }

    private var previewSection: some View {
        Section {
            TransitWidgetCardView(
                isModuleActive: viewModel.isModuleActive,
                boards: viewModel.previewBoards,
                referenceDate: viewModel.previewReferenceDate,
                maxDeparturesPerStop: viewModel.transitConfig.maxDeparturesPerStop
            ) {
                Button {
                    withAnimation(.easeOut(duration: 0.75)) {
                        refreshSpinTurns += 1
                    }
                    Task { await viewModel.refreshPreview() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(viewModel.isRefreshingPreview ? Color.indigo : .secondary)
                        .rotationEffect(.degrees(refreshSpinTurns * 360))
                        .padding(4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Odśwież podgląd")
            }
            .padding(14)
            .frame(height: 158)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
        } header: {
            Text("Podgląd widgetu (LIVE)")
        } footer: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6, height: 6)
                    Text("Czerwona kropka = czas rzeczywisty GPS (ZTP). Brak kropki = rozkład jazdy.")
                }
                Text("Ostatnie odświeżenie: \(viewModel.previewReferenceDate.formatted(date: .omitted, time: .standard))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.caption2)
        }
    }

    private func slotSection(slot: MonitoredStopSlot, index: Int) -> some View {
        let lines = uniqueLines(forStopID: slot.stopID)
        let activeSet = Set(slot.activeLines)

        return Section {
            // Stop header + Change/Remove actions
            HStack(spacing: 10) {
                Image(systemName: slot.transportMode.systemImage)
                    .foregroundStyle(slot.transportMode == .tram ? .blue : .indigo)
                    .font(.title3)

                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.stopName)
                        .font(.headline)
                    if !slot.directionHint.isEmpty {
                        Text("kier. \(slot.directionHint)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button("Zmień") {
                    pickerTargetSlotIndex = index
                }
                .font(.subheadline.weight(.medium))
            }

            // Custom short label displayed on the left side of the widget
            HStack {
                Text("Nazwa na widgecie")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                TextField(
                    slot.stopName,
                    text: Binding(
                        get: { slot.shortLabel },
                        set: { viewModel.updateShortLabel($0, forSlotIndex: index) }
                    )
                )
                .multilineTextAlignment(.trailing)
                .font(.subheadline.weight(.medium))
            }

            // Selectable active lines grid
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Aktywne linie (\(slot.activeLines.count)/\(lines.count))")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Button("Wszystkie") {
                        Task { await viewModel.selectAllLines(forSlotIndex: index) }
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)

                    Text("·")
                        .foregroundStyle(.tertiary)

                    Button("Wyczyść") {
                        Task { await viewModel.clearAllLines(forSlotIndex: index) }
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }

                if lines.isEmpty {
                    Text("Ładowanie linii przystanku...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 56), spacing: 8)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(lines) { line in
                            let isSelected = activeSet.contains(line.code)
                            Button {
                                Task { await viewModel.toggleLine(line.code, forSlotIndex: index) }
                            } label: {
                                Text(line.code)
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(isSelected ? .white : .primary)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? (line.transportMode == .tram ? Color.blue : Color.indigo)
                                                    : Color.secondary.opacity(0.14)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.vertical, 4)

            Button(role: .destructive) {
                Task { await viewModel.removeSlot(at: index) }
            } label: {
                Label("Usuń ten przystanek", systemImage: "trash")
                    .font(.subheadline)
            }
        } header: {
            Text("Przystanek \(index + 1) · \(slot.transportMode.shortLabel)")
        }
    }

    private func uniqueLines(forStopID stopID: String) -> [TransitLine] {
        let raw = viewModel.availableLinesByStopID[stopID] ?? []
        var seen: Set<String> = []
        return raw.filter { seen.insert($0.code).inserted }
    }
}
