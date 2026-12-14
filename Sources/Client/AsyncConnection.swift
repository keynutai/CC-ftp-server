import Foundation
import Network

/// NWConnection을 async/await로 쓰기 위한 래퍼 (FTP 클라이언트 제어·데이터 연결용)
final class AsyncConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "kftp.client.connection")

    init(host: String, port: UInt16) {
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? .any,
            using: .tcp
        )
    }

    /// 연결이 준비될 때까지 기다린다
    func open(timeout: TimeInterval = 15) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            // resumed는 queue 위에서만 읽고 쓴다
            var resumed = false
            let finish: (Result<Void, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                cont.resume(with: result)
            }
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    finish(.success(()))
                case .failed(let error):
                    finish(.failure(FTPClientError.connectionFailed(error.localizedDescription)))
                case .waiting(let error):
                    // 연결 거부 등: 재시도하지 않고 실패로 처리
                    finish(.failure(FTPClientError.connectionFailed(error.localizedDescription)))
                    self?.connection.cancel()
                case .cancelled:
                    finish(.failure(FTPClientError.connectionClosed))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard !resumed else { return }
                finish(.failure(FTPClientError.timeout))
                self?.connection.cancel()
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    /// 보낼 데이터가 끝났음을 알린다 (업로드 종료)
    func sendEndOfStream() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    /// 받은 데이터. 상대가 연결을 닫았으면 nil.
    func receive(maximumLength: Int = 256 * 1024) async throws -> Data? {
        // 마지막 데이터와 종료 신호가 함께 온 뒤에는 더 읽지 않는다
        // (다시 읽으면 ENODATA "No message available on STREAM" 오류가 난다)
        if endLock.withLock({ reachedEnd }) { return nil }

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { [weak self] data, _, isComplete, error in
                if isComplete { self?.markEnded() }
                if let data, !data.isEmpty {
                    cont.resume(returning: data)
                } else if isComplete || Self.isEndOfStream(error) {
                    cont.resume(returning: nil)
                } else if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: Data())
                }
            }
        }
    }

    private let endLock = NSLock()
    private var reachedEnd = false

    private func markEnded() {
        endLock.withLock { reachedEnd = true }
    }

    /// 상대가 이미 닫은 스트림을 읽을 때의 오류는 정상 종료로 본다
    private static func isEndOfStream(_ error: NWError?) -> Bool {
        if case .posix(let code)? = error { return code == .ENODATA }
        return false
    }

    func close() {
        connection.cancel()
    }
}

/// 열려 있는 연결을 모아 두었다가 한 번에 끊기 위한 목록 (스레드 안전)
final class ConnectionRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ObjectIdentifier: AsyncConnection] = [:]

    func add(_ connection: AsyncConnection) {
        lock.withLock { items[ObjectIdentifier(connection)] = connection }
    }

    func remove(_ connection: AsyncConnection) {
        lock.withLock { items[ObjectIdentifier(connection)] = nil }
    }

    func cancelAll() {
        let all: [AsyncConnection] = lock.withLock {
            let values = Array(items.values)
            items.removeAll()
            return values
        }
        all.forEach { $0.close() }
    }
}
