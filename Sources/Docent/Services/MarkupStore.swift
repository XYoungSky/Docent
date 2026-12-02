import Foundation

/// 每份课件一份批注改动记录（`MarkupDraft`），保存在 ~/Library/Application Support/Docent/Markup。
/// 按课件路径的哈希取文件名；课件改名、移动后用 `relocate` 跟过去。
final class MarkupStore {
    static let shared = MarkupStore()

    let directory: URL
    private let queue = DispatchQueue(label: "Docent.MarkupStore", qos: .utility)
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// - Parameter directory: 保存在哪个文件夹（测试时换成临时文件夹）。
    init(directory: URL = AppPaths.markup) {
        self.directory = directory
    }

    private func fileURL(for deckPath: String) -> URL {
        directory.appendingPathComponent(AppPaths.hash(deckPath) + ".json")
    }

    /// 读不到（没有改动、文件坏了、版本更新）时返回空的记录。
    func load(for deck: URL) -> MarkupDraft {
        let path = deck.standardizedFileURL.path
        guard let data = try? Data(contentsOf: fileURL(for: path)),
              let draft = try? JSONDecoder().decode(MarkupDraft.self, from: data),
              draft.version <= MarkupDraft.currentVersion else { return MarkupDraft(deckPath: path) }
        return draft
    }

    /// 在后台写入；没有改动时删掉文件。
    func save(_ draft: MarkupDraft) {
        let url = fileURL(for: draft.deckPath)
        let data = draft.isEmpty ? nil : try? encoder.encode(draft)
        queue.async {
            if let data {
                try? data.write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// 等排队的写入完成（测试、写回原文件之前用）。
    func flush() {
        queue.sync {}
    }

    /// 课件改了位置：改动记录挪到新路径下。新路径下已经有记录时不合并，两份都留着。返回挪了几份。
    @discardableResult
    func relocate(using remap: PathRemap) -> Int {
        queue.sync {
            var moved = 0
            let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
            for file in files {
                guard let data = try? Data(contentsOf: file), var draft = try? JSONDecoder().decode(MarkupDraft.self, from: data),
                      let new = remap.file(draft.deckPath) else { continue }
                let target = fileURL(for: new)
                guard !FileManager.default.fileExists(atPath: target.path) else { continue }
                draft.deckPath = new
                guard let encoded = try? encoder.encode(draft), (try? encoded.write(to: target, options: .atomic)) != nil else { continue }
                try? FileManager.default.removeItem(at: file)
                moved += 1
            }
            return moved
        }
    }
}

/// 第一次把批注写回原文件之前，原文件的备份：`Originals/<路径的哈希>/` 里放原文件和记着原路径的 `info.json`。
/// 只备份第一次写回之前的原样，以后再写回不覆盖备份；用户可以用它恢复原文件。
struct OriginalBackups {
    static let shared = OriginalBackups()

    private struct Info: Codable {
        var deckPath: String
        var fileName: String
        var backedUpAt: Date
    }

    let directory: URL

    init(directory: URL = AppPaths.originals) {
        self.directory = directory
    }

    private func folder(for deckPath: String) -> URL {
        directory.appendingPathComponent(AppPaths.hash(deckPath), isDirectory: true)
    }

    private func info(in folder: URL) -> Info? {
        (try? Data(contentsOf: folder.appendingPathComponent("info.json"))).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
    }

    /// 这份课件的备份文件；没有备份时为 nil。
    func backup(for deck: URL) -> URL? {
        let folder = folder(for: deck.standardizedFileURL.path)
        guard let info = info(in: folder) else { return nil }
        let file = folder.appendingPathComponent(info.fileName)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// 还没有备份时把原文件复制一份。返回这次有没有备份。
    @discardableResult
    func backUpIfNeeded(_ source: URL) throws -> Bool {
        guard backup(for: source) == nil else { return false }
        let path = source.standardizedFileURL.path
        let folder = folder(for: path)
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: folder)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try fileManager.copyItem(at: source, to: folder.appendingPathComponent(source.lastPathComponent))
        let info = Info(deckPath: path, fileName: source.lastPathComponent, backedUpAt: Date())
        try JSONEncoder().encode(info).write(to: folder.appendingPathComponent("info.json"), options: .atomic)
        return true
    }

    /// 用备份替换原文件。备份留着（恢复之后它仍是原样）。
    func restore(_ source: URL) throws {
        guard let backup = backup(for: source) else { throw CocoaError(.fileNoSuchFile) }
        let fileManager = FileManager.default
        let folder = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: source, create: true)
        defer { try? fileManager.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent(source.lastPathComponent)
        try fileManager.copyItem(at: backup, to: temporary)
        _ = try fileManager.replaceItemAt(source, withItemAt: temporary)
    }

    /// 课件改了位置：备份跟过去。新路径下已经有备份时不动。返回挪了几份。
    @discardableResult
    func relocate(using remap: PathRemap) -> Int {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var moved = 0
        for folder in folders {
            guard var info = info(in: folder), let new = remap.file(info.deckPath) else { continue }
            let target = self.folder(for: new)
            guard !FileManager.default.fileExists(atPath: target.path),
                  (try? FileManager.default.moveItem(at: folder, to: target)) != nil else { continue }
            info.deckPath = new
            try? JSONEncoder().encode(info).write(to: target.appendingPathComponent("info.json"), options: .atomic)
            moved += 1
        }
        return moved
    }

    /// 备份占用的空间和份数（「设置 → 数据」显示）。
    func usage() -> (count: Int, bytes: Int64) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let count = folders.filter { info(in: $0) != nil }.count
        return (count, AppPaths.size(of: directory))
    }
}
