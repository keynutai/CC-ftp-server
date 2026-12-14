import Foundation
import CryptoKit
import Citadel
import NIOCore
import NIOSSH

/// SFTP 클라이언트 (Citadel 라이브러리 사용, 비밀번호 로그인)
actor SFTPRemoteClient: RemoteClient {
    private let logger: FTPClient.Logger
    private var ssh: SSHClient?
    private var sftp: SFTPClient?

    private static let readChunk: UInt32 = 256 * 1024
    private static let writeChunk = 64 * 1024

    init(logger: @escaping FTPClient.Logger) {
        self.logger = logger
    }

    // MARK: - 접속

    func connect(host: String, port: UInt16, username: String, password: String) async throws {
        guard !username.isEmpty else {
            throw RemoteClientError.message("SFTP 접속에는 사용자 이름이 필요합니다.")
        }
        logger(.info, "\(host):\(port)에 SFTP로 연결 중…")

        let validator = HostKeyValidator(host: host, port: Int(port), logger: logger)
        var settings = SSHClientSettings(
            host: host,
            port: Int(port),
            authenticationMethod: { .passwordBased(username: username, password: password) },
            hostKeyValidator: .custom(validator)
        )
        settings.connectTimeout = .seconds(15)
        // 기본값(AES-GCM 등 최신 알고리즘만)에 aes128-ctr, diffie-hellman-group14, RSA 호스트 키를 더한다.
        // dropbear나 오래된 서버처럼 AES-GCM을 지원하지 않는 서버도 접속할 수 있다.
        settings.algorithms = .all

        do {
            let client = try await SSHClient.connect(to: settings)
            ssh = client
            sftp = try await client.openSFTP()
            logger(.info, "로그인 완료")
        } catch {
            await disconnect()
            if validator.keyChanged { throw RemoteClientError.hostKeyChanged(host: host, port: Int(port)) }
            throw Self.translate(error)
        }
    }

    func disconnect() async {
        let sftp = self.sftp
        let ssh = self.ssh
        self.sftp = nil
        self.ssh = nil
        if sftp != nil || ssh != nil {
            try? await sftp?.close()
            try? await ssh?.close()
            logger(.info, "연결 종료")
        }
    }

    // MARK: - 탐색

    func currentDirectory() async throws -> String {
        try await run { try await $0.getRealPath(atPath: ".") }
    }

    func list(_ path: String) async throws -> [FileItem] {
        let sftp = try requireSFTP()
        logger(.command, "LIST \(path)")
        let names = try await run { try await $0.listDirectory(atPath: path) }

        var items: [FileItem] = []
        for component in names.flatMap(\.components) {
            let name = component.filename
            if name == "." || name == ".." { continue }
            let full = PathUtil.join(path, name)
            let attrs = component.attributes
            var isDir = Self.isDirectory(attrs, longname: component.longname)
            // 심볼릭 링크는 가리키는 대상이 폴더인지 확인
            if Self.isSymlink(attrs), let target = try? await sftp.getAttributes(at: full) {
                isDir = Self.isDirectory(target, longname: "")
            }
            items.append(FileItem(
                name: name.precomposedStringWithCanonicalMapping,
                path: full,
                isDirectory: isDir,
                size: isDir ? nil : attrs.size.map { Int64($0) },
                modified: attrs.accessModificationTime?.modificationTime
            ))
        }
        logger(.response, "\(items.count)개 항목")
        return items
    }

    // MARK: - 전송

    @discardableResult
    func download(remotePath: String, to localURL: URL, progress: @escaping RemoteClient.Progress) async throws -> Int64 {
        logger(.command, "GET \(remotePath)")
        let file = try await run { try await $0.openFile(filePath: remotePath, flags: .read) }

        let fm = FileManager.default
        guard fm.createFile(atPath: localURL.path, contents: nil) else {
            try? await file.close()
            throw FTPClientError.localFile(localURL.path)
        }
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }

        var offset: UInt64 = 0
        var throttle = ProgressThrottle(progress)
        do {
            while true {
                let buffer = try await file.read(from: offset, length: Self.readChunk)
                if buffer.readableBytes == 0 { break }
                try handle.write(contentsOf: Data(buffer.readableBytesView))
                offset += UInt64(buffer.readableBytes)
                throttle.report(Int64(offset))
            }
            try await file.close()
        } catch {
            try? await file.close()
            throw Self.translate(error)
        }
        progress(Int64(offset))
        logger(.response, "다운로드 \(offset) 바이트")
        return Int64(offset)
    }

    @discardableResult
    func upload(from localURL: URL, to remotePath: String, progress: @escaping RemoteClient.Progress) async throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }

        logger(.command, "PUT \(remotePath)")
        let file = try await run {
            try await $0.openFile(filePath: remotePath, flags: [.write, .create, .truncate])
        }

        var offset: UInt64 = 0
        var throttle = ProgressThrottle(progress)
        do {
            while let chunk = try handle.read(upToCount: Self.writeChunk), !chunk.isEmpty {
                try await file.write(ByteBuffer(bytes: chunk), at: offset)
                offset += UInt64(chunk.count)
                throttle.report(Int64(offset))
            }
            try await file.close()
        } catch {
            try? await file.close()
            throw Self.translate(error)
        }
        progress(Int64(offset))
        logger(.response, "업로드 \(offset) 바이트")
        return Int64(offset)
    }

    // MARK: - 파일 관리

    func makeDirectory(_ path: String) async throws {
        logger(.command, "MKDIR \(path)")
        try await run { try await $0.createDirectory(atPath: path) }
    }

    func makeDirectoryIfNeeded(_ path: String) async throws {
        do {
            try await makeDirectory(path)
        } catch {
            // 이미 있는 폴더면 그대로 진행
            let sftp = try requireSFTP()
            guard let attrs = try? await sftp.getAttributes(at: path),
                  Self.isDirectory(attrs, longname: "") else { throw error }
        }
    }

    func delete(_ path: String, isDirectory: Bool) async throws {
        if isDirectory {
            for child in try await list(path) {
                try await delete(child.path, isDirectory: child.isDirectory)
            }
            logger(.command, "RMDIR \(path)")
            try await run { try await $0.rmdir(at: path) }
        } else {
            logger(.command, "RM \(path)")
            try await run { try await $0.remove(at: path) }
        }
    }

    func rename(_ from: String, to: String) async throws {
        logger(.command, "RENAME \(from) → \(to)")
        try await run { try await $0.rename(at: from, to: to) }
    }

    // MARK: - 보조

    private func requireSFTP() throws -> SFTPClient {
        guard let sftp else { throw FTPClientError.notConnected }
        return sftp
    }

    /// SFTP 작업을 실행하고, 오류는 읽기 쉬운 메시지로 바꾼다
    private func run<T>(_ operation: (SFTPClient) async throws -> T) async throws -> T {
        let sftp = try requireSFTP()
        do {
            return try await operation(sftp)
        } catch {
            let translated = Self.translate(error)
            logger(.error, translated.localizedDescription)
            throw translated
        }
    }

    private static func isDirectory(_ attrs: SFTPFileAttributes, longname: String) -> Bool {
        if let perms = attrs.permissions { return perms & 0o170000 == 0o040000 }
        return longname.hasPrefix("d")
    }

    private static func isSymlink(_ attrs: SFTPFileAttributes) -> Bool {
        guard let perms = attrs.permissions else { return false }
        return perms & 0o170000 == 0o120000
    }

    static func translate(_ error: Error) -> Error {
        if error is RemoteClientError || error is FTPClientError { return error }
        if let nio = error as? NIOSSHError {
            switch nio.type {
            case .keyExchangeNegotiationFailure:
                return RemoteClientError.message("서버와 함께 쓸 수 있는 암호화 방식이 없습니다. (\(nio))")
            case .tcpShutdown:
                return RemoteClientError.message("서버가 연결을 끊었습니다. (\(nio))")
            default:
                return RemoteClientError.message("SSH 오류: \(nio)")
            }
        }
        if let ssh = error as? SSHClientError {
            switch ssh {
            case .allAuthenticationOptionsFailed:
                return RemoteClientError.message("사용자 이름 또는 비밀번호가 틀렸습니다.")
            case .unsupportedPasswordAuthentication:
                return RemoteClientError.message("이 서버는 비밀번호 로그인을 허용하지 않습니다.")
            default:
                return RemoteClientError.message("SSH 오류: \(ssh)")
            }
        }
        if let sftp = error as? SFTPError {
            switch sftp {
            case .errorStatus(let status):
                return RemoteClientError.message(status.message.isEmpty ? "\(status.errorCode)" : status.message)
            case .connectionClosed:
                return FTPClientError.connectionClosed
            default:
                return RemoteClientError.message("SFTP 오류: \(sftp)")
            }
        }
        if error is InvalidHostKey {
            return RemoteClientError.message("서버의 호스트 키를 확인할 수 없습니다.")
        }
        // 설명이 없는 오류는 "error 1"처럼만 보이므로 내용을 그대로 보여 준다
        if error is LocalizedError { return error }
        return RemoteClientError.message(String(describing: error))
    }
}

