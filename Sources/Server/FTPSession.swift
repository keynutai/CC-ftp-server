import Foundation
import Network

/// 클라이언트 하나의 FTP 제어 연결. 모든 처리는 세션 전용 직렬 큐에서 실행된다.
final class FTPSession: @unchecked Sendable {
    let id = UUID()

    private let control: NWConnection
    private let queue = DispatchQueue(label: "cc.ftp.session")
    private let config: FTPServerConfig
    private let fs: FTPFileSystem
    private weak var server: FTPServer?
    private let clientHost: String

    private var inputBuffer = Data()
    private var pendingUser: String?
    private var loggedInUser: String?
    private var readOnly = true
    private var cwd = "/"
    private var renameFrom: URL?
    private var restartOffset: UInt64 = 0
    private var dataChannel: DataChannel?
    private var transferChannel: DataChannel?
    private var closed = false

    private static let chunkSize = 256 * 1024
    private static let anonymousNames: Set<String> = ["anonymous", "ftp"]
    private static let publicCommands: Set<String> = ["USER", "PASS", "QUIT", "SYST", "FEAT", "OPTS", "NOOP", "AUTH", "HELP"]

    init(connection: NWConnection, config: FTPServerConfig, server: FTPServer) {
        self.control = connection
        self.config = config
        self.server = server
        self.fs = FTPFileSystem(rootPath: config.rootPath)
        self.clientHost = NetworkInfo.hostString(connection.endpoint)
    }

