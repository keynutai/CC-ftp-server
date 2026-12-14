import SwiftUI
import AppKit

@main
struct KFTPApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()
    @StateObject private var client = ClientViewModel()

    var body: some Scene {
        Window("kFTP", id: "main") {
            RootView()
                .environmentObject(state)
                .environmentObject(client)
                .onAppear { appDelegate.state = state }
        }
        .defaultSize(width: 1000, height: 680)

        // 메뉴바 아이콘은 서버 모드에서만 표시
        MenuBarExtra(isInserted: Binding(get: { state.mode == .server }, set: { _ in })) {
            MenuBarView()
                .environmentObject(state)
        } label: {
            Image(systemName: state.isRunning
                  ? "arrow.up.arrow.down.circle.fill"
                  : "arrow.up.arrow.down.circle")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var state: AppState?

    /// 서버 모드에서는 창을 닫아도 메뉴바에서 계속 실행, 그 외에는 창을 닫으면 종료
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        state?.mode != .server
    }
}
