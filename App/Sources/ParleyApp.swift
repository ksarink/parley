import AppKit
import SwiftUI

@main
struct ParleyApp: App {
    @State private var appModel = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    static let mainWindowID = "main"

    var body: some Scene {
        // One window: everything in it is about the one connection.
        Window("Parley", id: Self.mainWindowID) {
            RootView()
                .environment(appModel)
                .frame(minWidth: 640, minHeight: 420)
                .background(MainWindowAccessor())
                .onAppear {
                    let appModel = appModel
                    MainWindowController.shared.onQuit = { appModel.disconnect() }
                }
        }
        .defaultSize(width: 900, height: 600)
        .windowResizability(.contentMinSize)
        .commands {
            // ⌘M hides the main window to the menu bar, like its minimise button.
            CommandGroup(replacing: .windowSize) {
                Button("Minimize") {
                    if MainWindowController.shared.isMainWindowKey {
                        MainWindowController.shared.hideToMenuBar()
                    } else {
                        NSApp.keyWindow?.miniaturize(nil)
                    }
                }
                .keyboardShortcut("m")
                Button("Zoom") { NSApp.keyWindow?.zoom(nil) }
            }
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

        // Mute, deafen and status without the window; minimising hides Parley here.
        MenuBarExtra {
            MenuBarMenu()
                .environment(appModel)
        } label: {
            MenuBarLabel(appModel: appModel)
        }
    }
}
