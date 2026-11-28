import Foundation

/// 课件改名、挪了位置以后，按路径存的数据（对话、统计、课程说明、录音）该改成哪个新路径。
///
/// 有两种来源：
/// - **确定的文件移动**：书签或内容指纹找到的（`DeckRegistry`），旧路径 → 新路径，直接套用；
/// - **推出来的文件夹移动**：从文件的新旧路径去掉相同的结尾部分得到，例如
///   `…/SOE201/Tutorial/Lab07/Note.pdf` → `…/SOE201/Lab/Lab07/Note.pdf` 推出 `…/SOE201/Tutorial` → `…/SOE201/Lab`。
///   挪了整个课程文件夹时，打开其中一份课件，其余课件的记录和课程说明也跟着接上。
///   推出来的不一定对（可能只挪了一个文件），所以只在旧路径已经不存在、新路径确实存在时才套用。
struct PathRemap {
    struct FolderMove: Equatable {
        var old: String
        var new: String
    }

    private(set) var files: [String: String] = [:]
    private(set) var folders: [FolderMove] = []
    /// 路径是否存在；测试时替换。
    var exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }

    var isEmpty: Bool { files.isEmpty }

    mutating func add(file old: String, to new: String) {
        guard old != new else { return }
        files[old] = new
        if let folder = Self.folderMove(from: old, to: new), !folders.contains(folder) { folders.append(folder) }
    }

    /// 一份课件的新路径；不用改时返回 nil。
    func file(_ path: String) -> String? {
        files[path] ?? viaFolders(path)
    }

    /// 一个文件夹（课程文件夹、最近打开的文件夹）的新路径；不用改时返回 nil。
    func folder(_ path: String) -> String? {
        viaFolders(path)
    }

    private func viaFolders(_ path: String) -> String? {
        for move in folders where path == move.old || path.hasPrefix(move.old + "/") {
            let candidate = move.new + path.dropFirst(move.old.count)
            if !exists(path) && exists(candidate) { return candidate }
        }
        return nil
    }

    /// 从文件的新旧路径推出文件夹的变化：去掉两边相同的结尾部分，剩下的就是变了的文件夹。
    /// 连文件名也改了时，比较两边所在的文件夹。只是在同一个文件夹里改名、或者推出来的是根目录时返回 nil。
    static func folderMove(from old: String, to new: String) -> FolderMove? {
        let a = URL(fileURLWithPath: old).standardizedFileURL.pathComponents
        let b = URL(fileURLWithPath: new).standardizedFileURL.pathComponents
        // pathComponents 的第一项是 "/"，不算进相同的结尾
        var common = 0
        while common < min(a.count, b.count) - 1, a[a.count - 1 - common] == b[b.count - 1 - common] { common += 1 }
        let drop = max(common, 1)
        let oldFolder = Array(a.dropLast(drop)), newFolder = Array(b.dropLast(drop))
        guard oldFolder != newFolder, oldFolder.count > 1, newFolder.count > 1 else { return nil }
        return FolderMove(old: join(oldFolder), new: join(newFolder))
    }

    private static func join(_ components: [String]) -> String {
        "/" + components.dropFirst().joined(separator: "/")
    }
}
