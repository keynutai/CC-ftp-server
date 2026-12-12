import Foundation

struct LogEntry: Identifiable, Sendable {
    enum Level: String, Sendable {
        case info, success, warning, error, command, transfer
    }

    let id = UUID()
    let date = Date()
    let level: Level
    let client: String?
    let message: String
}
