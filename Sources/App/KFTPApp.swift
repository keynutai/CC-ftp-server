import SwiftUI

@main
struct KFTPApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("kFTP", id: "main") {
            ContentView()
                .environmentObject(state)
        }
        .defaultSize(width: 720, height: 560)

        MenuBarExtra {
            MenuBarView()
                .environmentObject(state)
        } label: {
            Image(systemName: state.isRunning
                  ? "arrow.up.arrow.down.circle.fill"
                  : "arrow.up.arrow.down.circle")
        }
    }
}
