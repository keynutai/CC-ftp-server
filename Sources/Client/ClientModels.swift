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

/// 접속 목록 비밀번호 저장소.
///
/// 모든 사이트의 비밀번호를 키체인 항목 하나에 {사이트 ID: 비밀번호} JSON으로 모아 둔다.
/// 사이트마다 항목을 따로 두면, 앱 서명이 바뀔 때 키체인이 사이트 수만큼 허용을 묻기 때문이다.
/// 예전 버전이 사이트마다 따로 저장한 항목은 처음 필요할 때 읽어서 옮기고 지운다.
@MainActor
enum SitePasswordStore {
    private static let service = "com.cc.ftpserver.passwords"
    private static let account = "sites"
    /// 예전 버전: 사이트마다 항목 하나 (account = 사이트 ID)
    private static let legacyService = "com.cc.ftpserver.sites"

    private static var cache: [String: String]?
    /// 아직 옮기지 않은 예전 항목의 사이트 ID (비밀번호는 읽지 않고 목록만 조회하므로 묻지 않는다)
    private static var legacyIDs: Set<String>?

    static func save(_ password: String, for id: UUID) {
        var all = passwords()
        all[id.uuidString] = password.isEmpty ? nil : password
        write(all)
        removeLegacy(id.uuidString)
    }

    static func load(for id: UUID) -> String {
        let key = id.uuidString
        var all = passwords()
        if let password = all[key] { return password }

        // 예전 항목이 있으면 한 번 읽어서 옮긴다 (이때만 키체인이 허용을 물을 수 있다)
        guard legacy().contains(key) else { return "" }
        guard let password = readLegacy(key) else { return "" }
        all[key] = password
        write(all)
        removeLegacy(key)
        return password
    }

    static func delete(for id: UUID) {
        var all = passwords()
        if all.removeValue(forKey: id.uuidString) != nil { write(all) }
        removeLegacy(id.uuidString)
    }

    // MARK: - 새 저장 방식 (항목 하나)

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func passwords() -> [String: String] {
        if let cache { return cache }
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        var loaded: [String: String] = [:]
        if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            loaded = decoded
        }
        cache = loaded
        return loaded
    }

    private static func write(_ all: [String: String]) {
        cache = all
        guard let data = try? JSONEncoder().encode(all) else { return }
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "kFTP 접속 목록 비밀번호"
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    // MARK: - 예전 저장 방식 (사이트마다 항목)

    private static func legacy() -> Set<String> {
        if let legacyIDs { return legacyIDs }
        // 속성만 조회하면 비밀번호를 꺼내지 않으므로 키체인이 묻지 않는다
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyService,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        var ids = Set<String>()
        if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
           let items = result as? [[String: Any]] {
            for item in items {
                if let account = item[kSecAttrAccount as String] as? String { ids.insert(account) }
            }
        }
        legacyIDs = ids
        return ids
    }

    private static func legacyQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyService,
            kSecAttrAccount as String: key,
        ]
    }

    private static func readLegacy(_ key: String) -> String? {
        var q = legacyQuery(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            // 거부했거나 읽지 못했으면 이번 실행에서는 다시 묻지 않는다
            legacyIDs?.remove(key)
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func removeLegacy(_ key: String) {
        guard legacy().contains(key) else { return }
        SecItemDelete(legacyQuery(key) as CFDictionary)
        legacyIDs?.remove(key)
    }
}
