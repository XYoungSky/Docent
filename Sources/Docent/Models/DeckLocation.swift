import Foundation

/// 课件所在的位置：属于哪个打开过的课程文件夹，以及其中的子文件夹。
struct DeckLocation {
    /// 课程文件夹；课件不在任何打开过的课程文件夹里时，是它所在的文件夹。
    let course: URL
    /// 课程文件夹内的子文件夹，如 ["第 3 章"]。
    let subfolders: [String]
    let isKnownCourse: Bool

    init(path: String, roots: [URL]) {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL
        let root = roots.map(\.standardizedFileURL)
            .filter { folder.path == $0.path || folder.path.hasPrefix($0.path + "/") }
            .max { $0.path.count < $1.path.count }
        course = root ?? folder
        isKnownCourse = root != nil
        subfolders = root.map { folder.path.dropFirst($0.path.count).split(separator: "/").map(String.init) } ?? []
    }

    var courseName: String { course.lastPathComponent }

    /// 例如「高等数学 › 第 3 章」。
    var breadcrumb: String { ([courseName] + subfolders).joined(separator: " › ") }

    /// 课程文件夹的路径，主目录缩写为 ~。
    var coursePath: String { (course.path as NSString).abbreviatingWithTildeInPath }
}
