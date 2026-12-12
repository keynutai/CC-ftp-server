import SwiftUI

@main
struct CCFTPServerApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("CC FTP Server", id: "main") {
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
