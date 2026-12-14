import SwiftUI

/// 모드에 따라 첫 화면 / 서버 / 클라이언트 화면을 보여준다
struct RootView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var client: ClientViewModel
    @State private var confirmLeaveClient = false

    var body: some View {
        Group {
            switch state.mode {
            case nil:
                LauncherView()
                    .navigationTitle("kFTP")
                    .frame(minWidth: 620, minHeight: 480)
            case .server:
                ContentView()
                    .navigationTitle("kFTP 서버")
                    .toolbar { backButton }
            case .client:
                ClientView()
                    .navigationTitle("kFTP 클라이언트")
                    .toolbar { backButton }
                    .frame(minWidth: 980, minHeight: 620)
            }
        }
        .confirmationDialog("진행 중인 전송이 있습니다.", isPresented: $confirmLeaveClient) {
            Button("전송을 중단하고 나가기", role: .destructive) { leaveClient() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("첫 화면으로 돌아가면 접속이 끊기고 남은 전송이 취소됩니다.")
        }
    }

    private var backButton: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                goBack()
            } label: {
                Label("처음으로", systemImage: "chevron.backward")
            }
            .help(state.mode == .server ? "서버를 중지하고 첫 화면으로 돌아갑니다" : "접속을 끊고 첫 화면으로 돌아갑니다")
        }
    }

    private func goBack() {
        switch state.mode {
        case .server:
            state.leaveServerMode()
        case .client:
            if client.hasPendingTransfers {
                confirmLeaveClient = true
            } else {
                leaveClient()
            }
        case nil:
            break
        }
    }

    private func leaveClient() {
        client.disconnect()
        state.mode = nil
    }
}
