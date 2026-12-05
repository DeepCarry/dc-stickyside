import AppKit
import Sparkle

/// Sparkle 自动更新控制器（plan-052 Task 2）。
/// v1 只有默认行为：不实现任何 SPUUpdaterDelegate 方法，Sparkle 默认值生效。
/// Task 4 负责在 App / 菜单里实例化（调用 `UpdateController.shared`）。
@MainActor final class UpdateController: NSObject, SPUUpdaterDelegate {
    static let shared = UpdateController()
    static let isAvailable = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String != nil

    // 正式应用启动时创建 updater。没有更新源的开发构建仍可正常打开设置。
    private var standardController: SPUStandardUpdaterController?

    override init() {
        super.init()
        guard Self.isAvailable else { return }
        standardController = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil
        )
    }

    /// 手动触发一次更新检查（菜单「检查更新…」用）。
    func checkForUpdates() {
        standardController?.checkForUpdates(nil)
    }

    /// 转发给 updater，供设置开关绑定。Info.plist 里 SUEnableAutomaticChecks 默认 true。
    var automaticallyChecksForUpdates: Bool {
        get { standardController?.updater.automaticallyChecksForUpdates ?? false }
        set { standardController?.updater.automaticallyChecksForUpdates = newValue }
    }
}
