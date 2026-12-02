import CryptoKit
import Foundation

/// App 自己的数据目录。课程文件夹本身只读（唯一的例外是用户主动把批注保存回原 PDF），所有生成的数据都放在这里。
enum AppPaths {
    static let appName = "Docent"

    static var support: URL { directory(.applicationSupportDirectory) }
    static var caches: URL { directory(.cachesDirectory) }

    static var chats: URL { ensure(support.appendingPathComponent("Chats", isDirectory: true)) }
    /// 批注相对原文件的改动（`MarkupStore`）。
    static var markup: URL { ensure(support.appendingPathComponent("Markup", isDirectory: true)) }
    /// 第一次把批注写回原文件之前，原文件的备份（`OriginalBackups`）。
    static var originals: URL { ensure(support.appendingPathComponent("Originals", isDirectory: true)) }
    static var convertedPDFs: URL { ensure(caches.appendingPathComponent("Converted", isDirectory: true)) }
    static var extractedText: URL { ensure(caches.appendingPathComponent("Text", isDirectory: true)) }

    private static func directory(_ kind: FileManager.SearchPathDirectory) -> URL {
        let base = FileManager.default.urls(for: kind, in: .userDomainMask)[0]
        return ensure(base.appendingPathComponent(appName, isDirectory: true))
    }

    @discardableResult
    static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func hash(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// 文件夹里（含子文件夹）所有文件的大小之和。
    /// - Parameter allocated: 按实际占用的磁盘空间算。Whisper 模型这类大文件用它，和访达里显示的一致；
    ///   其余按文件大小算。
    static func size(of folder: URL, allocated: Bool = false) -> Int64 {
        let key: URLResourceKey = allocated ? .totalFileAllocatedSizeKey : .fileSizeKey
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [key]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            let values = try? url.resourceValues(forKeys: [key])
            total += Int64((allocated ? values?.totalFileAllocatedSize : values?.fileSize) ?? 0)
        }
        return total
    }

    /// 由路径、修改时间和大小生成的指纹：文件变化后缓存自动失效。
    static func fingerprint(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return fingerprint(path: url.standardizedFileURL.path,
                           modified: values?.contentModificationDate?.timeIntervalSince1970 ?? 0, size: values?.fileSize ?? 0)
    }

    /// 同上，修改时间和大小由调用方给出：课件改名后旧路径已经没有文件了，用新文件的修改时间和大小
    /// （改名、移动都不会变）算出旧路径的指纹，就能找到原来的缓存（`DeckRegistry.relocateCaches`）。
    static func fingerprint(path: String, modified: TimeInterval, size: Int) -> String {
        hash("\(path)|\(modified)|\(size)")
    }
}
