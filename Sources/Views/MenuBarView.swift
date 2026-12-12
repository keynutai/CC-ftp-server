import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(state.statusText)
        Text("접속 중인 클라이언트: \(state.clientCount)")

        Divider()

        if state.isRunning || state.isStarting {
            Button("서버 중지") { state.stop() }
        } else {
            Button("서버 시작") {
                state.start()
                if state.lastError != nil { showWindow() }
            }
        }
        Button("공유 폴더 열기") { state.revealFolder() }
        Button("창 열기…") { showWindow() }

        Divider()

        Button("종료") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func showWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
