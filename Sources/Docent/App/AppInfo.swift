import Foundation

enum AppInfo {
    /// 用户看到的应用名（菜单栏、主窗口标题、设置里的版本号）。从 Info.plist 读，`swift run` 时用后备值。
    /// 数据目录和钥匙串用的是 `AppPaths.appName`，它是内部标识，定下后不再改。
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Docent"
    /// 从 Info.plist 读取；`swift run` 时没有 Info.plist，使用源码中的版本号。
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.4.2"
}
