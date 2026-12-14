import Foundation
import AppKit
import UniformTypeIdentifiers

/// 클라이언트 모드 전체 상태: 접속, 접속 목록, 로컬/원격 창, 전송 대기열, 로그
@MainActor
final class ClientViewModel: ObservableObject {
    enum ConnectionState: Equatable {
        case disconnected, connecting, connected
    }

    enum Side {
        case local, remote
    }

    /// 덮어쓰기 확인을 기다리는 전송 요청
    struct OverwriteRequest: Identifiable {
        let id = UUID()
        let names: [String]
        let perform: () -> Void
    }

    // 빠른 접속 입력값
    @Published var remoteProtocol: RemoteProtocol = .ftp {
        // 포트가 이전 방식의 기본값이면 새 방식의 기본값으로 바꿔 준다
        didSet { if port == oldValue.defaultPort { port = remoteProtocol.defaultPort } }
    }
    @Published var host = ""
    @Published var port = 21
    @Published var username = ""
    @Published var password = ""

    @Published private(set) var connectionState: ConnectionState = .disconnected
    @Published private(set) var connectedLabel = ""
    @Published private(set) var sites: [FTPSite] = []
    @Published var selectedSiteID: FTPSite.ID?
    @Published private(set) var transfers: [TransferItem] = []
    @Published private(set) var logs: [ClientLogEntry] = []
    @Published var alertMessage: String?
    @Published var pendingOverwrite: OverwriteRequest?
    @Published var showHiddenLocal = false {
        didSet { if showHiddenLocal != oldValue { local.refresh() } }
    }

    let local: FilePaneModel
    let remote: FilePaneModel

    private var client: (any RemoteClient)?
    private var queueTask: Task<Void, Never>?
    private let sitesKey = "client.sites"
    private let maxLogs = 3000

    init() {
        local = FilePaneModel(path: FileManager.default.homeDirectoryForCurrentUser.path)
        remote = FilePaneModel(path: "/", available: false)
        loadSites()

        local.loader = { [weak self] path in
            let hidden = self?.showHiddenLocal ?? false
            return try await Task.detached { try LocalFiles.list(path, showHidden: hidden) }.value
        }
        remote.loader = { [weak self] path in
            guard let client = self?.client else { throw FTPClientError.notConnected }
            return try await client.list(path)
        }
        local.navigate(to: local.currentPath)
    }

    var isConnected: Bool { connectionState == .connected }

    var hasPendingTransfers: Bool {
        transfers.contains { !$0.isFinished }
    }

    // MARK: - 접속

    func connect() {
        let host = self.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            alertMessage = "호스트를 입력하세요."
            return
        }
        guard (1...65535).contains(port) else {
            alertMessage = "포트는 1~65535 사이여야 합니다."
            return
        }
        disconnect(quiet: true)

        let user = username.trimmingCharacters(in: .whitespaces)
        let pass = password
        let port = UInt16(self.port)
        let proto = remoteProtocol
        if proto == .sftp && user.isEmpty {
            alertMessage = "SFTP 접속에는 사용자 이름이 필요합니다."
            return
        }

        let logger: FTPClient.Logger = { [weak self] kind, text in
            Task { @MainActor in self?.appendLog(kind, text) }
        }
        let newClient: any RemoteClient
        let connectAction: () async throws -> Void
        switch proto {
        case .ftp:
            let ftp = FTPClient(logger: logger)
            newClient = ftp
            connectAction = { try await ftp.connect(host: host, port: port, username: user, password: pass) }
        case .sftp:
            let sftp = SFTPRemoteClient(logger: logger)
            newClient = sftp
            connectAction = { try await sftp.connect(host: host, port: port, username: user, password: pass) }
        }
        client = newClient
        connectionState = .connecting

