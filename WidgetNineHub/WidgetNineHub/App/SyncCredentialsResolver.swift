import Foundation
import HubCore

/// Resolves optional Cloudflare Worker sync credentials.
///
/// Priority:
/// 1. User-entered override in UserDefaults (useful in the main app during testing).
/// 2. Build-time Info.plist keys (`WIDGET_SYNC_URL`, `WIDGET_SYNC_TOKEN`) injected from
///    `Config.local.xcconfig` so BOTH the Main App and Widget Extension receive the same
///    credentials even on a free Apple ID without App Groups.
public nonisolated enum SyncCredentialsResolver {
    private static let defaultsURLKey = "widgetNineHub.sync.url"
    private static let defaultsTokenKey = "widgetNineHub.sync.token"

    public static func currentCredentials(
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard
    ) -> CloudSyncCredentials? {
        let overrideURL = defaults.string(forKey: defaultsURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let overrideToken = defaults.string(forKey: defaultsTokenKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !overrideURL.isEmpty && !overrideToken.isEmpty {
            let creds = CloudSyncCredentials(endpointURLString: overrideURL, apiToken: overrideToken)
            return creds.isConfigured ? creds : nil
        }

        let plistURL = (bundle.object(forInfoDictionaryKey: "WIDGET_SYNC_URL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plistToken = (bundle.object(forInfoDictionaryKey: "WIDGET_SYNC_TOKEN") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard !plistURL.isEmpty,
              !plistToken.isEmpty,
              !plistURL.contains("$("),
              !plistToken.contains("$(") else {
            return nil
        }

        let creds = CloudSyncCredentials(endpointURLString: plistURL, apiToken: plistToken)
        return creds.isConfigured ? creds : nil
    }

    public static func saveOverride(_ credentials: CloudSyncCredentials?, defaults: UserDefaults = .standard) {
        if let credentials {
            defaults.set(credentials.endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines), forKey: defaultsURLKey)
            defaults.set(credentials.apiToken.trimmingCharacters(in: .whitespacesAndNewlines), forKey: defaultsTokenKey)
        } else {
            defaults.removeObject(forKey: defaultsURLKey)
            defaults.removeObject(forKey: defaultsTokenKey)
        }
    }

    public static func hasBundledBuildCredentials(bundle: Bundle = .main) -> Bool {
        let plistURL = (bundle.object(forInfoDictionaryKey: "WIDGET_SYNC_URL") as? String) ?? ""
        let plistToken = (bundle.object(forInfoDictionaryKey: "WIDGET_SYNC_TOKEN") as? String) ?? ""
        return !plistURL.isEmpty && !plistToken.isEmpty && !plistURL.contains("$(") && !plistToken.contains("$(")
    }
}
