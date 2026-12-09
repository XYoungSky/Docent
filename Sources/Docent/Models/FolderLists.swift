import Foundation

/// 按课程文件夹记下的一组路径：置顶的课件、展开着的文件夹（v2.3）。
/// 存在 UserDefaults（课程文件夹路径 → 路径列表），不在课程文件夹里写任何东西。纯数据，方便测试。
struct FolderLists: Equatable {
    private(set) var lists: [String: [String]]

    init(_ lists: [String: [String]] = [:]) {
        self.lists = lists
    }

    /// 某个课程文件夹的列表；设成空列表时去掉这一项。
    subscript(root: String) -> [String] {
        get { lists[root] ?? [] }
        set { lists[root] = newValue.isEmpty ? nil : newValue }
    }

    func has(_ root: String) -> Bool { lists[root] != nil }

    /// 课件、文件夹改名或挪了位置后的列表。键（课程文件夹）按 `remap.folder` 改；
    /// 值按 `entry` 改（课件用 `remap.file`，文件夹用 `remap.folder`），不用改时 `entry` 返回 nil。
    /// 两个键改成了同一个时合并，去掉重复的路径。
    func relocated(using remap: PathRemap, entry: (String) -> String?) -> FolderLists {
        var result: [String: [String]] = [:]
        for root in lists.keys.sorted() {
            let key = remap.folder(root) ?? root
            var merged = result[key] ?? []
            var seen = Set(merged)
            for path in lists[root] ?? [] {
                let new = entry(path) ?? path
                if seen.insert(new).inserted { merged.append(new) }
            }
            result[key] = merged
        }
        return FolderLists(result)
    }

    // MARK: - 读写

    static func load(_ key: String, from defaults: UserDefaults = .standard) -> FolderLists {
        FolderLists(defaults.dictionary(forKey: key) as? [String: [String]] ?? [:])
    }

    func save(_ key: String, to defaults: UserDefaults = .standard) {
        defaults.set(lists, forKey: key)
    }
}
