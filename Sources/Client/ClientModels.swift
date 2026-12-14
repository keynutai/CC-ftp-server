import Foundation
import Security

/// 접속 목록에 저장되는 사이트. 비밀번호는 키체인에 따로 저장한다.
struct FTPSite: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var host: String
    var port: Int
    var username: String
    var protocolType: RemoteProtocol = .ftp

    var displayAddress: String {
        let user = username.isEmpty ? "anonymous" : username
        return "\(protocolType.scheme)://\(user)@\(host):\(String(port))"
    }
}

extension FTPSite {
    // 예전 버전에 저장된 목록(protocolType 없음)도 FTP로 읽는다
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(Int.self, forKey: .port)
        username = try c.decode(String.self, forKey: .username)
        protocolType = try c.decodeIfPresent(RemoteProtocol.self, forKey: .protocolType) ?? .ftp
    }
}

struct ClientLogEntry: Identifiable, Sendable {
    enum Kind: Sendable {
        case info, command, response, error
    }

    let id = UUID()
    let date = Date()
    let kind: Kind
    let text: String
}

struct TransferItem: Identifiable, Equatable {
    enum Direction {
        case upload, download
    }

    enum Status: Equatable {
        case queued, running, done, cancelled
        case failed(String)
    }

    let id = UUID()
    let direction: Direction
    let name: String
    let source: String
    let destination: String
    let isDirectory: Bool
    let totalBytes: Int64?
    var transferred: Int64 = 0
    var status: Status = .queued
    var currentFile: String?

    var isFinished: Bool {
        switch status {
        case .done, .cancelled, .failed: return true
        case .queued, .running: return false
        }
    }
}

/// 사이트 비밀번호 저장용 키체인 래퍼
enum SitePasswordStore {
    private static let service = "com.cc.ftpserver.sites"

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func save(_ password: String, for id: UUID) {
        let base = query(id.uuidString)
        SecItemDelete(base as CFDictionary)
        guard !password.isEmpty else { return }
        var item = base
        item[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    static func load(for id: UUID) -> String {
        var q = query(id.uuidString)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func delete(for id: UUID) {
        SecItemDelete(query(id.uuidString) as CFDictionary)
    }
}
