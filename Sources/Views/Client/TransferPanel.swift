import SwiftUI

/// 하단: 전송 대기열 / 로그
struct TransferPanel: View {
    @EnvironmentObject private var vm: ClientViewModel
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text("전송 (\(vm.transfers.count))").tag(0)
                    Text("로그").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if tab == 0 {
                    Button("완료 항목 지우기") { vm.clearFinishedTransfers() }
                        .disabled(!vm.transfers.contains { $0.isFinished })
                } else {
                    Button("로그 지우기") { vm.clearLogs() }
                        .disabled(vm.logs.isEmpty)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            if tab == 0 {
                transferList
            } else {
                logList
            }
        }
    }

    private var transferList: some View {
        List(vm.transfers) { item in
            TransferRow(item: item)
        }
        .overlay {
            if vm.transfers.isEmpty {
                Text("파일을 더블클릭하거나 ↑↓ 버튼으로 전송하세요.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var logList: some View {
        ScrollViewReader { proxy in
            List(vm.logs) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.timeFormatter.string(from: entry.date))
                        .foregroundStyle(.secondary)
                    Text(entry.text)
                        .foregroundStyle(color(entry.kind))
                        .textSelection(.enabled)
                }
                .font(.system(.caption, design: .monospaced))
                .id(entry.id)
            }
            .onChange(of: vm.logs.count) { _, _ in
                if let last = vm.logs.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func color(_ kind: ClientLogEntry.Kind) -> Color {
        switch kind {
        case .info: return .primary
        case .command: return .blue
        case .response: return .secondary
        case .error: return .red
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

private struct TransferRow: View {
    let item: TransferItem

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .foregroundStyle(item.direction == .upload ? .blue : .green)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if item.isDirectory {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                    }
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(detailColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if item.status == .running {
                if let total = item.totalBytes, total > 0 {
                    ProgressView(value: Double(min(item.transferred, total)), total: Double(total))
                        .frame(width: 140)
                } else {
                    ProgressView().controlSize(.small)
                }
            }

            Text(sizeText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(minWidth: 110, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        switch item.status {
        case .queued: return "대기 중"
        case .running: return item.currentFile.map { "전송 중: \($0)" } ?? "전송 중"
        case .done: return "완료"
        case .cancelled: return "취소됨"
        case .failed(let message): return "실패: \(message)"
        }
    }

    private var detailColor: Color {
        switch item.status {
        case .failed: return .red
        case .done: return .green
        default: return .secondary
        }
    }

    private var sizeText: String {
        let done = ClientViewModel.byteString(item.transferred)
        if let total = item.totalBytes, total > 0, !item.isDirectory {
            return "\(done) / \(ClientViewModel.byteString(total))"
        }
        return done
    }
}
