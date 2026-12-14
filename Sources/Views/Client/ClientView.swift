import SwiftUI

/// 클라이언트 모드: 접속 목록 | 빠른 접속 + 내 Mac / 원격 서버 + 전송·로그
struct ClientView: View {
    @EnvironmentObject private var vm: ClientViewModel

    var body: some View {
        NavigationSplitView {
            SiteListView()
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            VStack(spacing: 0) {
                QuickConnectBar()
                Divider()
                VSplitView {
                    HSplitView {
                        FilePaneView(model: vm.local, side: .local)
                        FilePaneView(model: vm.remote, side: .remote)
                    }
                    .frame(minHeight: 260)
                    TransferPanel()
                        .frame(minHeight: 120, idealHeight: 190)
                }
            }
        }
        .alert("알림", isPresented: Binding(
            get: { vm.alertMessage != nil },
            set: { if !$0 { vm.alertMessage = nil } }
        )) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(vm.alertMessage ?? "")
        }
        .confirmationDialog(
            "같은 이름의 항목이 이미 있습니다.",
            isPresented: Binding(
                get: { vm.pendingOverwrite != nil },
                set: { if !$0 { vm.pendingOverwrite = nil } }
            ),
            presenting: vm.pendingOverwrite
        ) { request in
            Button("덮어쓰기", role: .destructive) { request.perform() }
            Button("취소", role: .cancel) {}
        } message: { request in
            Text(request.names.prefix(5).joined(separator: ", ")
                 + (request.names.count > 5 ? " 외 \(request.names.count - 5)개" : "")
                 + "\n파일은 덮어쓰고, 폴더는 내용을 합칩니다.")
        }
    }
}

/// 상단 빠른 접속 막대
private struct QuickConnectBar: View {
    @EnvironmentObject private var vm: ClientViewModel

    var body: some View {
        HStack(spacing: 8) {
            Picker("", selection: $vm.remoteProtocol) {
                ForEach(RemoteProtocol.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(vm.connectionState != .disconnected)
            TextField("호스트", text: $vm.host)
                .frame(minWidth: 140)
            TextField("포트", value: $vm.port, format: .number.grouping(.never))
                .frame(width: 60)
            TextField("사용자 (비우면 익명)", text: $vm.username)
                .frame(minWidth: 120)
            SecureField("비밀번호", text: $vm.password)
                .frame(minWidth: 100)
                .onSubmit { if vm.connectionState == .disconnected { vm.connect() } }

            switch vm.connectionState {
            case .disconnected:
                Button("접속") { vm.connect() }
                    .keyboardShortcut(.defaultAction)
            case .connecting:
                ProgressView().controlSize(.small)
                Button("취소") { vm.disconnect() }
            case .connected:
                Button("연결 끊기") { vm.disconnect() }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(10)
    }
}
