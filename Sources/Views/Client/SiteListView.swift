import SwiftUI

/// 사이드바: 저장된 접속 목록
struct SiteListView: View {
    @EnvironmentObject private var vm: ClientViewModel
    @State private var draft: SiteDraft?

    var body: some View {
        List(selection: $vm.selectedSiteID) {
            Section("접속 목록") {
                ForEach(vm.sites) { site in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(site.name)
                        Text(site.displayAddress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .tag(site.id)
                }
            }
        }
        .contextMenu(forSelectionType: FTPSite.ID.self) { ids in
            if let site = site(ids.first) {
                Button("접속") { vm.connect(to: site) }
                Button("편집…") { draft = SiteDraft(site: site, password: SitePasswordStore.load(for: site.id)) }
                if site.protocolType == .sftp {
                    Button("저장된 호스트 키 지우기") { vm.forgetHostKey(for: site) }
                }
                Divider()
                Button("삭제", role: .destructive) { vm.deleteSites(ids) }
            }
        } primaryAction: { ids in
            if let site = site(ids.first) { vm.connect(to: site) }
        }
        .onChange(of: vm.selectedSiteID) { _, id in
            if let site = site(id) { vm.fill(from: site) }
        }
        .overlay {
            if vm.sites.isEmpty {
                Text("저장된 접속이 없습니다.\n+ 버튼으로 추가하거나\n가져오기 버튼으로 파일질라\n목록을 가져오세요.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .onDeleteCommand {
            if let id = vm.selectedSiteID { vm.deleteSites([id]) }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 6) {
                Button {
                    draft = SiteDraft(fromCurrent: vm)
                } label: {
                    Image(systemName: "plus")
                }
                .help("현재 입력한 접속 정보로 새 항목 추가")

                Button {
                    if let id = vm.selectedSiteID { vm.deleteSites([id]) }
                } label: {
                    Image(systemName: "minus")
                }
                .disabled(vm.selectedSiteID == nil)
                .help("선택한 항목 삭제 (Delete 키)")

                Spacer()

                Button {
                    vm.importFromFileZilla()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .help("파일질라에서 내보낸 XML 파일에서 접속 목록 가져오기")
            }
            .buttonStyle(SquareIconButtonStyle())
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .sheet(item: $draft) { draft in
            SiteEditor(draft: draft)
        }
    }

    private func site(_ id: FTPSite.ID?) -> FTPSite? {
        guard let id else { return nil }
        return vm.sites.first { $0.id == id }
    }
}

/// 편집 중인 사이트 값
struct SiteDraft: Identifiable {
    let id: UUID
    var name: String
    var host: String
    var port: Int
    var username: String
    var password: String
    var protocolType: RemoteProtocol
    let isNew: Bool

    init(site: FTPSite, password: String) {
        id = site.id
        name = site.name
        host = site.host
        port = site.port
        username = site.username
        self.password = password
        protocolType = site.protocolType
        isNew = false
    }

    @MainActor
    init(fromCurrent vm: ClientViewModel) {
        id = UUID()
        name = vm.host
        host = vm.host
        port = vm.port
        username = vm.username
        password = vm.password
        protocolType = vm.remoteProtocol
        isNew = true
    }
}

private struct SiteEditor: View {
    @EnvironmentObject private var vm: ClientViewModel
    @Environment(\.dismiss) private var dismiss
    @State var draft: SiteDraft
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.isNew ? "접속 추가" : "접속 편집").font(.headline)

            Form {
                Picker("프로토콜", selection: $draft.protocolType) {
                    ForEach(RemoteProtocol.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: draft.protocolType) { old, new in
                    if draft.port == old.defaultPort { draft.port = new.defaultPort }
                }
                TextField("이름", text: $draft.name, prompt: Text("비우면 호스트 이름"))
                TextField("호스트", text: $draft.host)
                TextField("포트", value: $draft.port, format: .number.grouping(.never))
                TextField("사용자", text: $draft.username,
                          prompt: Text(draft.protocolType == .ftp ? "비우면 익명 접속" : "SFTP 사용자 이름"))
                SecureField("비밀번호", text: $draft.password)
            }

            Text("비밀번호는 macOS 키체인에 저장됩니다.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("저장") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func save() {
        let host = draft.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { error = "호스트를 입력하세요."; return }
        guard (1...65535).contains(draft.port) else { error = "포트는 1~65535 사이여야 합니다."; return }
        if draft.protocolType == .sftp && draft.username.trimmingCharacters(in: .whitespaces).isEmpty {
            error = "SFTP 접속에는 사용자 이름이 필요합니다."
            return
        }
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        let site = FTPSite(
            id: draft.id,
            name: name.isEmpty ? host : name,
            host: host,
            port: draft.port,
            username: draft.username.trimmingCharacters(in: .whitespaces),
            protocolType: draft.protocolType
        )
        vm.saveSite(site, password: draft.password)
        vm.selectedSiteID = site.id
        dismiss()
    }
}

/// 접속 목록 아래의 정사각형 아이콘 버튼
private struct SquareIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(configuration.isPressed ? 0.3 : 0.15))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.4)
    }
}
