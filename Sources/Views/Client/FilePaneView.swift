import SwiftUI

/// 내 Mac 또는 원격 서버의 폴더 트리 창
struct FilePaneView: View {
    @EnvironmentObject private var vm: ClientViewModel
    @ObservedObject var model: FilePaneModel
    let side: ClientViewModel.Side

    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: FileItem?
    @State private var renameText = ""
    @State private var deleteTargets: [FileItem] = []
    @State private var showDeleteConfirm = false

    private var isLocal: Bool { side == .local }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            table
            if let error = model.errorMessage {
                Divider()
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.caption).lineLimit(2)
                    Spacer()
                    Button("닫기") { model.errorMessage = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(6)
            }
        }
        .frame(minWidth: 340)
        .alert("새 폴더", isPresented: $showNewFolder) {
            TextField("폴더 이름", text: $newFolderName)
            Button("만들기") { vm.makeDirectory(side, name: newFolderName) }
            Button("취소", role: .cancel) {}
        }
    }

    // MARK: - 머리글

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: isLocal ? "laptopcomputer" : "server.rack")
                    .foregroundStyle(.secondary)
                Text(isLocal ? "내 Mac" : "원격 서버")
                    .font(.headline)
                if !isLocal && vm.isConnected {
                    Text(vm.connectedLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if isLocal {
                    Toggle("숨김 파일", isOn: $vm.showHiddenLocal)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }

            HStack(spacing: 4) {
                Button { model.goUp() } label: { Image(systemName: "arrow.up") }
                    .help("상위 폴더")
                if isLocal {
                    Button {
                        model.navigate(to: FileManager.default.homeDirectoryForCurrentUser.path)
                    } label: { Image(systemName: "house") }
                        .help("홈 폴더")
                }
                TextField("경로", text: $model.pathInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.submitPathInput() }
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("새로고침")
                Button {
                    newFolderName = ""
                    showNewFolder = true
                } label: { Image(systemName: "folder.badge.plus") }
                    .help("새 폴더")
                Button {
                    transfer(model.items(for: model.selection))
                } label: {
                    Image(systemName: isLocal ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                }
                .help(isLocal ? "선택한 항목을 원격 서버의 현재 폴더로 업로드" : "선택한 항목을 내 Mac의 현재 폴더로 다운로드")
                .disabled(model.selection.isEmpty || !vm.isConnected)
            }
            .disabled(!model.isAvailable)
        }
        .padding(8)
    }

    // MARK: - 목록 (트리)

    private var table: some View {
        Table(model.rows, selection: $model.selection) {
            TableColumn("이름") { row in
                NameCell(row: row, model: model)
            }
            TableColumn("크기") { row in
                Text(row.item.size.map { ClientViewModel.byteString($0) } ?? "—")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 60, ideal: 80, max: 120)
            TableColumn("수정한 날짜") { row in
                Text(row.item.modified.map { Self.dateFormatter.string(from: $0) } ?? "")
                    .foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 130, max: 180)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            contextMenu(model.items(for: ids))
        } primaryAction: { ids in
            open(model.items(for: ids))
        }
        .overlay { overlayContent }
        .alert("이름 바꾸기", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("새 이름", text: $renameText)
            Button("변경") {
                if let target = renameTarget { vm.rename(side, item: target, to: renameText) }
            }
            Button("취소", role: .cancel) {}
        }
        .confirmationDialog(
            isLocal ? "휴지통으로 옮길까요?" : "원격 서버에서 삭제할까요?",
            isPresented: $showDeleteConfirm
        ) {
            Button(isLocal ? "휴지통으로 이동" : "삭제", role: .destructive) {
                vm.delete(side, items: deleteTargets)
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text(deleteTargets.prefix(5).map(\.name).joined(separator: ", ")
                 + (deleteTargets.count > 5 ? " 외 \(deleteTargets.count - 5)개" : "")
                 + (isLocal ? "" : "\n폴더는 안의 내용까지 모두 지워지며 되돌릴 수 없습니다."))
        }
    }

    @ViewBuilder
    private var overlayContent: some View {
        if !model.isAvailable {
            VStack(spacing: 8) {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.system(size: 32))
                Text("서버에 연결되지 않았습니다")
            }
            .foregroundStyle(.secondary)
        } else if model.isLoadingCurrent && model.rows.isEmpty {
            ProgressView()
        } else if model.rows.isEmpty && model.errorMessage == nil {
            Text("빈 폴더").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func contextMenu(_ items: [FileItem]) -> some View {
        if !items.isEmpty {
            Button(isLocal ? "업로드" : "다운로드") { transfer(items) }
                .disabled(!vm.isConnected)
            if items.count == 1, items[0].isDirectory {
                Button("열기") { model.navigate(to: items[0].path) }
            }
            Divider()
            if items.count == 1 {
                Button("이름 바꾸기…") {
                    renameText = items[0].name
                    renameTarget = items[0]
                }
            }
            Button(isLocal ? "휴지통으로 이동" : "삭제…", role: .destructive) {
                deleteTargets = items
                showDeleteConfirm = true
            }
            if isLocal {
                Button("Finder에서 보기") { vm.revealInFinder(items) }
            }
            Divider()
        }
        if model.isAvailable {
            Button("새 폴더…") {
                newFolderName = ""
                showNewFolder = true
            }
            Button("새로고침") { model.refresh() }
        }
    }

    /// 더블클릭: 폴더 하나면 들어가고, 그 외에는 전송
    private func open(_ items: [FileItem]) {
        if items.count == 1, items[0].isDirectory {
            model.navigate(to: items[0].path)
        } else {
            transfer(items)
        }
    }

    private func transfer(_ items: [FileItem]) {
        guard !items.isEmpty else { return }
        if isLocal { vm.upload(items) } else { vm.download(items) }
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
}

/// 들여쓰기 + 펼침 화살표 + 아이콘 + 이름
private struct NameCell: View {
    let row: FilePaneModel.Row
    @ObservedObject var model: FilePaneModel

    var body: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(row.depth) * 16, height: 1)
            if row.item.isDirectory {
                Button {
                    model.toggleExpand(row.item)
                } label: {
                    Image(systemName: model.expanded.contains(row.id) ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 12, height: 1)
            }
            Image(systemName: row.item.isDirectory ? "folder.fill" : "doc")
                .foregroundStyle(row.item.isDirectory ? Color.accentColor : Color.secondary)
            Text(row.item.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if model.loading.contains(row.id) {
                ProgressView().controlSize(.mini)
            }
        }
    }
}