enum RemoteClientError: LocalizedError {
    case message(String)
    case hostKeyChanged(host: String, port: Int)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        case .hostKeyChanged(let host, let port):
            return """
            \(host):\(port) 서버의 호스트 키가 예전에 저장한 키와 다릅니다. \
            서버를 다시 설치했거나, 누군가 중간에서 접속을 가로채고 있을 수 있습니다. \
            서버 관리자에게 확인한 뒤, 맞다면 접속 목록에서 이 접속을 오른쪽 클릭해 \
            '저장된 호스트 키 지우기'를 누르고 다시 접속하세요.
            """
        }
    }
}

/// 처음 접속한 서버의 호스트 키를 저장해 두고, 다음 접속부터 같은 키인지 확인한다 (TOFU)
final class HostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let storeKey: String
    private let logger: FTPClient.Logger
    private let lock = NSLock()
    private var changed = false

    var keyChanged: Bool { lock.withLock { changed } }

    init(host: String, port: Int, logger: @escaping FTPClient.Logger) {
        self.storeKey = HostKeyStore.key(host: host, port: port)
        self.logger = logger
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let presented = String(openSSHPublicKey: hostKey)
        let fingerprint = HostKeyStore.fingerprint(presented)
        if let saved = HostKeyStore.savedKey(for: storeKey) {
            if saved == presented {
                validationCompletePromise.succeed(())
            } else {
                lock.withLock { changed = true }
                logger(.error, "호스트 키가 바뀌었습니다: \(fingerprint)")
                validationCompletePromise.fail(RemoteClientError.message("호스트 키가 바뀌었습니다."))
            }
        } else {
            HostKeyStore.save(presented, for: storeKey)
            logger(.info, "새 서버의 호스트 키를 저장했습니다: \(fingerprint)")
            validationCompletePromise.succeed(())
        }
    }
}

/// 저장된 SFTP 호스트 키 (UserDefaults)
enum HostKeyStore {
    private static let defaultsKey = "sftp.knownHosts"
    private static let lock = NSLock()

    static func key(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    static func savedKey(for key: String) -> String? {
        lock.withLock { all()[key] }
    }

    static func save(_ value: String, for key: String) {
        lock.withLock {
            var hosts = all()
            hosts[key] = value
            UserDefaults.standard.set(hosts, forKey: defaultsKey)
        }
    }

    static func forget(host: String, port: Int) {
        lock.withLock {
            var hosts = all()
            hosts[key(host: host, port: port)] = nil
            UserDefaults.standard.set(hosts, forKey: defaultsKey)
        }
    }

    /// "ssh-ed25519 AAAA…" → "SHA256:…" (ssh-keygen -l 과 같은 형식)
    static func fingerprint(_ openSSHKey: String) -> String {
        let parts = openSSHKey.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return openSSHKey }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    private static func all() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }
}
