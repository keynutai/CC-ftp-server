import Foundation

struct FTPReply: Sendable {
    let code: Int
    let lines: [String]

    var message: String { lines.joined(separator: "\n") }
    var isSuccess: Bool { (200..<300).contains(code) }
}

enum FTPClientError: LocalizedError {
    case notConnected
    case timeout
    case connectionClosed
    case connectionFailed(String)
    case badReply(String)
    case server(Int, String)
    case loginFailed(String)
    case passiveFailed
    case localFile(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "서버에 연결되어 있지 않습니다."
        case .timeout: return "응답 시간이 초과되었습니다."
        case .connectionClosed: return "연결이 끊어졌습니다."
        case .connectionFailed(let message): return "연결할 수 없습니다: \(message)"
        case .badReply(let line): return "알 수 없는 서버 응답: \(line)"
        case .server(let code, let message): return "서버 오류 \(code): \(message)"
        case .loginFailed(let message): return "로그인 실패: \(message)"
        case .passiveFailed: return "데이터 연결(패시브 모드)을 열 수 없습니다."
        case .localFile(let path): return "로컬 파일을 만들 수 없습니다: \(path)"
        }
    }
}

/// FTP 클라이언트. 제어 연결 하나를 쓰므로 명령은 한 번에 하나씩 순서대로 실행된다.
actor FTPClient {
    typealias Logger = @Sendable (ClientLogEntry.Kind, String) -> Void
    typealias Progress = @Sendable (Int64) -> Void

    private let registry = ConnectionRegistry()
    private let logger: Logger

    private var control: AsyncConnection?
    private var buffer = Data()
    private var host = ""
    private var supportsMLSD = false
    private var useEPSV = true

    // 명령 직렬화용 잠금
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(logger: @escaping Logger) {
        self.logger = logger
    }

    // MARK: - 공개 API

    func connect(host: String, port: UInt16, username: String, password: String) async throws {
        try await exclusive {
            try await self.performConnect(host: host, port: port, username: username, password: password)
        }
    }

    func currentDirectory() async throws -> String {
        try await exclusive {
            let reply = try await self.command("PWD", expect: 257...257)
            return Self.parseQuoted(reply.message) ?? "/"
        }
    }

    func list(_ path: String) async throws -> [FileItem] {
        try await exclusive { try await self.performList(path) }
    }

    @discardableResult
    func download(remotePath: String, to localURL: URL, progress: @escaping Progress) async throws -> Int64 {
        try await exclusive { try await self.performDownload(remotePath, to: localURL, progress: progress) }
    }

    @discardableResult
    func upload(from localURL: URL, to remotePath: String, progress: @escaping Progress) async throws -> Int64 {
        try await exclusive { try await self.performUpload(localURL, to: remotePath, progress: progress) }
    }

    func makeDirectory(_ path: String) async throws {
        try await exclusive { _ = try await self.command("MKD \(path)", expect: 250...257) }
    }

    /// 폴더를 만들고, 이미 있으면 그대로 둔다
    func makeDirectoryIfNeeded(_ path: String) async throws {
        try await exclusive {
            let reply = try await self.command("MKD \(path)")
            if !reply.isSuccess {
                _ = try await self.command("CWD \(path)", expect: 200...299)
            }
        }
    }

    /// 파일 삭제. 폴더면 안의 내용까지 모두 지운다.
    func delete(_ path: String, isDirectory: Bool) async throws {
        try await exclusive { try await self.performDelete(path, isDirectory: isDirectory) }
    }

    func rename(_ from: String, to: String) async throws {
        try await exclusive {
            _ = try await self.command("RNFR \(from)", expect: 350...350)
            _ = try await self.command("RNTO \(to)", expect: 250...259)
        }
    }

    /// 접속을 끊는다. 진행 중인 전송도 즉시 중단된다.
    func disconnect() async {
        if let control, !busy {
            try? await control.send(Data("QUIT\r\n".utf8))
        }
        closeAll()
        log(.info, "연결 종료")
    }

    // MARK: - 직렬화

    private func exclusive<T>(_ operation: () async throws -> T) async throws -> T {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
        }
        return try await operation()
    }

    // MARK: - 접속

    private func performConnect(host: String, port: UInt16, username: String, password: String) async throws {
        closeAll()
        guard port > 0 else { throw FTPClientError.connectionFailed("잘못된 포트") }

        log(.info, "\(host):\(port)에 연결 중…")
        let conn = AsyncConnection(host: host, port: port)
        registry.add(conn)
        try await conn.open()
        control = conn
        self.host = host
        buffer = Data()
        useEPSV = true

        let welcome = try await readReply()
        guard welcome.code == 220 else { throw FTPClientError.server(welcome.code, welcome.message) }

        let user = username.isEmpty ? "anonymous" : username
        let pass = username.isEmpty && password.isEmpty ? "anonymous@" : password
        var reply = try await command("USER \(user)")
        if reply.code == 331 || reply.code == 332 {
            reply = try await command("PASS \(pass)")
        }
        guard reply.isSuccess else { throw FTPClientError.loginFailed(reply.message) }

        let feat = try await command("FEAT")
        let features = feat.code == 211
            ? feat.lines.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            : []
        supportsMLSD = features.contains { $0.hasPrefix("MLSD") }
        if features.contains(where: { $0.hasPrefix("UTF8") }) {
            _ = try await command("OPTS UTF8 ON")
        }
        _ = try await command("TYPE I")
        log(.info, "로그인 완료")
    }

    private func closeAll() {
        registry.cancelAll()
        control = nil
        buffer = Data()
    }

    // MARK: - 제어 연결

    @discardableResult
    private func command(_ line: String, expect: ClosedRange<Int>? = nil) async throws -> FTPReply {
        guard let control else { throw FTPClientError.notConnected }
        log(.command, line.hasPrefix("PASS ") ? "PASS ****" : line)
        try await control.send(Data((line + "\r\n").utf8))
        let reply = try await readReply()
        if let expect, !expect.contains(reply.code) {
            throw FTPClientError.server(reply.code, reply.message)
        }
        return reply
    }

    private func readLine() async throws -> String {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                var lineData = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                if lineData.last == 0x0D { lineData.removeLast() }
                return String(data: lineData, encoding: .utf8) ?? String(decoding: lineData, as: UTF8.self)
            }
            guard let control else { throw FTPClientError.notConnected }
            guard let data = try await control.receive() else { throw FTPClientError.connectionClosed }
            buffer.append(data)
        }
    }

    /// 한 줄 또는 여러 줄("123-" … "123 ") 응답을 읽는다
    private func readReply() async throws -> FTPReply {
        let first = try await readLine()
        guard first.count >= 3, let code = Int(first.prefix(3)) else {
            throw FTPClientError.badReply(first)
        }
        var lines = [String(first.dropFirst(4))]
        if first.count > 3, first[first.index(first.startIndex, offsetBy: 3)] == "-" {
            let terminator = "\(first.prefix(3)) "
            while true {
                let line = try await readLine()
                if line.hasPrefix(terminator) || line == String(first.prefix(3)) {
                    lines.append(String(line.dropFirst(4)))
                    break
                }
                lines.append(line)
            }
        }
        let reply = FTPReply(code: code, lines: lines)
        log(.response, "\(code) \(lines.filter { !$0.isEmpty }.joined(separator: " | "))")
        return reply
    }

    // MARK: - 데이터 연결

    private func openDataConnection() async throws -> AsyncConnection {
        var port: UInt16?
        if useEPSV {
            let reply = try await command("EPSV")
            if reply.code == 229 {
                port = Self.parseEPSV(reply.message)
            } else {
                useEPSV = false
            }
        }
        if port == nil {
            let reply = try await command("PASV")
            guard reply.code == 227, let p = Self.parsePASV(reply.message) else {
                throw FTPClientError.passiveFailed
            }
            port = p
        }
        guard let port else { throw FTPClientError.passiveFailed }

        // PASV가 돌려준 IP 대신 제어 연결과 같은 호스트로 접속 (NAT 환경 대비)
        let data = AsyncConnection(host: host, port: port)
        registry.add(data)
        do {
            try await data.open()
        } catch {
            finishData(data)
            throw FTPClientError.passiveFailed
        }
        return data
    }

    /// 데이터 연결을 열고 전송 명령을 보낸다 (150/125 응답 확인)
    private func beginTransfer(_ commandLine: String) async throws -> AsyncConnection {
        let data = try await openDataConnection()
        do {
            let reply = try await command(commandLine)
            guard reply.code == 150 || reply.code == 125 else {
                throw FTPClientError.server(reply.code, reply.message)
            }
            return data
        } catch {
            finishData(data)
            throw error
        }
    }

    /// 전송 완료 응답(226)을 읽는다
    private func endTransfer() async throws {
        let reply = try await readReply()
        guard reply.isSuccess else { throw FTPClientError.server(reply.code, reply.message) }
    }

    /// 전송 도중 실패: 데이터 연결을 닫고 서버의 실패 응답을 읽어 제어 연결 순서를 맞춘다
    private func abandon(_ data: AsyncConnection) async {
        finishData(data)
        if control != nil {
            _ = try? await readReply()
        }
    }

    private func finishData(_ data: AsyncConnection) {
        data.close()
        registry.remove(data)
    }

    // MARK: - 작업

    private func performList(_ path: String) async throws -> [FileItem] {
        _ = try await command("CWD \(path)", expect: 200...299)
        let data = try await beginTransfer(supportsMLSD ? "MLSD" : "LIST")
        var raw = Data()
        do {
            while let chunk = try await data.receive() { raw.append(chunk) }
        } catch {
            await abandon(data)
            throw error
        }
        finishData(data)
        try await endTransfer()

        let text = String(data: raw, encoding: .utf8) ?? String(decoding: raw, as: UTF8.self)
        let entries = supportsMLSD ? ListingParser.parseMLSD(text) : ListingParser.parseLIST(text)
        return entries.map { entry in
            FileItem(
                name: entry.name.precomposedStringWithCanonicalMapping,
                path: PathUtil.join(path, entry.name),
                isDirectory: entry.isDirectory,
                size: entry.size,
                modified: entry.modified
            )
        }
    }

    private func performDownload(_ remotePath: String, to url: URL, progress: @escaping Progress) async throws -> Int64 {
        let fm = FileManager.default
        guard fm.createFile(atPath: url.path, contents: nil) else { throw FTPClientError.localFile(url.path) }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        let data: AsyncConnection
        do {
            data = try await beginTransfer("RETR \(remotePath)")
        } catch {
            try? fm.removeItem(at: url)
            throw error
        }

        var total: Int64 = 0
        var throttle = ProgressThrottle(progress)
        do {
            while let chunk = try await data.receive() {
                guard !chunk.isEmpty else { continue }
                try handle.write(contentsOf: chunk)
                total += Int64(chunk.count)
                throttle.report(total)
            }
        } catch {
            await abandon(data)
            throw error
        }
        finishData(data)
        try await endTransfer()
        progress(total)
        return total
    }

    private func performUpload(_ url: URL, to remotePath: String, progress: @escaping Progress) async throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let data = try await beginTransfer("STOR \(remotePath)")
        var total: Int64 = 0
        var throttle = ProgressThrottle(progress)
        do {
            while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
                try await data.send(chunk)
                total += Int64(chunk.count)
                throttle.report(total)
            }
            try await data.sendEndOfStream()
        } catch {
            await abandon(data)
            throw error
        }
        finishData(data)
        try await endTransfer()
        progress(total)
        return total
    }

    private func performDelete(_ path: String, isDirectory: Bool) async throws {
        if isDirectory {
            for child in try await performList(path) {
                try await performDelete(child.path, isDirectory: child.isDirectory)
            }
            _ = try await command("RMD \(path)", expect: 250...259)
        } else {
            _ = try await command("DELE \(path)", expect: 250...259)
        }
    }

    // MARK: - 보조

    private func log(_ kind: ClientLogEntry.Kind, _ text: String) {
        logger(kind, text)
    }

    /// 257 "/path" is current directory → /path ("" 는 " 하나)
    static func parseQuoted(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "\"") else { return nil }
        var result = ""
        var i = text.index(after: start)
        while i < text.endIndex {
            let c = text[i]
            if c == "\"" {
                let next = text.index(after: i)
                if next < text.endIndex, text[next] == "\"" {
                    result.append("\"")
                    i = text.index(after: next)
                    continue
                }
                return result
            }
            result.append(c)
            i = text.index(after: i)
        }
        return nil
    }

    /// "Entering Extended Passive Mode (|||6446|)" → 6446
    static func parseEPSV(_ text: String) -> UInt16? {
        guard let range = text.range(of: "|||") else { return nil }
        return UInt16(text[range.upperBound...].prefix { $0.isNumber })
    }

    /// "Entering Passive Mode (192,168,0,5,195,80)" → 195*256+80
    static func parsePASV(_ text: String) -> UInt16? {
        let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 6 else { return nil }
        let p1 = numbers[numbers.count - 2]
        let p2 = numbers[numbers.count - 1]
        guard (0...255).contains(p1), (0...255).contains(p2) else { return nil }
        return UInt16(p1 * 256 + p2)
    }
}

/// 진행률 콜백을 초당 10회 정도로 제한한다
private struct ProgressThrottle {
    let callback: FTPClient.Progress
    var last = Date.distantPast

    init(_ callback: @escaping FTPClient.Progress) {
        self.callback = callback
    }

    mutating func report(_ value: Int64) {
        let now = Date()
        guard now.timeIntervalSince(last) >= 0.1 else { return }
        last = now
        callback(value)
    }
}
