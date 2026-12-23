import HubCore
import SwiftUI

/// Entry screen displaying all registered widget modules with Active/Inactive status.
/// Clicking a module opens its dedicated Control Panel via a pluggable module router.
struct ModuleListView: View {
    let container: AppContainer
    @Bindable var viewModel: HubViewModel

    @State private var showingSyncSettings = false

    var body: some View {
        NavigationStack {
            List {
                if let dbError = container.krakowDatabaseError {
                    Section {
                        Label(dbError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                if let syncError = viewModel.lastSyncError {
                    Section {
                        Label(syncError, systemImage: "icloud.slash")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    ForEach(viewModel.modules) { module in
                        ModuleRowView(
                            module: module,
                            summary: viewModel.summary(for: module),
                            isActive: Binding(
                                get: { viewModel.isModuleActive(module) },
                                set: { viewModel.setModuleActive($0, for: module) }
                            ),
                            destination: {
                                moduleControlPanel(for: module)
                            }
                        )
                    }
                } header: {
                    Text("Moduły widgetów")
                } footer: {
                    Text("Wyłączony moduł nie wykonuje żadnych zapytań sieciowych w widgecie, oszczędzając baterię.")
                }

                Section("Status synchronizacji") {
                    Button {
                        showingSyncSettings = true
                    } label: {
                        HStack {
                            let configured = SyncCredentialsResolver.currentCredentials() != nil
                            Image(systemName: configured ? "checkmark.icloud.fill" : "internaldrive")
                                .foregroundStyle(configured ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(configured ? "Cloudflare Worker (aktywny)" : "Tryb lokalny (tylko aplikacja)")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(configured ? "Panel steruje widgetem na iPhonie" : "Skonfiguruj Worker, aby synchronizować widget bez App Groups")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .navigationTitle("WidgetNineHub")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSyncSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Ustawienia synchronizacji i bazy")
                }
            }
            .sheet(isPresented: $showingSyncSettings) {
                SyncSettingsView(container: container, hubViewModel: viewModel)
            }
            .task {
                await viewModel.loadConfiguration()
            }
        }
    }

    /// Pluggable control-panel router (Open/Closed: add new module cases here).
    @ViewBuilder
    private func moduleControlPanel(for module: WidgetModuleDescriptor) -> some View {
        switch module.id {
        case .transit:
            TransitControlPanelView(container: container, hubViewModel: viewModel)
        default:
            ContentUnavailableView(
                module.title,
                systemImage: module.systemImage,
                description: Text("Panel kontroli dla tego modułu nie jest jeszcze dostępny.")
            )
        }
    }
}

private struct ModuleRowView<Destination: View>: View {
    let module: WidgetModuleDescriptor
    let summary: String
    @Binding var isActive: Bool
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(destination: destination) {
                HStack(spacing: 12) {
                    Image(systemName: module.systemImage)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isActive ? Color.indigo : Color.gray)
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(module.title)
                                .font(.headline)
                            statusBadge
                        }
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Toggle("", isOn: $isActive)
                .labelsHidden()
                .accessibilityLabel("Aktywuj moduł \(module.title)")
        }
        .padding(.vertical, 4)
    }

    private var statusBadge: some View {
        Text(isActive ? "Active" : "Inactive")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(isActive ? .green : .secondary)
            .background(
                Capsule()
                    .fill(isActive ? Color.green.opacity(0.15) : Color.secondary.opacity(0.15))
            )
    }
}
