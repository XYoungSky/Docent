import Foundation
import Observation

/// 只读地扫描课程文件夹，列出其中可阅读的课件。
@MainActor
@Observable
final class CourseLibrary {
    private static let recentKey = "library.recentFolders"
    /// 置顶的课件（v2.3）：课程文件夹路径 → 课件路径，按置顶的先后。
    private static let pinnedKey = "library.pinned"
    /// 展开着的文件夹（v2.3）：课程文件夹路径 → 文件夹路径。重启后照原样展开。
    private static let expandedKey = "library.expanded"
    nonisolated private static let maxDepth = 8

    private(set) var rootURL: URL?
    private(set) var nodes: [FileNode] = []
    private(set) var isScanning = false
    private(set) var recentFolders: [URL] = []
    /// 当前课程文件夹里置顶的课件路径。文件暂时不在（改了名、还没同步下来）时记录照留，列表里不显示。
    private(set) var pinned: [String] = []
    /// 侧边栏里展开着的文件夹路径。按路径而不是 URL 比较：扫描得到的文件夹 URL 结尾带不带 / 不一定。
    var expanded: Set<String> = [] {
        didSet { if expanded != oldValue { saveExpanded() } }
    }
    /// 这个课程文件夹还没记过展开状态：第一次扫描完后默认展开第一层。
    @ObservationIgnored private var needsDefaultExpansion = false
    @ObservationIgnored private var watcher: FolderWatcher?

    /// 打开过的课程文件夹（当前的排在最前），用来判断课件属于哪门课（`DeckLocation`）。
    var courseRoots: [URL] { [rootURL].compactMap { $0 } + recentFolders }

    init() {
        recentFolders = (UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 最近打开的文件夹改了名、挪了位置。读保存的原始列表：`recentFolders` 里已经去掉了不存在的。
    /// 置顶的课件、展开着的文件夹也按路径存，一起改。
    func relocate(using remap: PathRemap) {
        let stored = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        var seen = Set<String>()
        let updated = stored.map { remap.folder($0) ?? $0 }.filter { seen.insert($0).inserted }
        if updated != stored {
            UserDefaults.standard.set(updated, forKey: Self.recentKey)
            recentFolders = updated.map { URL(fileURLWithPath: $0, isDirectory: true) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        }

        let pins = FolderLists.load(Self.pinnedKey)
        let movedPins = pins.relocated(using: remap, entry: remap.file)
        if movedPins != pins { movedPins.save(Self.pinnedKey) }
        let folders = FolderLists.load(Self.expandedKey)
        let movedFolders = folders.relocated(using: remap, entry: remap.folder)
        if movedFolders != folders { movedFolders.save(Self.expandedKey) }
        if let root = rootURL?.path {
            pinned = movedPins[root]
            expanded = Set(movedFolders[root])
        }
    }

    // MARK: - 置顶

    func isPinned(_ url: URL) -> Bool { pinned.contains(url.path) }

    func togglePin(_ url: URL) {
        guard let root = rootURL?.path else { return }
        if let index = pinned.firstIndex(of: url.path) { pinned.remove(at: index) } else { pinned.append(url.path) }
        var lists = FolderLists.load(Self.pinnedKey)
        lists[root] = pinned
        lists.save(Self.pinnedKey)
    }

    // MARK: - 展开

    /// 所有文件夹的路径（全部展开用）。
    var folderPaths: [String] { Self.folderPaths(nodes) }

    private static func folderPaths(_ nodes: [FileNode]) -> [String] {
        nodes.flatMap { node -> [String] in
            guard node.isFolder else { return [] }
            return [node.url.path] + folderPaths(node.children ?? [])
        }
    }

    private func saveExpanded() {
        guard let root = rootURL?.path else { return }
        var lists = FolderLists.load(Self.expandedKey)
        lists[root] = expanded.sorted()
        // 全部折叠也要记下（存一个空列表会被去掉，下次就又默认展开第一层了），用根目录自己占位
        if expanded.isEmpty { lists[root] = [root] }
        lists.save(Self.expandedKey)
    }

    var fileCount: Int { nodes.reduce(0) { $0 + ($1.isFolder ? $1.allFiles.count : 1) } }

    func open(_ url: URL) {
        rootURL = url
        recentFolders.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        recentFolders.insert(url, at: 0)
        recentFolders = Array(recentFolders.prefix(8))
        UserDefaults.standard.set(recentFolders.map(\.path), forKey: Self.recentKey)

        let root = url.path
        pinned = FolderLists.load(Self.pinnedKey)[root]
        let saved = FolderLists.load(Self.expandedKey)
        needsDefaultExpansion = !saved.has(root)
        // 先清掉再换：didSet 里按新的根目录保存
        nodes = []
        expanded = Set(saved[root].filter { $0 != root })
        // 课程文件夹里有变化（拷进新课件、改名、删除）时自动重新扫描
        watcher = FolderWatcher(url: url) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func refresh() {
        guard let root = rootURL else { return }
        isScanning = true
        Task.detached(priority: .userInitiated) {
            let nodes = Self.scan(root, depth: 0)
            await MainActor.run {
                guard self.rootURL == root else { return }
                // 自动刷新时多半没有变化：不重新赋值，侧边栏不用重画
                if nodes != self.nodes { self.nodes = nodes }
                self.isScanning = false
                if self.needsDefaultExpansion, !nodes.isEmpty {
                    self.needsDefaultExpansion = false
                    self.expanded = Set(nodes.filter(\.isFolder).map(\.url.path))
                }
            }
        }
    }

    nonisolated private static func scan(_ directory: URL, depth: Int) -> [FileNode] {
        guard depth < maxDepth else { return [] }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey]
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return [] }

        var folders: [FileNode] = []
        var files: [FileNode] = []
        for url in items {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let name = url.lastPathComponent
            if values?.isHidden == true || name.hasPrefix("~$") || name.hasPrefix(".") { continue }
            if values?.isDirectory == true {
                guard values?.isPackage != true, values?.isSymbolicLink != true else { continue }
                let children = scan(url, depth: depth + 1)
                if !children.isEmpty { folders.append(FileNode(url: url, kind: .folder, children: children)) }
            } else if let kind = CourseFileKind(fileExtension: url.pathExtension) {
                files.append(FileNode(url: url, kind: kind))
            }
        }
        let byName: (FileNode, FileNode) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return folders.sorted(by: byName) + files.sorted(by: byName)
    }
}
