import SwiftUI

struct ContentView: View {
    let container: AppContainer
    @Bindable var hubViewModel: HubViewModel

    var body: some View {
        ModuleListView(container: container, viewModel: hubViewModel)
    }
}
