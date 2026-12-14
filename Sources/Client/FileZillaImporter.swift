import Foundation

/// 파일질라 사이트 관리자 "내보내기" XML을 읽어 접속 목록으로 바꾼다.
///
/// 형식 (폴더는 무시하고 모든 Server를 평평하게 꺼낸다):
/// ```
/// <FileZilla3><Servers>
///   <Server><Host>…</Host><Port>21</Port><Protocol>0</Protocol><Logontype>1</Logontype>
///           <User>…</User><Pass encoding="base64">…</Pass><Name>…</Name></Server>
///   <Folder>폴더 이름<Server>…</Server><Folder>…</Folder></Folder>
/// </Servers></FileZilla3>
/// ```
enum FileZillaImporter {
    struct ImportedSite {
        let site: FTPSite
        let password: String
    }

    struct Result {
        var sites: [ImportedSite] = []
        /// 지원하지 않는 프로토콜이라 건너뛴 사이트 ("이름 (FTPS)")
        var unsupported: [String] = []
        /// 마스터 비밀번호로 암호화되어 비밀번호를 읽지 못한 사이트 수
        var encryptedPasswords = 0
    }

    enum ImportError: LocalizedError {
        case unreadable(String)
        case notFileZilla

        var errorDescription: String? {
            switch self {
            case .unreadable(let message): return "XML 파일을 읽을 수 없습니다: \(message)"
            case .notFileZilla: return "파일질라에서 내보낸 사이트 관리자 XML 파일이 아닙니다."
            }
        }
    }

    static func parse(_ data: Data) throws -> Result {
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ImportError.unreadable(parser.parserError?.localizedDescription ?? "알 수 없는 오류")
        }
        guard delegate.sawFileZillaRoot else { throw ImportError.notFileZilla }

        var result = Result()
        for server in delegate.servers {
            let host = server["Host", default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty else { continue }
            let name = server["Name", default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = name.isEmpty ? host : name

            // 0: FTP(가능하면 TLS), 6: 암호화 없는 FTP → FTP / 1: SFTP → SFTP. 그 외(FTPS 등)는 건너뜀.
            let protocolCode = Int(server["Protocol", default: "0"].trimmingCharacters(in: .whitespaces)) ?? 0
            let remoteProtocol: RemoteProtocol
            switch protocolCode {
            case 0, 6: remoteProtocol = .ftp
            case 1: remoteProtocol = .sftp
            default:
                result.unsupported.append("\(displayName) (\(protocolName(protocolCode)))")
                continue
            }

            var port = Int(server["Port", default: ""].trimmingCharacters(in: .whitespaces)) ?? remoteProtocol.defaultPort
            if !(1...65535).contains(port) { port = remoteProtocol.defaultPort }

            // Logontype 0 = 익명 (SFTP에는 익명이 없음)
            let anonymous = remoteProtocol == .ftp
                && server["Logontype", default: "1"].trimmingCharacters(in: .whitespaces) == "0"
            let username = anonymous ? "" : server["User", default: ""]
            var password = ""
            if !anonymous, let raw = server["Pass"] {
                switch server["Pass.encoding", default: ""].lowercased() {
                case "base64":
                    let compact = raw.filter { !$0.isWhitespace }
                    password = Data(base64Encoded: compact).map { String(decoding: $0, as: UTF8.self) } ?? ""
                case "crypt":
                    result.encryptedPasswords += 1
                default:
                    password = raw
                }
            }

            result.sites.append(ImportedSite(
                site: FTPSite(name: displayName, host: host, port: port, username: username,
                              protocolType: remoteProtocol),
                password: password
            ))
        }
        return result
    }

    private static func protocolName(_ code: Int) -> String {
        switch code {
        case 1: return "SFTP"
        case 3: return "FTPS"
        case 4: return "FTPES"
        default: return "프로토콜 \(code)"
        }
    }
}

/// Server 요소의 바로 아래 자식 값들을 [태그: 텍스트]로 모은다
private final class ParserDelegate: NSObject, XMLParserDelegate {
    var servers: [[String: String]] = []
    var sawFileZillaRoot = false

    private var current: [String: String]?
    private var depthInServer = 0
    private var currentKey: String?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "FileZilla3" { sawFileZillaRoot = true }

        if current == nil {
            if elementName == "Server" {
                current = [:]
                depthInServer = 0
            }
            return
        }

        depthInServer += 1
        if depthInServer == 1 {
            currentKey = elementName
            text = ""
            if elementName == "Pass" {
                current?["Pass.encoding"] = attributeDict["encoding"] ?? ""
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentKey != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        guard current != nil else { return }

        if depthInServer == 0 {
            if elementName == "Server", let server = current { servers.append(server) }
            current = nil
            return
        }

        if depthInServer == 1, let key = currentKey {
            current?[key] = text
            currentKey = nil
        }
        depthInServer -= 1
    }
}
