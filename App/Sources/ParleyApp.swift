import AppKit
import SwiftUI

@main
struct ParleyApp: App {
    @State private var appModel = AppModel()

    static let mainWindowID = "main"

    var body: some Scene {
        // One window: everything in it is about the one connection.
        Window("Parley", id: Self.mainWindowID) {
            RootView()
                .environment(appModel)
                .frame(minWidth: 640, minHeight: 420)
        }
        .defaultSize(width: 900, height: 600)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .help) {
                Button("Acknowledgements") {
                    if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }

        Settings {
            SettingsView()
                .environment(appModel)
        }

        // Mute, deafen and status without the window; Parley keeps running when it's closed.
        MenuBarExtra {
            MenuBarMenu()
                .environment(appModel)
        } label: {
            MenuBarLabel(appModel: appModel)
        }
    }
}
