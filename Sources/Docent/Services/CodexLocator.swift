import Foundation

/// 找本机装好的 Codex CLI，返回可以直接启动的原生程序。
///
/// GUI 应用的 PATH 只有系统目录，找不到 Homebrew、npm 装的程序；npm 装的 `codex` 还是个 node 脚本
/// （`#!/usr/bin/env node`），GUI 下也找不到 node。所以按常见位置找，找到的是 node 脚本时，换成 npm 包里
/// 自带的原生程序（`@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex`）直接启动。
/// Homebrew cask 等方式装的本来就是原生程序，原样使用。
struct CodexLocator {
    /// 文件系统操作，测试时换成假的。
    var isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    /// 解析符号链接后的真实路径。
    var resolve: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    /// 文件开头几个字节，用来认出脚本（`#!`）。
    var head: (String) -> Data? = { path in
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 4)
    }
    var list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
    var home = NSHomeDirectory()

    /// 没手动填路径时依次找这些目录（`~` 换成主目录）。nvm 的各个 node 版本另外找。
    static let directories = ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.npm-global/bin",
                              "~/.volta/bin", "~/.bun/bin", "~/bin"]

    /// npm 包里原生程序相对包目录的位置：新版放在平台子包里，旧版直接放在包的 vendor 下。
    static let bundledBinaries = [
        "node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex",
        "node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/codex/codex",
        "vendor/aarch64-apple-darwin/bin/codex",
        "vendor/aarch64-apple-darwin/codex/codex",
    ]

    enum Failure: Error, Equatable {
        /// 手动填的路径不存在或不能执行。
        case notExecutable(String)
        /// 找到的是 node 脚本，但旁边没有它自带的原生程序。
        case scriptOnly(String)
        /// 哪里都没找到。
        case notFound
    }

    /// 手动填了路径就只用它；没填时按常见位置找。
    func locate(manual: String) throws(Failure) -> String {
        let manual = expand(manual.trimmingCharacters(in: .whitespacesAndNewlines))
        if !manual.isEmpty {
            guard isExecutable(manual) else { throw .notExecutable(manual) }
            return try native(for: manual)
        }
        var scriptOnly: String?
        for path in candidates() where isExecutable(path) {
            do { return try native(for: path) } catch .scriptOnly(let script) { scriptOnly = scriptOnly ?? script } catch {}
        }
        if let scriptOnly { throw .scriptOnly(scriptOnly) }
        throw .notFound
    }

    /// 常见位置里的 `codex`，再加上 nvm 各个 node 版本的 bin 目录（新版本在前）。
    func candidates() -> [String] {
        var paths = Self.directories.map { expand($0) + "/codex" }
        let nvm = home + "/.nvm/versions/node"
        paths += list(nvm).sorted().reversed().map { "\(nvm)/\($0)/bin/codex" }
        return paths
    }

    /// 是脚本就换成包里自带的原生程序，否则原样返回。
    func native(for path: String) throws(Failure) -> String {
        let real = resolve(path)
        guard isScript(real) else { return real }
        // 脚本在 <包>/bin/codex.js：往上两级是包目录
        let package = URL(fileURLWithPath: real).deletingLastPathComponent().deletingLastPathComponent().path
        for relative in Self.bundledBinaries {
            let candidate = package + "/" + relative
            if isExecutable(candidate), !isScript(candidate) { return candidate }
        }
        throw .scriptOnly(path)
    }

    private func isScript(_ path: String) -> Bool {
        head(path)?.starts(with: Data("#!".utf8)) == true
    }

    private func expand(_ path: String) -> String {
        path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst(1) : path
    }
}
