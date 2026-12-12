import Foundation
import Network

/// 제어 포트에서 접속을 받아 세션을 만들고 관리한다.
final class FTPServer: @unchecked Sendable {
    typealias EventHandler = @Sendable (FTPEvent) -> Void

    private let queue = DispatchQueue(label: "cc.ftp.server")
    private let onEvent: EventHandler
    private var listener: NWListener?
    private var sessions: [UUID: FTPSession] = [:]
    private var config: FTPServerConfig?

    init(onEvent: @escaping EventHandler) {
        self.onEvent = onEvent
    }

    func start(config: FTPServerConfig) {
        queue.async { self.startInternal(config) }
    }

    func stop() {
        queue.async { self.stopInternal(silent: false) }
    }

    // MARK: - 세션에서 호출

    func sessionDidClose(_ session: FTPSession) {
        queue.async {
            if self.sessions.removeValue(forKey: session.id) != nil {
                self.emit(.clientCount(self.sessions.count))
            }
        }
    }

    func log(_ level: LogEntry.Level, _ message: String, client: String? = nil) {
        onEvent(.log(LogEntry(level: level, client: client, message: message)))
    }

    // MARK: - Private

    private func emit(_ event: FTPEvent) {
        onEvent(event)
    }

    private func startInternal(_ config: FTPServerConfig) {
        stopInternal(silent: true)
        self.config = config

        guard config.port > 0, let port = NWEndpoint.Port(rawValue: config.port) else {
            emit(.failed("잘못된 포트 번호입니다."))
            return
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: port)
            listener.stateUpdateHandler = { [weak self] state in
                self?.handleListenerState(state)
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            emit(.failed("서버를 시작할 수 없습니다: \(error.localizedDescription)"))
        }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            let port = listener?.port?.rawValue ?? config?.port ?? 0
            log(.success, "서버 시작됨 (포트 \(port), 공유 폴더: \(config?.rootPath ?? ""))")
            emit(.started(port: port))
        case .failed(let error), .waiting(let error):
            stopInternal(silent: true)
            emit(.failed("포트를 열 수 없습니다: \(error.localizedDescription)"))
        default:
            break
        }
    }

    private func accept(_ conn: NWConnection) {
        guard let config else { conn.cancel(); return }
        let session = FTPSession(connection: conn, config: config, server: self)
        sessions[session.id] = session
        emit(.clientCount(sessions.count))
        session.start()
    }

    private func stopInternal(silent: Bool) {
        let wasRunning = listener != nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil

        let all = Array(sessions.values)
        sessions.removeAll()
        all.forEach { $0.close() }

        if wasRunning {
            emit(.clientCount(0))
            if !silent {
                log(.info, "서버 중지됨")
                emit(.stopped)
            }
        }
    }
}
