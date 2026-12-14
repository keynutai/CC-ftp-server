import Foundation

/// 서버 목록 한 줄을 해석한 결과
struct ParsedEntry {
    let name: String
    let isDirectory: Bool
    let size: Int64?
    let modified: Date?
}

/// MLSD(RFC 3659)와 LIST(Unix `ls -l`, Windows/IIS DOS 형식) 응답을 해석한다.
enum ListingParser {
    static func parseMLSD(_ text: String) -> [ParsedEntry] {
        lines(text).compactMap { line in
            // "type=file;size=10;modify=20261213022300; 이름"
            guard let space = line.firstIndex(of: " ") else { return nil }
            let name = String(line[line.index(after: space)...])
            var facts: [String: String] = [:]
            for fact in line[..<space].split(separator: ";") {
                let kv = fact.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { facts[kv[0].lowercased()] = String(kv[1]) }
            }
            let type = facts["type"]?.lowercased() ?? "file"
            if type == "cdir" || type == "pdir" || name == "." || name == ".." { return nil }
            let isDir = type == "dir"
            return ParsedEntry(
                name: name,
                isDirectory: isDir,
                size: isDir ? nil : facts["size"].flatMap { Int64($0) },
                modified: facts["modify"].flatMap { mlsdDate($0) }
            )
        }
    }

    static func parseLIST(_ text: String) -> [ParsedEntry] {
        lines(text).compactMap { parseUnix($0) ?? parseDOS($0) }
    }

    // MARK: - Unix 형식

    /// "drwxr-xr-x 1 owner group 4096 Dec 13 02:23 name" (group 없는 형식도 허용)
    static func parseUnix(_ line: String) -> ParsedEntry? {
        guard let first = line.first, "dl-bcps".contains(first) else { return nil }
        for count in [8, 7] {
            guard let parsed = fields(Substring(line), count: count), !parsed.rest.isEmpty else { continue }
            let f = parsed.fields
            let sizeIndex = count - 4
            let monthIndex = count - 3
            guard let size = Int64(f[sizeIndex]), isMonth(f[monthIndex]) else { continue }

            let perms = f[0]
            let isLink = perms.hasPrefix("l")
            var name = String(parsed.rest)
            if isLink, let arrow = name.range(of: " -> ") {
                name = String(name[..<arrow.lowerBound])
            }
            if name == "." || name == ".." { return nil }

            let isDir = perms.hasPrefix("d") || isLink
            return ParsedEntry(
                name: name,
                isDirectory: isDir,
                size: isDir ? nil : size,
                modified: unixDate(month: f[monthIndex], day: f[monthIndex + 1], timeOrYear: f[monthIndex + 2])
            )
        }
        return nil
    }

    // MARK: - DOS 형식

    /// "12-13-26  02:23AM       <DIR>          docs" / "12-13-26  02:23AM  1024 file.txt"
    static func parseDOS(_ line: String) -> ParsedEntry? {
        guard let parsed = fields(Substring(line), count: 3), !parsed.rest.isEmpty else { return nil }
        let f = parsed.fields
        guard f[0].count >= 8, f[0].contains("-") || f[0].contains("/") else { return nil }
        let isDir = f[2].uppercased() == "<DIR>"
        let size = isDir ? nil : Int64(f[2])
        guard isDir || size != nil else { return nil }
        let dateText = "\(f[0]) \(f[1])".replacingOccurrences(of: "/", with: "-")
        return ParsedEntry(
            name: String(parsed.rest),
            isDirectory: isDir,
            size: size,
            modified: dosFormatter.date(from: dateText) ?? dosFormatter4.date(from: dateText)
        )
    }

    // MARK: - 보조

    private static func lines(_ text: String) -> [String] {
        text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
            .filter { !$0.isEmpty }
    }

    /// 앞에서부터 공백으로 구분된 필드 count개와 나머지(이름)를 돌려준다
    private static func fields(_ line: Substring, count: Int) -> (fields: [Substring], rest: Substring)? {
        var rest = line
        var result: [Substring] = []
        for _ in 0..<count {
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
            guard !rest.isEmpty else { return nil }
            let end = rest.firstIndex(where: { $0 == " " || $0 == "\t" }) ?? rest.endIndex
            result.append(rest[..<end])
            rest = rest[end...]
        }
        rest = rest.drop(while: { $0 == " " || $0 == "\t" })
        return (result, rest)
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun",
                                 "jul", "aug", "sep", "oct", "nov", "dec"]

    private static func isMonth(_ s: Substring) -> Bool {
        s.count == 3 && months.contains(s.lowercased())
    }

    private static func formatter(_ format: String, utc: Bool = false) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        if utc { f.timeZone = TimeZone(identifier: "UTC") }
        return f
    }

    private static let mlsdFormatter = formatter("yyyyMMddHHmmss", utc: true)
    private static let unixTimeFormatter = formatter("MMM d yyyy HH:mm")
    private static let unixYearFormatter = formatter("MMM d yyyy")
    private static let dosFormatter = formatter("MM-dd-yy hh:mma")
    private static let dosFormatter4 = formatter("MM-dd-yyyy hh:mma")

    private static func mlsdDate(_ s: String) -> Date? {
        mlsdFormatter.date(from: String(s.prefix(14)))
    }

    private static func unixDate(month: Substring, day: Substring, timeOrYear: Substring) -> Date? {
        if timeOrYear.contains(":") {
            // 연도 없이 시각만 있으면 최근 6개월 이내 → 올해(미래면 작년)
            let year = Calendar.current.component(.year, from: Date())
            guard var date = unixTimeFormatter.date(from: "\(month) \(day) \(year) \(timeOrYear)") else { return nil }
            if date > Date().addingTimeInterval(86_400) {
                date = Calendar.current.date(byAdding: .year, value: -1, to: date) ?? date
            }
            return date
        }
        return unixYearFormatter.date(from: "\(month) \(day) \(timeOrYear)")
    }
}
