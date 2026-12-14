import Foundation

/// 로컬·원격 공통 파일 항목. path는 "/"로 구분된 절대 경로.
struct FileItem: Identifiable, Hashable, Sendable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64?
    let modified: Date?

    var id: String { path }
}

enum PathUtil {
    static func join(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    static func parent(_ path: String) -> String {
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard trimmed != "/", let idx = trimmed.lastIndex(of: "/") else { return "/" }
        let result = String(trimmed[..<idx])
        return result.isEmpty ? "/" : result
    }

    static func name(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    /// 서버로 보낼 이름은 조합형(NFC)으로 맞춘다 (macOS 로컬 이름은 NFD)
    static func remoteName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
    }
}

/// 로컬 폴더 목록
enum LocalFiles {
    static func list(_ path: String, showHidden: Bool) throws -> [FileItem] {
        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: path)
        return names
            .filter { showHidden || !$0.hasPrefix(".") }
            .compactMap { name -> FileItem? in
                let full = PathUtil.join(path, name)
                guard let attrs = try? fm.attributesOfItem(atPath: full) else { return nil }
                let type = attrs[.type] as? FileAttributeType
                var isDir = type == .typeDirectory
                if type == .typeSymbolicLink {
                    var d: ObjCBool = false
                    isDir = fm.fileExists(atPath: full, isDirectory: &d) && d.boolValue
                }
                return FileItem(
                    name: name,
                    path: full,
                    isDirectory: isDir,
                    size: isDir ? nil : (attrs[.size] as? NSNumber)?.int64Value,
                    modified: attrs[.modificationDate] as? Date
                )
            }
    }
}
