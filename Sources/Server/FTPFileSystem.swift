import Foundation

/// FTP 가상 경로("/a/b")와 공유 폴더 안의 실제 경로를 연결하고, 목록 출력 형식을 만든다.
struct FTPFileSystem {
    struct Entry {
        let name: String
        let isDirectory: Bool
        let size: UInt64
        let modified: Date
        let permissions: Int
    }

    let rootURL: URL

    init(rootPath: String) {
        rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
    }

    /// 현재 디렉터리를 기준으로 경로를 합치고 ".", ".."를 정리한다. 결과는 항상 "/"로 시작하며 루트 위로 올라가지 않는다.
    static func normalize(_ path: String, cwd: String) -> String {
        let combined = path.hasPrefix("/") ? path : cwd + "/" + path
        var parts: [String] = []
        for comp in combined.split(separator: "/", omittingEmptySubsequences: true) {
            if comp == "." { continue }
            if comp == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(comp))
        }
        return precomposed("/" + parts.joined(separator: "/"))
    }

    /// macOS 파일 시스템은 한글을 자모 분리형(NFD)으로 돌려준다.
    /// Windows 등 대부분의 FTP 클라이언트는 조합형(NFC)을 기대하므로 내보내기 전에 변환한다.
    /// (APFS는 정규화 형식을 구분하지 않으므로 NFC 경로로도 같은 파일을 찾는다.)
    static func precomposed(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping
    }

    /// 가상 경로를 실제 URL로 바꾼다. 심볼릭 링크 등으로 공유 폴더 밖을 가리키면 nil.
    func realURL(for virtualPath: String) -> URL? {
        var url = rootURL
        for comp in virtualPath.split(separator: "/") {
            url.appendPathComponent(String(comp))
        }

        let fm = FileManager.default
        let isLink = (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
        if isLink && !fm.fileExists(atPath: url.path) { return nil } // 끊어진 링크

        let checked = fm.fileExists(atPath: url.path)
            ? url.resolvingSymlinksInPath()
            : url.deletingLastPathComponent().resolvingSymlinksInPath()

        let root = rootURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard checked.path == root || checked.path.hasPrefix(prefix) else { return nil }
        return url
    }

    func entry(at url: URL) -> Entry? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let type = attrs[.type] as? FileAttributeType
        var isDir = type == .typeDirectory
        if type == .typeSymbolicLink {
            var d: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &d) { isDir = d.boolValue }
        }
        return Entry(
            name: Self.precomposed(url.lastPathComponent),
            isDirectory: isDir,
            size: (attrs[.size] as? NSNumber)?.uint64Value ?? 0,
            modified: attrs[.modificationDate] as? Date ?? Date(),
            permissions: (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
        )
    }

    func list(directory url: URL, showHidden: Bool) -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names
            .filter { showHidden || !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .compactMap { entry(at: url.appendingPathComponent($0)) }
    }

    // MARK: - 출력 형식

    /// `ls -l` 형식 (LIST)
    static func unixLine(_ e: Entry) -> String {
        let type = e.isDirectory ? "d" : "-"
        let size = String(format: "%12llu", e.size)
        return "\(type)\(permissionString(e.permissions)) 1 ftp ftp \(size) \(lsDate(e.modified)) \(e.name)"
    }

    /// RFC 3659 형식 (MLSD / MLST)
    static func mlsxLine(_ e: Entry, name: String? = nil) -> String {
        let type = e.isDirectory ? "dir" : "file"
        return "type=\(type);size=\(e.size);modify=\(timestamp(e.modified)); \(name ?? e.name)"
    }

    /// YYYYMMDDHHMMSS (UTC) — MDTM / MLSD에서 사용
    static func timestamp(_ date: Date) -> String {
        timestampFormatter.string(from: date)
    }

    private static func permissionString(_ p: Int) -> String {
        let chars: [Character] = ["r", "w", "x"]
        var s = ""
        for bit in (0..<9).reversed() {
            s.append((p & (1 << bit)) != 0 ? chars[(8 - bit) % 3] : "-")
        }
        return s
    }

    private static func lsDate(_ date: Date) -> String {
        let sixMonths: TimeInterval = 180 * 24 * 3600
        return abs(date.timeIntervalSinceNow) < sixMonths
            ? recentFormatter.string(from: date)
            : oldFormatter.string(from: date)
    }

    private static func makeFormatter(_ format: String, utc: Bool = false) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        if utc { f.timeZone = TimeZone(identifier: "UTC") }
        return f
    }

    private static let recentFormatter = makeFormatter("MMM dd HH:mm")
    private static let oldFormatter = makeFormatter("MMM dd  yyyy")
    private static let timestampFormatter = makeFormatter("yyyyMMddHHmmss", utc: true)
}
