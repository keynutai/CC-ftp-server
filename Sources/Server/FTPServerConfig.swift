import Foundation

/// 서버 시작 시점의 설정 스냅샷. 서버 스레드에서 안전하게 읽을 수 있도록 값 타입으로 전달한다.
struct FTPServerConfig: Sendable {
    var port: UInt16
    var rootPath: String
    var allowAnonymous: Bool
    var users: [UserAccount]
    var welcomeMessage = "CC FTP Server ready."
}

/// 서버에서 UI로 전달되는 이벤트
enum FTPEvent: Sendable {
    case started(port: UInt16)
    case stopped
    case failed(String)
    case log(LogEntry)
    case clientCount(Int)
}
