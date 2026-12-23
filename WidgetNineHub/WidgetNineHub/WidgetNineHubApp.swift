import SwiftUI

@main
struct WidgetNineHubApp: App {
    private let container: AppContainer
    @State private var hubViewModel: HubViewModel

    init() {
        let container = AppContainer()
        self.container = container
        _hubViewModel = State(initialValue: HubViewModel(container: container))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(container: container, hubViewModel: hubViewModel)
        }
    }
}
