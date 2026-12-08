import SwiftUI

@main
struct ParleyApp: App {
    @State private var appModel = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appModel)
                .frame(minWidth: 640, minHeight: 420)
        }
        .windowResizability(.contentMinSize)
    }
}
