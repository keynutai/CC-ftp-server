import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            StatusHeader()
            Divider()
            TabView {
                ServerSettingsView()
                    .tabItem { Label("서버", systemImage: "server.rack") }
                UsersView()
                    .tabItem { Label("사용자", systemImage: "person.2") }
                LogView()
                    .tabItem { Label("로그", systemImage: "list.bullet.rectangle") }
            }
            .padding()
        }
        .frame(minWidth: 620, minHeight: 480)
    }
}

private struct StatusHeader: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text("CC FTP Server").font(.headline)
                    Text(state.statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if state.isRunning {
                    Label("\(state.clientCount)", systemImage: "person.fill")
                        .foregroundStyle(.secondary)
                        .help("접속 중인 클라이언트 수")
                }
                Button {
                    if state.isRunning || state.isStarting { state.stop() } else { state.start() }
                } label: {
                    Text(state.isRunning || state.isStarting ? "서버 중지" : "서버 시작")
                        .frame(minWidth: 80)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(state.isRunning ? .red : .accentColor)
            }

            if let error = state.lastError {
                Banner(text: error, systemImage: "exclamationmark.triangle.fill", color: .red) {
                    Button("닫기") { state.lastError = nil }
                }
            } else if state.needsRestart {
                Banner(text: "설정이 바뀌었습니다. 재시작해야 적용됩니다.", systemImage: "arrow.clockwise", color: .orange) {
                    Button("재시작") { state.restart() }
                }
            }
        }
        .padding()
    }

    private var indicatorColor: Color {
        if state.isStarting { return .yellow }
        return state.isRunning ? .green : .gray
    }
}

private struct Banner<Action: View>: View {
    let text: String
    let systemImage: String
    let color: Color
    @ViewBuilder let action: () -> Action

    var body: some View {
        HStack {
            Image(systemName: systemImage).foregroundStyle(color)
            Text(text).font(.callout)
            Spacer()
            action()
        }
        .padding(8)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}
