import Foundation

/// 접속 방식
enum RemoteProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case ftp
    case sftp

    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
    var defaultPort: Int { self == .ftp ? 21 : 22 }
    var scheme: String { rawValue }
}

/// FTP·SFTP 클라이언트가 공통으로 제공하는 기능. 경로는 "/"로 구분된 절대 경로.
protocol RemoteClient: AnyObject, Sendable {
    typealias Progress = @Sendable (Int64) -> Void

    func currentDirectory() async throws -> String
    func list(_ path: String) async throws -> [FileItem]
    @discardableResult
    func download(remotePath: String, to localURL: URL, progress: @escaping Progress) async throws -> Int64
    @discardableResult
    func upload(from localURL: URL, to remotePath: String, progress: @escaping Progress) async throws -> Int64
    func makeDirectory(_ path: String) async throws
    func makeDirectoryIfNeeded(_ path: String) async throws
    /// 폴더면 안의 내용까지 모두 지운다
    func delete(_ path: String, isDirectory: Bool) async throws
    func rename(_ from: String, to: String) async throws
    func disconnect() async
}

extension FTPClient: RemoteClient {}

/// 진행률 콜백을 초당 10회 정도로 제한한다
struct ProgressThrottle {
    let callback: @Sendable (Int64) -> Void
    var last = Date.distantPast

    init(_ callback: @escaping @Sendable (Int64) -> Void) {
        self.callback = callback
    }

    mutating func report(_ value: Int64) {
        let now = Date()
        guard now.timeIntervalSince(last) >= 0.1 else { return }
        last = now
        callback(value)
    }
}
