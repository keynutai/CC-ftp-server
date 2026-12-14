import Foundation

/// 로컬/원격 파일 창 하나의 상태: 현재 폴더, 펼친 하위 폴더(트리), 선택 항목
@MainActor
final class FilePaneModel: ObservableObject {
    struct Row: Identifiable {
        let item: FileItem
        let depth: Int
        var id: String { item.path }
    }

    typealias Loader = @MainActor (String) async throws -> [FileItem]

    @Published private(set) var currentPath: String
    @Published var pathInput: String
    @Published private(set) var rows: [Row] = []
    @Published var selection = Set<String>()
    @Published private(set) var expanded = Set<String>()
    @Published private(set) var loading = Set<String>()
    @Published var errorMessage: String?
    @Published private(set) var isAvailable: Bool

    var loader: Loader?
    private var cache: [String: [FileItem]] = [:]

    init(path: String, available: Bool = true) {
        currentPath = path
        pathInput = path
        isAvailable = available
    }

    var isLoadingCurrent: Bool { loading.contains(currentPath) }

    func setAvailable(_ available: Bool) {
        isAvailable = available
        if !available {
            cache.removeAll()
            expanded.removeAll()
            selection.removeAll()
            loading.removeAll()
            rows = []
            errorMessage = nil
        }
    }

    func navigate(to path: String) {
        currentPath = path
        pathInput = path
        expanded.removeAll()
        selection.removeAll()
        Task { await load(path, force: true) }
    }

    func goUp() {
        navigate(to: PathUtil.parent(currentPath))
    }

    func submitPathInput() {
        let trimmed = pathInput.trimmingCharacters(in: .whitespaces)
        navigate(to: trimmed.isEmpty ? currentPath : trimmed)
    }

    /// 현재 폴더와 펼친 폴더를 다시 읽는다
    func refresh() {
        guard isAvailable else { return }
        let paths = [currentPath] + expanded.sorted()
        Task {
            for path in paths { await load(path, force: true) }
        }
    }

    func toggleExpand(_ item: FileItem) {
        guard item.isDirectory else { return }
        if expanded.contains(item.path) {
            expanded.remove(item.path)
            rebuild()
        } else {
            expanded.insert(item.path)
            if cache[item.path] == nil {
                Task { await load(item.path) }
            } else {
                rebuild()
            }
        }
    }

    func items(for ids: Set<String>) -> [FileItem] {
        rows.filter { ids.contains($0.id) }.map(\.item)
    }

    /// 이미 읽어 둔 폴더의 항목 이름 (덮어쓰기 확인용)
    func childNames(of dir: String) -> Set<String>? {
        cache[dir].map { Set($0.map(\.name)) }
    }

    // MARK: - Private

    private func load(_ path: String, force: Bool = false) async {
        guard let loader, isAvailable else { return }
        if !force, cache[path] != nil {
            rebuild()
            return
        }
        loading.insert(path)
        defer {
            loading.remove(path)
            rebuild()
        }
        do {
            let items = try await loader(path)
            guard isAvailable else { return }
            cache[path] = items.sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            if path == currentPath { errorMessage = nil }
        } catch {
            guard isAvailable else { return }
            if path == currentPath {
                cache[path] = []
                errorMessage = error.localizedDescription
            } else {
                expanded.remove(path)
                errorMessage = "\(PathUtil.name(path)): \(error.localizedDescription)"
            }
        }
    }

    private func rebuild() {
        var result: [Row] = []
        func walk(_ dir: String, depth: Int) {
            for item in cache[dir] ?? [] {
                result.append(Row(item: item, depth: depth))
                if item.isDirectory && expanded.contains(item.path) {
                    walk(item.path, depth: depth + 1)
                }
            }
        }
        walk(currentPath, depth: 0)
        rows = result
        let ids = Set(result.map(\.id))
        selection = selection.filter { ids.contains($0) }
    }
}