    func start() {
        control.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.log(.info, "클라이언트 접속")
                self.reply(220, self.config.welcomeMessage)
                self.receive()
            case .failed, .cancelled:
                self.close()
            default:
                break
            }
        }
        control.start(queue: queue)
    }

    func close() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            dataChannel?.close()
            dataChannel = nil
            transferChannel?.close()
            transferChannel = nil
            control.stateUpdateHandler = nil
            control.cancel()
            log(.info, "접속 종료")
            server?.sessionDidClose(self)
        }
    }

    // MARK: - 제어 연결 입출력

    private func receive() {
        control.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.inputBuffer.append(data)
                self.processBuffer()
            }
            if isComplete || error != nil {
                self.close()
            } else {
                self.receive()
            }
        }
    }

    private func processBuffer() {
        while let newline = inputBuffer.firstIndex(of: 0x0A) {
            var lineData = Data(inputBuffer[inputBuffer.startIndex..<newline])
            inputBuffer = Data(inputBuffer[inputBuffer.index(after: newline)...])
            if lineData.last == 0x0D { lineData.removeLast() }
            lineData = Self.stripTelnetCommands(lineData)
            let line = String(data: lineData, encoding: .utf8) ?? String(decoding: lineData, as: UTF8.self)
            handle(line: line)
        }
        if inputBuffer.count > 16 * 1024 {
            inputBuffer.removeAll()
            reply(500, "Command line too long.")
        }
    }

    private func reply(_ code: Int, _ text: String, then: (() -> Void)? = nil) {
        send("\(code) \(text)\r\n", then: then)
    }

    private func send(_ text: String, then: (() -> Void)? = nil) {
        guard !closed else { return }
        control.send(content: Data(text.utf8), completion: .contentProcessed { _ in then?() })
    }

    private var clientLabel: String {
        if let user = loggedInUser { return "\(user)@\(clientHost)" }
        return clientHost
    }

    private func log(_ level: LogEntry.Level, _ message: String) {
        server?.log(level, message, client: clientLabel)
    }

    // MARK: - 명령 처리

    private func handle(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let cmd = parts[0].uppercased()
        let arg = parts.count > 1 ? String(parts[1]) : ""

        log(.command, cmd == "PASS" ? "PASS ****" : trimmed)

        if loggedInUser == nil && !Self.publicCommands.contains(cmd) {
            reply(530, "Please login with USER and PASS.")
            return
        }

        switch cmd {
        case "USER": handleUSER(arg)
        case "PASS": handlePASS(arg)
        case "QUIT": reply(221, "Goodbye.") { [weak self] in self?.close() }
        case "SYST": reply(215, "UNIX Type: L8")
        case "NOOP": reply(200, "OK.")
        case "HELP": reply(214, "See RFC 959.")
        case "AUTH": reply(502, "TLS is not supported.")
        case "FEAT":
            send("211-Features:\r\n UTF8\r\n SIZE\r\n MDTM\r\n REST STREAM\r\n PASV\r\n EPSV\r\n EPRT\r\n MLST type*;size*;modify*;\r\n MLSD\r\n211 End\r\n")
        case "OPTS":
            if arg.uppercased().hasPrefix("UTF8") { reply(200, "UTF8 mode enabled.") }
            else { reply(501, "Option not supported.") }
        case "TYPE": reply(200, "Type set to \(arg.uppercased()).")
        case "MODE": arg.uppercased() == "S" ? reply(200, "Mode set to S.") : reply(504, "Only stream mode supported.")
        case "STRU": arg.uppercased() == "F" ? reply(200, "Structure set to F.") : reply(504, "Only file structure supported.")

        case "PWD", "XPWD": reply(257, "\"\(cwd.replacingOccurrences(of: "\"", with: "\"\""))\" is the current directory.")
        case "CWD", "XCWD": changeDirectory(arg.isEmpty ? "/" : arg)
        case "CDUP", "XCUP": changeDirectory("..")

        case "PASV": enterPassive(extended: false)
        case "EPSV": enterPassive(extended: true)
        case "PORT": handlePORT(arg)
        case "EPRT": handleEPRT(arg)

        case "LIST", "NLST", "MLSD": sendListing(cmd, arg)
        case "MLST": handleMLST(arg)
        case "SIZE": handleSIZE(arg)
        case "MDTM": handleMDTM(arg)
        case "REST": handleREST(arg)
        case "RETR": retrieve(arg)
        case "STOR": store(arg, append: false)
        case "APPE": store(arg, append: true)
        case "DELE": deleteFile(arg)
        case "MKD", "XMKD": makeDirectory(arg)
        case "RMD", "XRMD": removeDirectory(arg)
        case "RNFR": renameFromPath(arg)
        case "RNTO": renameToPath(arg)
        case "ABOR": abortTransfer()

        default:
            reply(502, "Command not implemented.")
        }
    }

    // MARK: 로그인

    private func handleUSER(_ name: String) {
        loggedInUser = nil
        pendingUser = name
        if Self.anonymousNames.contains(name.lowercased()) && config.allowAnonymous {
            reply(331, "Anonymous login okay, send any password.")
        } else {
            reply(331, "Password required for \(name).")
        }
    }

    private func handlePASS(_ password: String) {
        guard let user = pendingUser else {
            reply(503, "Login with USER first.")
            return
        }
        pendingUser = nil

        if Self.anonymousNames.contains(user.lowercased()) && config.allowAnonymous {
            loggedInUser = "anonymous"
            readOnly = true
            reply(230, "Anonymous user logged in (read-only).")
            log(.success, "익명 사용자 로그인 (읽기 전용)")
            return
        }

        if let account = config.users.first(where: { $0.username == user }), account.verify(password: password) {
            loggedInUser = account.username
            readOnly = account.readOnly
            reply(230, "User \(user) logged in.")
            log(.success, "로그인 성공" + (readOnly ? " (읽기 전용)" : " (읽기/쓰기)"))
        } else {
            log(.warning, "'\(user)' 로그인 실패")
            // 무차별 대입을 늦추기 위해 실패 응답을 지연
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.reply(530, "Login incorrect.")
            }
        }
    }

    // MARK: 경로

    private func resolve(_ arg: String) -> (virtual: String, url: URL)? {
        let vpath = FTPFileSystem.normalize(arg, cwd: cwd)
        guard let url = fs.realURL(for: vpath) else { return nil }
        return (vpath, url)
    }

    private func isDirectory(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func requireWrite() -> Bool {
        if readOnly {
            reply(550, "Permission denied (read-only account).")
            return false
        }
        return true
    }

    private func changeDirectory(_ arg: String) {
        guard let r = resolve(arg), isDirectory(r.url) else {
            reply(550, "No such directory.")
            return
        }
        cwd = r.virtual
        reply(250, "Directory changed to \(r.virtual).")
    }

    // MARK: 데이터 연결 설정

    private func enterPassive(extended: Bool) {
        dataChannel?.close()
        let channel = DataChannel(queue: queue)
        dataChannel = channel
        channel.listen { [weak self] port in
            guard let self else { return }
            guard let port else {
                self.reply(425, "Can't open passive connection.")
                return
            }
            if extended {
                self.reply(229, "Entering Extended Passive Mode (|||\(port)|)")
            } else if let ip = self.localIPv4() {
                let octets = ip.split(separator: ".").joined(separator: ",")
                self.reply(227, "Entering Passive Mode (\(octets),\(port >> 8),\(port & 0xFF)).")
            } else {
                self.reply(425, "PASV not available over IPv6, use EPSV.")
            }
        }
    }

    /// 클라이언트가 접속해 온 이 Mac의 IPv4 주소 (PASV 응답용)
    private func localIPv4() -> String? {
        guard case let .hostPort(host, _)? = control.currentPath?.localEndpoint else { return nil }
        switch host {
        case .ipv4:
            return NetworkInfo.hostString(host)
        case .ipv6(let a):
            if a.asIPv4 != nil { return NetworkInfo.hostString(host) }
            if a.isLoopback { return "127.0.0.1" }
            return nil
        default:
            return nil
        }
    }

    private func handlePORT(_ arg: String) {
        let nums = arg.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard nums.count == 6, nums.allSatisfy({ (0...255).contains($0) }) else {
            reply(501, "Invalid PORT command.")
            return
        }
        let host = nums[0..<4].map(String.init).joined(separator: ".")
        setupActive(host: host, port: UInt16(nums[4] * 256 + nums[5]))
    }

    private func handleEPRT(_ arg: String) {
        // 형식: |1|132.235.1.2|6275|
        guard let delimiter = arg.first else {
            reply(501, "Invalid EPRT command.")
            return
        }
        let fields = arg.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 4, let port = UInt16(fields[3]) else {
            reply(501, "Invalid EPRT command.")
            return
        }
        setupActive(host: fields[2], port: port)
    }

    private func setupActive(host: String, port: UInt16) {
        // FTP bounce 공격 방지: 제어 연결을 맺은 클라이언트 주소로만 접속한다
        guard host == clientHost else {
            reply(504, "Data connection must go to the client address.")
            return
        }
        dataChannel?.close()
        let channel = DataChannel(queue: queue)
        channel.setActive(host: host, port: port)
        dataChannel = channel
        reply(200, "PORT command successful.")
    }

    /// 준비된 데이터 연결을 꺼내 150 응답 후 body를 실행한다.
    private func withDataConnection(_ startMessage: String,
                                    onFailure: (() -> Void)? = nil,
                                    _ body: @escaping (NWConnection, DataChannel) -> Void) {
        guard let channel = dataChannel else {
            onFailure?()
            reply(425, "Use PASV or PORT first.")
            return
        }
        dataChannel = nil
        transferChannel = channel
        reply(150, startMessage)
        channel.obtainConnection { [weak self] conn in
            guard let self else { return }
            guard let conn else {
                onFailure?()
                channel.close()
                if self.transferChannel === channel { self.transferChannel = nil }
                self.reply(425, "Can't open data connection.")
                return
            }
            body(conn, channel)
        }
    }

    private func finishTransfer(_ channel: DataChannel, success: Bool) {
        channel.close()
        // ABOR로 이미 정리된 전송이면 응답하지 않는다
        guard transferChannel === channel else { return }
        transferChannel = nil
        if success { reply(226, "Transfer complete.") }
        else { reply(426, "Connection closed; transfer aborted.") }
    }

    private func abortTransfer() {
        if let channel = transferChannel {
            transferChannel = nil
            channel.close()
            reply(426, "Transfer aborted.")
        }
        dataChannel?.close()
        dataChannel = nil
        reply(226, "ABOR command successful.")
    }

    // MARK: 목록

    private func sendListing(_ cmd: String, _ rawArg: String) {
        var showHidden = cmd == "MLSD"
        var arg = rawArg.trimmingCharacters(in: .whitespaces)
        // "LIST -la" 같은 옵션 제거
        while arg.hasPrefix("-") {
            let end = arg.firstIndex(of: " ") ?? arg.endIndex
            if arg[..<end].contains("a") { showHidden = true }
            arg = String(arg[end...]).trimmingCharacters(in: .whitespaces)
        }

        guard let r = resolve(arg.isEmpty ? "." : arg) else {
            reply(550, "No such file or directory.")
            return
        }

        let entries: [FTPFileSystem.Entry]
        if isDirectory(r.url) {
            entries = fs.list(directory: r.url, showHidden: showHidden)
        } else if cmd != "MLSD", let entry = fs.entry(at: r.url) {
            entries = [entry]
        } else {
            reply(550, "No such directory.")
            return
        }

        let lines: [String]
        switch cmd {
        case "NLST": lines = entries.map(\.name)
        case "MLSD": lines = entries.map { FTPFileSystem.mlsxLine($0) }
        default: lines = entries.map(FTPFileSystem.unixLine)
        }
        let payload = Data(lines.map { $0 + "\r\n" }.joined().utf8)

        withDataConnection("Opening data connection for directory listing.") { [weak self] conn, channel in
            conn.send(content: payload, contentContext: .finalMessage, isComplete: true,
                      completion: .contentProcessed { error in
                self?.finishTransfer(channel, success: error == nil)
            })
        }
    }

    private func handleMLST(_ arg: String) {
        guard let r = resolve(arg.isEmpty ? "." : arg), let entry = fs.entry(at: r.url) else {
            reply(550, "No such file or directory.")
            return
        }
        send("250-Listing \(r.virtual)\r\n \(FTPFileSystem.mlsxLine(entry, name: r.virtual))\r\n250 End\r\n")
    }

    private func handleSIZE(_ arg: String) {
        guard let r = resolve(arg), !isDirectory(r.url), let entry = fs.entry(at: r.url) else {
            reply(550, "File not found.")
            return
        }
        reply(213, "\(entry.size)")
    }

    private func handleMDTM(_ arg: String) {
        guard let r = resolve(arg), let entry = fs.entry(at: r.url) else {
            reply(550, "File not found.")
            return
        }
        reply(213, FTPFileSystem.timestamp(entry.modified))
    }

    private func handleREST(_ arg: String) {
        guard let offset = UInt64(arg.trimmingCharacters(in: .whitespaces)) else {
            reply(501, "Invalid restart offset.")
            return
        }
        restartOffset = offset
        reply(350, "Restarting at \(offset). Send STOR or RETR.")
    }

    // MARK: 다운로드 / 업로드

    private func retrieve(_ arg: String) {
        let offset = restartOffset
        restartOffset = 0

        guard dataChannel != nil else {
            reply(425, "Use PASV or PORT first.")
            return
        }
        guard !arg.isEmpty, let r = resolve(arg), !isDirectory(r.url),
              let handle = FileHandle(forReadingAtPath: r.url.path) else {
            reply(550, "File not found.")
            return
        }
        if offset > 0 {
            do { try handle.seek(toOffset: offset) } catch {
                try? handle.close()
                reply(550, "Invalid restart offset.")
                return
            }
        }

        let size = fs.entry(at: r.url)?.size ?? 0
        let started = Date()
        let path = r.virtual

        withDataConnection("Opening data connection for \(r.url.lastPathComponent) (\(size) bytes).",
                           onFailure: { try? handle.close() }) { [weak self] conn, channel in
            self?.pump(handle: handle, to: conn, sent: 0) { error, sent in
                try? handle.close()
                guard let self else { return }
                if error == nil {
                    self.log(.transfer, "다운로드 완료: \(path) (\(Self.describe(bytes: sent, since: started)))")
                } else {
                    self.log(.warning, "다운로드 중단: \(path)")
                }
                self.finishTransfer(channel, success: error == nil)
            }
        }
    }

    private func pump(handle: FileHandle, to conn: NWConnection, sent: UInt64,
                      completion: @escaping (Error?, UInt64) -> Void) {
        let chunk: Data
        do {
            chunk = try handle.read(upToCount: Self.chunkSize) ?? Data()
        } catch {
            completion(error, sent)
            return
        }

        if chunk.isEmpty {
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true,
                      completion: .contentProcessed { error in completion(error, sent) })
            return
        }

        conn.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if let error {
                completion(error, sent)
                return
            }
            self?.pump(handle: handle, to: conn, sent: sent + UInt64(chunk.count), completion: completion)
        })
    }

    private func store(_ arg: String, append: Bool) {
        let offset = restartOffset
        restartOffset = 0

        guard requireWrite() else { return }
        guard dataChannel != nil else {
            reply(425, "Use PASV or PORT first.")
            return
        }
        guard !arg.isEmpty, let r = resolve(arg), r.virtual != "/", !isDirectory(r.url) else {
            reply(553, "Invalid file name.")
            return
        }

        let fm = FileManager.default
        if !fm.fileExists(atPath: r.url.path) || (!append && offset == 0) {
            guard fm.createFile(atPath: r.url.path, contents: nil) else {
                reply(553, "Cannot create file.")
                return
            }
        }
        guard let handle = FileHandle(forWritingAtPath: r.url.path) else {
            reply(553, "Cannot open file for writing.")
            return
        }
        do {
            if append {
                try handle.seekToEnd()
            } else if offset > 0 {
                try handle.truncate(atOffset: offset)
                try handle.seek(toOffset: offset)
            }
        } catch {
            try? handle.close()
            reply(553, "Cannot write file.")
            return
        }

        let started = Date()
        let path = r.virtual

        withDataConnection("Ready to receive \(r.url.lastPathComponent).",
                           onFailure: { try? handle.close() }) { [weak self] conn, channel in
            self?.drain(conn, into: handle, received: 0) { error, received in
                try? handle.close()
                guard let self else { return }
                if error == nil {
                    self.log(.transfer, "업로드 완료: \(path) (\(Self.describe(bytes: received, since: started)))")
                } else {
                    self.log(.warning, "업로드 중단: \(path)")
                }
                self.finishTransfer(channel, success: error == nil)
            }
        }
    }

    private func drain(_ conn: NWConnection, into handle: FileHandle, received: UInt64,
                       completion: @escaping (Error?, UInt64) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: Self.chunkSize) { [weak self] data, _, isComplete, recvError in
            var total = received
            if let data, !data.isEmpty {
                do {
                    try handle.write(contentsOf: data)
                    total += UInt64(data.count)
                } catch {
                    completion(error, total)
                    return
                }
            }
            if isComplete {
                completion(nil, total)
            } else if let recvError {
                completion(recvError, total)
            } else if let self {
                self.drain(conn, into: handle, received: total, completion: completion)
            }
        }
    }

    // MARK: 파일 관리

    private func deleteFile(_ arg: String) {
        guard requireWrite() else { return }
        guard let r = resolve(arg), exists(r.url), !isDirectory(r.url) else {
            reply(550, "File not found.")
            return
        }
        do {
            try FileManager.default.removeItem(at: r.url)
            log(.info, "파일 삭제: \(r.virtual)")
            reply(250, "File deleted.")
        } catch {
            reply(550, "Delete failed: \(error.localizedDescription)")
        }
    }

    private func makeDirectory(_ arg: String) {
        guard requireWrite() else { return }
        guard !arg.isEmpty, let r = resolve(arg), !exists(r.url) else {
            reply(550, "Cannot create directory.")
            return
        }
        do {
            try FileManager.default.createDirectory(at: r.url, withIntermediateDirectories: false)
            log(.info, "폴더 생성: \(r.virtual)")
            reply(257, "\"\(r.virtual.replacingOccurrences(of: "\"", with: "\"\""))\" created.")
        } catch {
            reply(550, "Cannot create directory: \(error.localizedDescription)")
        }
    }

    private func removeDirectory(_ arg: String) {
        guard requireWrite() else { return }
        guard let r = resolve(arg), r.virtual != "/", isDirectory(r.url) else {
            reply(550, "No such directory.")
            return
        }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: r.url.path)) ?? []
        // RMD는 빈 폴더만 지운다 (.DS_Store만 있으면 빈 폴더로 본다)
        guard contents.allSatisfy({ $0 == ".DS_Store" }) else {
            reply(550, "Directory not empty.")
            return
        }
        do {
            try FileManager.default.removeItem(at: r.url)
            log(.info, "폴더 삭제: \(r.virtual)")
            reply(250, "Directory removed.")
        } catch {
            reply(550, "Cannot remove directory: \(error.localizedDescription)")
        }
    }

    private func renameFromPath(_ arg: String) {
        guard requireWrite() else { return }
        guard let r = resolve(arg), r.virtual != "/", exists(r.url) else {
            reply(550, "File not found.")
            return
        }
        renameFrom = r.url
        reply(350, "Ready for RNTO.")
    }

    private func renameToPath(_ arg: String) {
        guard requireWrite() else { return }
        guard let from = renameFrom else {
            reply(503, "Send RNFR first.")
            return
        }
        renameFrom = nil
        guard !arg.isEmpty, let r = resolve(arg), r.virtual != "/", !exists(r.url) else {
            reply(553, "Invalid target name.")
            return
        }
        do {
            try FileManager.default.moveItem(at: from, to: r.url)
            log(.info, "이름 변경: \(from.lastPathComponent) → \(r.virtual)")
            reply(250, "Rename successful.")
        } catch {
            reply(553, "Rename failed: \(error.localizedDescription)")
        }
    }

    // MARK: - 유틸

    /// ABOR 앞에 붙는 텔넷 IAC 시퀀스(0xFF + 명령 바이트)를 제거한다. 0xFF는 UTF-8에 나오지 않는다.
    private static func stripTelnetCommands(_ data: Data) -> Data {
        guard data.contains(0xFF) else { return data }
        var result = Data()
        var skipNext = false
        for byte in data {
            if skipNext { skipNext = false; continue }
            if byte == 0xFF { skipNext = true; continue }
            result.append(byte)
        }
        return result
    }

    private static func describe(bytes: UInt64, since start: Date) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        let seconds = max(Date().timeIntervalSince(start), 0.001)
        let speed = ByteCountFormatter.string(fromByteCount: Int64(Double(bytes) / seconds), countStyle: .file)
        return "\(size), \(speed)/s"
    }
}
