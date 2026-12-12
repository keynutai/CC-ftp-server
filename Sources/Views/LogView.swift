import SwiftUI

struct LogView: View {
    @EnvironmentObject private var state: AppState
    @State private var showCommands = false
    @State private var autoScroll = true

    private var visibleLogs: [LogEntry] {
        showCommands ? state.logs : state.logs.filter { $0.level != .command }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("FTP 명령 표시", isOn: $showCommands)
                Toggle("자동 스크롤", isOn: $autoScroll)
                Spacer()
                Text("\(visibleLogs.count)개")
                    .foregroundStyle(.secondary)
                Button("지우기") { state.clearLogs() }
                    .disabled(state.logs.isEmpty)
            }

            ScrollViewReader { proxy in
                List(visibleLogs) { entry in
                    LogRow(entry: entry)
                        .id(entry.id)
                }
                .font(.system(.caption, design: .monospaced))
                .onChange(of: state.logs.count) { _, _ in
                    guard autoScroll, let last = visibleLogs.last else { return }
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
                .overlay {
                    if visibleLogs.isEmpty {
                        Text("로그가 없습니다.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct LogRow: View {
    let entry: LogEntry

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Self.timeFormatter.string(from: entry.date))
                .foregroundStyle(.secondary)
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 14)
            if let client = entry.client {
                Text(client)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(entry.message)
                .foregroundStyle(entry.level == .command ? .secondary : .primary)
                .textSelection(.enabled)
        }
    }

    private var icon: String {
        switch entry.level {
        case .info: return "info.circle"
        case .success: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.octagon"
        case .command: return "chevron.right"
        case .transfer: return "arrow.up.arrow.down"
        }
    }

    private var color: Color {
        switch entry.level {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        case .command: return .secondary
        case .transfer: return .purple
        }
    }
}