        Task {
            do {
                try await connectAction()
                let home = try await newClient.currentDirectory()
                guard client === newClient else { return }
                connectionState = .connected
                connectedLabel = "\(proto.scheme)://\(user.isEmpty ? "anonymous" : user)@\(host):\(port)"
                remote.setAvailable(true)
                remote.navigate(to: home)
            } catch {
                guard client === newClient else { return }
                client = nil
                connectionState = .disconnected
                await newClient.disconnect()
                appendLog(.error, "접속 실패: \(error.localizedDescription)")
                alertMessage = "접속하지 못했습니다.\n\(error.localizedDescription)"
            }
        }
    }

    func connect(to site: FTPSite) {
        fill(from: site)
        connect()
    }

    func disconnect() {
        disconnect(quiet: false)
    }

    private func disconnect(quiet: Bool) {
        guard let current = client else { return }
        client = nil
        connectionState = .disconnected
        connectedLabel = ""
        remote.setAvailable(false)
        for i in transfers.indices where !transfers[i].isFinished {
            transfers[i].status = .cancelled
        }
        Task { await current.disconnect() }
        if !quiet { appendLog(.info, "접속을 끊었습니다.") }
    }

    // MARK: - 접속 목록

    func fill(from site: FTPSite) {
        remoteProtocol = site.protocolType
        host = site.host
        port = site.port
        username = site.username
        password = SitePasswordStore.load(for: site.id)
    }

    func saveSite(_ site: FTPSite, password: String) {
        if let index = sites.firstIndex(where: { $0.id == site.id }) {
            sites[index] = site
        } else {
            sites.append(site)
        }
        SitePasswordStore.save(password, for: site.id)
        persistSites()
    }

    /// SFTP 서버의 저장된 호스트 키를 지운다 (서버 키가 정상적으로 바뀐 경우)
    func forgetHostKey(for site: FTPSite) {
        HostKeyStore.forget(host: site.host, port: site.port)
        appendLog(.info, "\(site.host):\(site.port)의 저장된 호스트 키를 지웠습니다.")
        alertMessage = "저장된 호스트 키를 지웠습니다. 다음 접속 때 서버의 새 키를 저장합니다."
    }

    func deleteSites(_ ids: Set<FTPSite.ID>) {
        for id in ids { SitePasswordStore.delete(for: id) }
        sites.removeAll { ids.contains($0.id) }
        if let selected = selectedSiteID, ids.contains(selected) { selectedSiteID = nil }
        persistSites()
    }

    /// 파일질라 XML 파일을 골라 접속 목록에 추가한다
    func importFromFileZilla() {
        let panel = NSOpenPanel()
        panel.title = "파일질라 사이트 가져오기"
        panel.message = "파일질라 사이트 관리자에서 내보낸 XML 파일을 선택하세요."
        panel.prompt = "가져오기"
        panel.allowedContentTypes = [.xml]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFileZilla(from: url)
    }

    func importFileZilla(from url: URL) {
        let result: FileZillaImporter.Result
        do {
            result = try FileZillaImporter.parse(Data(contentsOf: url))
        } catch {
            alertMessage = error.localizedDescription
            return
        }

        var added = 0
        var duplicates = 0
        for imported in result.sites {
            let site = imported.site
            let exists = sites.contains {
                $0.name == site.name && $0.host == site.host && $0.port == site.port
                    && $0.username == site.username && $0.protocolType == site.protocolType
            }
            if exists {
                duplicates += 1
                continue
            }
            saveSite(site, password: imported.password)
            added += 1
        }

        var lines = ["파일질라에서 접속 \(added)개를 가져왔습니다."]
        if duplicates > 0 {
            lines.append("이미 있는 접속 \(duplicates)개는 건너뛰었습니다.")
        }
        if !result.unsupported.isEmpty {
            let names = result.unsupported.prefix(5).joined(separator: ", ")
                + (result.unsupported.count > 5 ? " 외 \(result.unsupported.count - 5)개" : "")
            lines.append("지원하지 않는 프로토콜이라 건너뛴 접속 \(result.unsupported.count)개: \(names)")
        }
        if result.encryptedPasswords > 0 {
            lines.append("마스터 비밀번호로 암호화된 비밀번호 \(result.encryptedPasswords)개는 가져오지 못했습니다. 편집에서 직접 입력하세요.")
        }
        appendLog(.info, lines.joined(separator: " "))
        alertMessage = lines.joined(separator: "\n")
    }

    private func loadSites() {
        guard let data = UserDefaults.standard.data(forKey: sitesKey),
              let decoded = try? JSONDecoder().decode([FTPSite].self, from: data) else { return }
        sites = decoded
    }

    private func persistSites() {
        if let data = try? JSONEncoder().encode(sites) {
            UserDefaults.standard.set(data, forKey: sitesKey)
        }
    }

    // MARK: - 전송

    func upload(_ items: [FileItem]) {
        guard isConnected else {
            alertMessage = "먼저 서버에 접속하세요."
            return
        }
        guard !items.isEmpty else { return }
        let destDir = remote.currentPath
        let existing = remote.childNames(of: destDir) ?? []
        let conflicts = items.filter { existing.contains(PathUtil.remoteName($0.name)) }.map(\.name)
        let enqueue = { [weak self] in
            guard let self else { return }
            for item in items {
                transfers.append(TransferItem(
                    direction: .upload,
                    name: item.name,
                    source: item.path,
                    destination: PathUtil.join(destDir, PathUtil.remoteName(item.name)),
                    isDirectory: item.isDirectory,
                    totalBytes: item.size
                ))
            }
            startQueue()
        }
        requestOverwrite(conflicts, then: enqueue)
    }

    func download(_ items: [FileItem]) {
        guard isConnected else {
            alertMessage = "먼저 서버에 접속하세요."
            return
        }
        guard !items.isEmpty else { return }
        let destDir = local.currentPath
        let conflicts = items
            .filter { FileManager.default.fileExists(atPath: PathUtil.join(destDir, $0.name)) }
            .map(\.name)
        let enqueue = { [weak self] in
            guard let self else { return }
            for item in items {
                transfers.append(TransferItem(
                    direction: .download,
                    name: item.name,
                    source: item.path,
                    destination: PathUtil.join(destDir, item.name),
                    isDirectory: item.isDirectory,
                    totalBytes: item.size
                ))
            }
            startQueue()
        }
        requestOverwrite(conflicts, then: enqueue)
    }

    func clearFinishedTransfers() {
        transfers.removeAll { $0.isFinished }
    }

    private func requestOverwrite(_ conflicts: [String], then perform: @escaping () -> Void) {
        if conflicts.isEmpty {
            perform()
        } else {
            pendingOverwrite = OverwriteRequest(names: conflicts, perform: perform)
        }
    }

    private func startQueue() {
        guard queueTask == nil else { return }
        queueTask = Task { [self] in
            while let next = transfers.first(where: { $0.status == .queued }) {
                await run(next)
            }
            queueTask = nil
            local.refresh()
            remote.refresh()
        }
    }

    private func run(_ item: TransferItem) async {
        guard let client else {
            update(item.id) { $0.status = .cancelled }
            return
        }
        update(item.id) { $0.status = .running; $0.transferred = 0 }
        var done: Int64 = 0
        let label = item.direction == .upload ? "업로드" : "다운로드"
        do {
            switch item.direction {
            case .download:
                try await download(client, remotePath: item.source, isDirectory: item.isDirectory,
                                   to: item.destination, id: item.id, done: &done)
            case .upload:
                try await upload(client, localPath: item.source, isDirectory: item.isDirectory,
                                 to: item.destination, id: item.id, done: &done)
            }
            update(item.id) {
                $0.status = .done
                $0.transferred = done
                $0.currentFile = nil
            }
            appendLog(.info, "\(label) 완료: \(item.name) (\(Self.byteString(done)))")
        } catch {
            // 접속을 끊어서 중단된 경우는 이미 취소로 표시됨
            update(item.id) {
                if $0.status == .running { $0.status = .failed(error.localizedDescription) }
            }
            appendLog(.error, "\(label) 실패: \(item.name) – \(error.localizedDescription)")
        }
    }

    private func download(_ client: any RemoteClient, remotePath: String, isDirectory: Bool,
                          to localPath: String, id: UUID, done: inout Int64) async throws {
        if isDirectory {
            try FileManager.default.createDirectory(atPath: localPath, withIntermediateDirectories: true)
            for child in try await client.list(remotePath) {
                try await download(client, remotePath: child.path, isDirectory: child.isDirectory,
                                   to: PathUtil.join(localPath, child.name), id: id, done: &done)
            }
        } else {
            update(id) { $0.currentFile = PathUtil.name(localPath) }
            let base = done
            let bytes = try await client.download(remotePath: remotePath, to: URL(fileURLWithPath: localPath)) { [weak self] n in
                Task { @MainActor in self?.update(id) { $0.transferred = base + n } }
            }
            done += bytes
            update(id) { $0.transferred = done }
        }
    }

    private func upload(_ client: any RemoteClient, localPath: String, isDirectory: Bool,
                        to remotePath: String, id: UUID, done: inout Int64) async throws {
        if isDirectory {
            try await client.makeDirectoryIfNeeded(remotePath)
            for child in try LocalFiles.list(localPath, showHidden: false) {
                try await upload(client, localPath: child.path, isDirectory: child.isDirectory,
                                 to: PathUtil.join(remotePath, PathUtil.remoteName(child.name)), id: id, done: &done)
            }
        } else {
            update(id) { $0.currentFile = PathUtil.name(localPath) }
            let base = done
            let bytes = try await client.upload(from: URL(fileURLWithPath: localPath), to: remotePath) { [weak self] n in
                Task { @MainActor in self?.update(id) { $0.transferred = base + n } }
            }
            done += bytes
            update(id) { $0.transferred = done }
        }
    }

    private func update(_ id: UUID, _ change: (inout TransferItem) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        change(&transfers[index])
    }

    // MARK: - 파일 관리

    func makeDirectory(_ side: Side, name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("/") else {
            alertMessage = "올바른 폴더 이름을 입력하세요."
            return
        }
        switch side {
        case .local:
            do {
                try FileManager.default.createDirectory(
                    atPath: PathUtil.join(local.currentPath, name), withIntermediateDirectories: false)
                local.refresh()
            } catch {
                alertMessage = "폴더를 만들 수 없습니다.\n\(error.localizedDescription)"
            }
        case .remote:
            guard let client else { return }
            let path = PathUtil.join(remote.currentPath, PathUtil.remoteName(name))
            Task {
                do {
                    try await client.makeDirectory(path)
                    remote.refresh()
                } catch {
                    alertMessage = "폴더를 만들 수 없습니다.\n\(error.localizedDescription)"
                }
            }
        }
    }

    func rename(_ side: Side, item: FileItem, to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespaces)
        guard !newName.isEmpty, !newName.contains("/"), newName != item.name else { return }
        let target = PathUtil.join(PathUtil.parent(item.path), side == .remote ? PathUtil.remoteName(newName) : newName)
        switch side {
        case .local:
            do {
                try FileManager.default.moveItem(atPath: item.path, toPath: target)
                local.refresh()
            } catch {
                alertMessage = "이름을 바꿀 수 없습니다.\n\(error.localizedDescription)"
            }
        case .remote:
            guard let client else { return }
            Task {
                do {
                    try await client.rename(item.path, to: target)
                    remote.refresh()
                } catch {
                    alertMessage = "이름을 바꿀 수 없습니다.\n\(error.localizedDescription)"
                }
            }
        }
    }

    /// 로컬은 휴지통으로 이동, 원격은 삭제 (폴더는 내용까지)
    func delete(_ side: Side, items: [FileItem]) {
        switch side {
        case .local:
            for item in items {
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                } catch {
                    alertMessage = "휴지통으로 옮길 수 없습니다: \(item.name)\n\(error.localizedDescription)"
                }
            }
            local.refresh()
        case .remote:
            guard let client else { return }
            Task {
                for item in items {
                    do {
                        try await client.delete(item.path, isDirectory: item.isDirectory)
                        appendLog(.info, "삭제함: \(item.path)")
                    } catch {
                        alertMessage = "삭제하지 못했습니다: \(item.name)\n\(error.localizedDescription)"
                        break
                    }
                }
                remote.refresh()
            }
        }
    }

    func revealInFinder(_ items: [FileItem]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map { URL(fileURLWithPath: $0.path) })
    }

    // MARK: - 로그

    func appendLog(_ kind: ClientLogEntry.Kind, _ text: String) {
        logs.append(ClientLogEntry(kind: kind, text: text))
        if logs.count > maxLogs { logs.removeFirst(logs.count - maxLogs) }
    }

    func clearLogs() {
        logs.removeAll()
    }

    static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
