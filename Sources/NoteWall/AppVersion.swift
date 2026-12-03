import Foundation

/// 版本与构建号：唯一事实来源是 build.sh 生成的 Info.plist。
/// 构建号是 CI 构建时的 git 短 SHA；开发机无 git 时 build.sh 写 "dev"。
enum AppVersion {
    private static var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    static var shortVersion: String { info["CFBundleShortVersionString"] as? String ?? "?" }
    static var buildNumber: String { info["CFBundleVersion"] as? String ?? "?" }
    static var buildSHA: String { info["BuildSHA"] as? String ?? "dev" }
    /// 设置页显示用，例如 "0.3.23（build 53 · 613199d）"。
    static var display: String { "\(shortVersion)（build \(buildNumber) · \(buildSHA)）" }
}
