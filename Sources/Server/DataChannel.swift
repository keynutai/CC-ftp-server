import Foundation
import Network

/// FTP 데이터 연결 하나 (패시브: 서버가 대기 / 액티브: 서버가 클라이언트로 접속).
/// 모든 메서드는 소유 세션의 큐에서 호출된다.
final class DataChannel: @unchecked Sendable {
    private let queue: DispatchQueue
    private var listener: NWListener?
    private var connection: NWConnection?
    private var activeTarget: (host: String, port: UInt16)?
    private var isReady = false
    private var hasFailed = false
    private var closed = false
    private var waiter: ((NWConnection?) -> Void)?
    private var timeoutItem: DispatchWorkItem?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    /// 패시브 모드: 임의 포트에서 대기하고, 포트가 정해지면 onReady로 알린다.
    func listen(onReady: @escaping (UInt16?) -> Void) {
        do {
            let listener = try NWListener(using: .tcp, on: .any)
            self.listener = listener
            var reported = false
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                switch state {
                case .ready:
                    if !reported { reported = true; onReady(listener?.port?.rawValue) }
                case .failed:
                    if !reported { reported = true; onReady(nil) }
                    self?.fail()
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            listener.start(queue: queue)
        } catch {
            onReady(nil)
        }
    }

    /// 액티브 모드: 전송 명령이 왔을 때 이 주소로 접속한다.
    func setActive(host: String, port: UInt16) {
        activeTarget = (host, port)
    }

    /// 데이터 연결이 준비되면 handler(conn), 실패/시간 초과면 handler(nil)
    func obtainConnection(timeout seconds: Double = 20, _ handler: @escaping (NWConnection?) -> Void) {
        waiter = handler
        if closed || hasFailed { fail(); return }

        if let target = activeTarget, connection == nil, let port = NWEndpoint.Port(rawValue: target.port) {
            attach(NWConnection(host: NWEndpoint.Host(target.host), port: port, using: .tcp))
        }
        if isReady { deliver(); return }

        let item = DispatchWorkItem { [weak self] in self?.fail() }
        timeoutItem = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func close() {
        closed = true
        timeoutItem?.cancel()
        waiter = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }

    // MARK: - Private

    private func accept(_ conn: NWConnection) {
        guard connection == nil, !closed else { conn.cancel(); return }
        // 첫 연결만 받고 대기 소켓은 닫는다
        listener?.newConnectionHandler = nil
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        attach(conn)
    }

    private func attach(_ conn: NWConnection) {
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.isReady = true
                self.deliver()
            case .failed, .cancelled:
                if !self.isReady { self.fail() }
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func deliver() {
        guard isReady, let connection, let handler = waiter else { return }
        waiter = nil
        timeoutItem?.cancel()
        handler(connection)
    }

    private func fail() {
        hasFailed = true
        timeoutItem?.cancel()
        if let handler = waiter {
            waiter = nil
            handler(nil)
        }
    }
}
