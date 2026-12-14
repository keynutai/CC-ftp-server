import SwiftUI
import AppKit

/// 첫 화면에서 고르는 앱 모드
enum AppMode {
    case server
    case client
}

/// 앱 전체 상태: 모드, 서버 설정 저장, 서버 제어, 로그 수집
@MainActor
final class AppState: ObservableObject {
    /// nil이면 첫 화면(모드 선택)
    @Published var mode: AppMode?

    // 서버 상태
    @Published private(set) var isRunning = false
    @Published private(set) var isStarting = false
    @Published private(set) var runningPort: Int?
    @Published private(set) var clientCount = 0
    @Published private(set) var logs: [LogEntry] = []
    @Published var lastError: String?
    /// 실행 중에 설정이 바뀌어 재시작이 필요한지
    @Published private(set) var needsRestart = false

    // 설정 (UserDefaults에 저장)
    @Published var port: Int { didSet { if port != oldValue { settingsChanged() } } }
    @Published var rootPath: String { didSet { if rootPath != oldValue { settingsChanged() } } }
    @Published var allowAnonymous: Bool { didSet { if allowAnonymous != oldValue { settingsChanged() } } }
    @Published private(set) var users: [UserAccount] { didSet { if users != oldValue { settingsChanged() } } }

    private var server: FTPServer!
    private var pendingRestart = false
    private let defaults = UserDefaults.standard
    private let maxLogs = 2000

    private enum Key {
        static let port = "port"
        static let rootPath = "rootPath"
        static let allowAnonymous = "allowAnonymous"
        static let users = "users"
    }

    init() {
        port = defaults.object(forKey: Key.port) as? Int ?? 2121
        rootPath = defaults.string(forKey: Key.rootPath)
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Public").path
        allowAnonymous = defaults.bool(forKey: Key.allowAnonymous)
        if let data = defaults.data(forKey: Key.users),
           let decoded = try? JSONDecoder().decode([UserAccount].self, from: data) {
            users = decoded
        } else {
            users = []
        }

        server = FTPServer { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
    }

    var statusText: String {
        if isStarting { return "시작 중…" }
        if isRunning, let runningPort { return "실행 중 · 포트 \(runningPort)" }
        return "중지됨"
    }

    /// 같은 네트워크에서 접속할 수 있는 주소들
    var connectionURLs: [String] {
        let p = runningPort ?? port
        return NetworkInfo.localIPv4Addresses().map { "ftp://\($0.address):\(p)" }
    }

    // MARK: - 서버 제어

    func start() {
        guard !isRunning, !isStarting else { return }
        guard (1...65535).contains(port) else {
            lastError = "포트는 1~65535 사이여야 합니다."
            return
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
            lastError = "공유 폴더가 존재하지 않습니다: \(rootPath)"
            return
        }
        guard allowAnonymous || !users.isEmpty else {
            lastError = "로그인할 수 있는 계정이 없습니다. 사용자를 추가하거나 익명 접속을 허용하세요."
            return
        }

        lastError = nil
        isStarting = true
        server.start(config: FTPServerConfig(
            port: UInt16(port),
            rootPath: rootPath,
            allowAnonymous: allowAnonymous,
            users: users
        ))
    }

    func stop() {
        guard isRunning || isStarting else { return }
        server.stop()
    }

    /// 서버를 중지하고 첫 화면으로 돌아간다
    func leaveServerMode() {
        pendingRestart = false
        stop()
        mode = nil
    }

    func restart() {
        guard isRunning else { start(); return }
        pendingRestart = true
        server.stop()
    }

    private func handle(_ event: FTPEvent) {
        switch event {
        case .started(let p):
            isStarting = false
            isRunning = true
            runningPort = Int(p)
            needsRestart = false
        case .stopped:
            isStarting = false
            isRunning = false
            runningPort = nil
            clientCount = 0
            needsRestart = false
            if pendingRestart {
                pendingRestart = false
                start()
            }
        case .failed(let message):
            isStarting = false
            isRunning = false
            runningPort = nil
            pendingRestart = false
            lastError = message
            append(LogEntry(level: .error, client: nil, message: message))
        case .log(let entry):
            append(entry)
        case .clientCount(let n):
            clientCount = n
        }
    }

    // MARK: - 로그

    private func append(_ entry: LogEntry) {
        logs.append(entry)
        if logs.count > maxLogs {
            logs.removeFirst(logs.count - maxLogs)
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    // MARK: - 사용자 관리

    /// 성공하면 nil, 실패하면 오류 메시지
    func addUser(username: String, password: String, readOnly: Bool) -> String? {
        let name = username.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "사용자 이름을 입력하세요." }
        if name.contains(" ") { return "사용자 이름에 공백을 넣을 수 없습니다." }
        if ["anonymous", "ftp"].contains(name.lowercased()) { return "'\(name)'은 익명 접속용 이름이라 사용할 수 없습니다." }
        if users.contains(where: { $0.username == name }) { return "이미 있는 사용자 이름입니다." }
        if password.isEmpty { return "비밀번호를 입력하세요." }
        users.append(UserAccount(username: name, password: password, readOnly: readOnly))
        return nil
    }

    func removeUsers(_ ids: Set<UserAccount.ID>) {
        users.removeAll { ids.contains($0.id) }
    }

    func toggleReadOnly(_ ids: Set<UserAccount.ID>) {
        for i in users.indices where ids.contains(users[i].id) {
            users[i].readOnly.toggle()
        }
    }

    // MARK: - 공유 폴더

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        panel.message = "FTP로 공유할 폴더를 선택하세요."
        panel.directoryURL = URL(fileURLWithPath: rootPath)
        if panel.runModal() == .OK, let url = panel.url {
            rootPath = url.path
        }
    }

    func revealFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: rootPath))
    }

    // MARK: - 저장

    private func settingsChanged() {
        defaults.set(port, forKey: Key.port)
        defaults.set(rootPath, forKey: Key.rootPath)
        defaults.set(allowAnonymous, forKey: Key.allowAnonymous)
        if let data = try? JSONEncoder().encode(users) {
            defaults.set(data, forKey: Key.users)
        }
        if isRunning { needsRestart = true }
    }
}
