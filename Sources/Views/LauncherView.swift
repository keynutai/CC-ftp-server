import SwiftUI
import AppKit

/// 첫 화면: 서버 / 클라이언트 모드 선택
struct LauncherView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                Text("kFTP")
                    .font(.largeTitle.bold())
                Text("시작할 모드를 선택하세요")
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 20) {
                ModeCard(title: "서버",
                         subtitle: "이 Mac의 폴더를 FTP로 공유합니다",
                         systemImage: "server.rack") {
                    state.mode = .server
                }
                ModeCard(title: "클라이언트",
                         subtitle: "다른 FTP 서버에 접속해 파일을 주고받습니다",
                         systemImage: "network") {
                    state.mode = .client
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ModeCard: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .frame(height: 48)
                Text(title)
                    .font(.title2.bold())
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(width: 220, height: 200)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(hovering ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(hovering ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
