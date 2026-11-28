import CryptoKit
import Foundation

/// 打开过的课件，存在 Application Support/PPTReader/Decks.json：路径 → 书签和内容指纹。
///
/// 对话、统计、课程说明、录音都按课件的路径存，文件一改名就对不上了。课件改名、挪了位置以后，靠这里找到新位置，
/// 再把这些数据改过去（`AppModel.relocate`）：
/// - 书签：系统按文件 ID 跟踪，改名、在同一个磁盘上移动都能找到，而且不用读文件内容；
/// - 内容指纹：书签失效时用，比如重新下载了同一份文件、从别的盘拷了回来。
@MainActor
final class DeckRegistry {
    struct Entry: Codable, Equatable {
        var bookmark: Data?
        /// 文件大小，加上开头和结尾各 1 MB 的 SHA-256（`contentKey(of:)`）。
        var contentKey: String?
        /// 算内容指纹时文件的路径、修改时间和大小（`AppPaths.fingerprint`）；变了才重算。
        var fingerprint: String?
    }

    private(set) var entries: [String: Entry] = [:]
    private let fileURL: URL
    private let queue = DispatchQueue(label: "PPTReader.DeckRegistry", qos: .utility)

    init(fileURL: URL = AppPaths.support.appendingPathComponent("Decks.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        }
    }

    // MARK: - 登记

    /// 记下一份课件。书签每次都重建（不读文件内容）；内容指纹由调用方在后台算好传进来，传 nil 时保留原来的。
    func register(_ url: URL, contentKey: String? = nil, fingerprint: String? = nil, save: Bool = true) {
        let path = url.standardizedFileURL.path
        var entry = entries[path] ?? Entry()
        if let bookmark = try? url.bookmarkData() { entry.bookmark = bookmark }
        if let contentKey {
            entry.contentKey = contentKey
            entry.fingerprint = fingerprint
        }
        guard entries[path] != entry else { return }
        entries[path] = entry
        if save { self.save() }
    }

    func contains(_ path: String) -> Bool { entries[path] != nil }

    /// 登记的内容指纹还对得上现在的文件（文件没改过、没挪过），不用重算。
    func hasCurrentContentKey(_ url: URL) -> Bool {
        guard let entry = entries[url.standardizedFileURL.path], entry.contentKey != nil else { return false }
        return entry.fingerprint == AppPaths.fingerprint(of: url)
    }

    // MARK: - 找新位置

    /// 原路径已经不存在、书签解析到了别处的课件：旧路径 → 新路径。
    /// 解析到废纸篓里的算删掉了，不跟过去；新路径已经登记过的（另一份课件）也不算。
    func movedByBookmark(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [(old: String, new: String)] {
        var moves: [(old: String, new: String)] = []
        for (path, entry) in entries where !exists(path) {
            guard let bookmark = entry.bookmark else { continue }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            let new = url.standardizedFileURL.path
            guard new != path, exists(new), !Self.isInTrash(new), entries[new] == nil else { continue }
            moves.append((path, new))
        }
        return moves
    }

    /// 原路径已经不存在、内容指纹和 `key` 相同的那份课件。有不止一份时拿不准，返回 nil。
    func missing(withContentKey key: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        let candidates = entries.filter { $0.value.contentKey == key && !exists($0.key) }.map(\.key)
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// 数据改到新位置以后，登记的路径也改过去。返回改了的（旧路径，新路径），缓存跟着改名用。
    @discardableResult
    func relocate(using remap: PathRemap) -> [(old: String, new: String)] {
        var moved: [(old: String, new: String)] = []
        for (path, entry) in entries {
            guard let new = remap.file(path) else { continue }
            entries[path] = nil
            if entries[new] == nil { entries[new] = entry }
            moved.append((path, new))
        }
        if !moved.isEmpty { save() }
        return moved
    }

    func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        let url = fileURL
        queue.async { try? data.write(to: url, options: .atomic) }
    }

    /// 等排队的写入完成（测试用）。
    func waitForPendingWrites() {
        queue.sync {}
    }

    nonisolated static func isInTrash(_ path: String) -> Bool {
        path.split(separator: "/").contains(".Trash")
    }

    // MARK: - 内容指纹

    /// 文件大小，加上开头和结尾各 1 MB 的 SHA-256。不读整个文件：课件常有几十 MB；
    /// 大小相同、开头结尾也一样的两份不同课件几乎不会有。读不了时返回 nil。
    nonisolated static func contentKey(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let chunk: UInt64 = 1 << 20
        var hasher = SHA256()
        do {
            try handle.seek(toOffset: 0)
            hasher.update(data: try handle.read(upToCount: Int(min(chunk, size))) ?? Data())
            if size > chunk {
                let start = max(chunk, size - chunk)
                try handle.seek(toOffset: start)
                hasher.update(data: try handle.read(upToCount: Int(size - start)) ?? Data())
            }
        } catch {
            return nil
        }
        return "\(size)-" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 缓存

    /// 课件改了位置后，文字和 OCR、Office 转换的缓存也改过去，扫描件不用重新 OCR、PPT 不用重新转换。
    /// 缓存按“路径 + 修改时间 + 大小”取名（`AppPaths.fingerprint`），改名、移动都不改修改时间和大小，
    /// 所以用旧路径和新文件的修改时间、大小，就能算出原来的缓存叫什么。
    /// - Parameters:
    ///   - converted: Office 转换缓存的文件夹；`text`：文字缓存的文件夹（测试时换成临时文件夹）。
    nonisolated static func relocateCaches(from old: String, to new: URL, kind: CourseFileKind?,
                                           converted: URL = AppPaths.convertedPDFs, text: URL = AppPaths.extractedText) {
        let fm = FileManager.default
        func attributes(_ url: URL) -> (modified: TimeInterval, size: Int)? {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
            return (values.contentModificationDate?.timeIntervalSince1970 ?? 0, values.fileSize ?? 0)
        }
        func rename(_ from: URL, _ to: URL) {
            guard from != to, fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { return }
            try? fm.moveItem(at: from, to: to)
        }
        guard let source = attributes(new) else { return }
        // 文字缓存按 PDF 取名：PDF 课件就是它自己，PPT / Word 是转换出来的那份 PDF
        var oldPDF = old, newPDF = new
        if kind?.needsConversion == true {
            let oldConverted = converted.appendingPathComponent(
                AppPaths.fingerprint(path: old, modified: source.modified, size: source.size) + ".pdf")
            let newConverted = converted.appendingPathComponent(AppPaths.fingerprint(of: new) + ".pdf")
            rename(oldConverted, newConverted)
            oldPDF = oldConverted.standardizedFileURL.path
            newPDF = newConverted
        }
        guard let pdf = attributes(newPDF) else { return }
        let oldText = text.appendingPathComponent(
            AppPaths.fingerprint(path: oldPDF, modified: pdf.modified, size: pdf.size) + ".json")
        rename(oldText, text.appendingPathComponent(AppPaths.fingerprint(of: newPDF) + ".json"))
    }
}
