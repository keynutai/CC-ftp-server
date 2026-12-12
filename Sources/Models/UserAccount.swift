import Foundation
import CryptoKit

/// FTP 로그인 계정. 비밀번호는 원문 대신 salt + SHA256 해시로 저장한다.
struct UserAccount: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var username: String
    var passwordHash: String
    var salt: String
    var readOnly: Bool

    init(username: String, password: String, readOnly: Bool) {
        let newSalt = UUID().uuidString
        self.username = username
        self.salt = newSalt
        self.passwordHash = UserAccount.hash(password: password, salt: newSalt)
        self.readOnly = readOnly
    }

    func verify(password: String) -> Bool {
        UserAccount.hash(password: password, salt: salt) == passwordHash
    }

    static func hash(password: String, salt: String) -> String {
        let digest = SHA256.hash(data: Data((salt + password).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
