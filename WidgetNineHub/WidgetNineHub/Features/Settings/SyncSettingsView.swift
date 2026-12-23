import HubCore
import SwiftUI

/// Settings sheet displaying Krakow SQLite schedule metadata and Cloudflare Worker sync configuration.
struct SyncSettingsView: View {
    let container: AppContainer
    let hubViewModel: HubViewModel

    @Environment(\.dismiss) private var dismiss

    @State private var workerURL = ""
    @State private var apiToken = ""
    @State private var testStatusMessage: String?
    @State private var isTesting = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Synchronizacja aplikacji z widgetem (Cloudflare Worker)") {
                    if SyncCredentialsResolver.hasBundledBuildCredentials() {
                        Label("Wykryto konfigurację z Config.local.xcconfig (wspólna dla apki i widgetu).", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text("Aby widget na fizycznym iPhonie (darmowe Apple ID) widział zmiany z apki, wpisz adres i token Workera w pliku Config.local.xcconfig i przebuduj projekt w Xcode.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    TextField("URL Workera (https://...workers.dev)", text: $workerURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("API_TOKEN (min. 16 znaków)", text: $apiToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        Task { await saveAndTest() }
                    } label: {
                        HStack {
                            Text("Zapisz i przetestuj połączenie")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting)

                    if let testStatusMessage {
                        Text(testStatusMessage)
                            .font(.caption)
                            .foregroundStyle(testStatusMessage.contains("poprawnie") ? .green : .red)
                    }
                }

                Section("Lokalna baza rozkładów — Kraków") {
                    if let error = container.krakowDatabaseError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        metadataRow("Feedy", value: container.krakowDatabaseMetadata["feeds_included"] ?? "A,M,T")
                        metadataRow("Ważna od", value: container.krakowDatabaseMetadata["valid_from_yyyymmdd"] ?? "-")
                        metadataRow("Ważna do", value: container.krakowDatabaseMetadata["valid_until_yyyymmdd"] ?? "-")
                        metadataRow("Wygenerowano", value: String((container.krakowDatabaseMetadata["generated_at_iso"] ?? "-").prefix(16)))
                    }
                }
            }
            .navigationTitle("Ustawienia")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Gotowe") { dismiss() }
                }
            }
            .onAppear {
                if let current = SyncCredentialsResolver.currentCredentials() {
                    workerURL = current.endpointURLString
                    apiToken = current.apiToken
                }
            }
        }
    }

    private func metadataRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit())
        }
    }

    private func saveAndTest() async {
        let trimmedURL = workerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedURL.isEmpty && trimmedToken.isEmpty {
            SyncCredentialsResolver.saveOverride(nil)
            testStatusMessage = "Wyczyszczono nadpisanie — używany tryb domyślny."
            return
        }

        let creds = CloudSyncCredentials(endpointURLString: trimmedURL, apiToken: trimmedToken)
        guard creds.isConfigured else {
            testStatusMessage = "Podaj poprawny adres URL i token (min. 16 znaków)."
            return
        }

        SyncCredentialsResolver.saveOverride(creds)
        isTesting = true
        defer { isTesting = false }

        switch await hubViewModel.testCloudSync() {
        case .success(let message):
            testStatusMessage = message
        case .failure(let error):
            testStatusMessage = error.localizedDescription
        }
    }
}
