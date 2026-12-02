import AppKit
import Sparkle

/// Sparkle 自动更新控制器（plan-052 Task 2）。
/// v1 只有默认行为：不实现任何 SPUUpdaterDelegate 方法，Sparkle 默认值生效。
/// Task 4 负责在 App / 菜单里实例化（调用 `UpdateController.shared`）。
@MainActor final class UpdateController: NSObject, SPUUpdaterDelegate {
    static let shared = UpdateController()

    // 启动时机必须是 eager 的：startingUpdater: true 的 updater 在
    // SPUStandardUpdaterController 创建时才启动，所以控制器必须在 shared 创建时就建好，
    // 不能等第一次访问才建（`private lazy var` 的问题：若 Task 4 只 touch
    // UpdateController.shared 而不访问控制器，updater 永远不启动，
    // SUEnableAutomaticChecks = true 也就永远不生效——reviewer 指出，同意）。
    //
    // 但 reviewer 原样给的写法编不过：
    //   private let standardController: SPUStandardUpdaterController
    //   override init() { super.init(); standardController = SPUStandardUpdaterController(...) }
    // Swift 两段式初始化规则：子类引入的 stored property 必须在 super.init() 之前全部赋值，
    // 否则报 "property 'self.standardController' not initialized at super.init call"；
    // 而 updaterDelegate: self 又只能在 super.init() 之后才能用——`let` 两头都卡住。
    // 标准解法（也是 Sparkle 官方示例 AppDelegate 的写法）是隐式解包可选值：
    // `var ... !` 在 super.init() 前已默认初始化为 nil，init 内赋值一次，此后永不为 nil。
    private var standardController: SPUStandardUpdaterController!

    override init() {
        super.init()
        standardController = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil
        )
    }

    /// 手动触发一次更新检查（菜单「检查更新…」用）。
    func checkForUpdates() {
        standardController.checkForUpdates(nil)
    }

    /// 转发给 updater，供设置开关绑定。Info.plist 里 SUEnableAutomaticChecks 默认 true。
    var automaticallyChecksForUpdates: Bool {
        get { standardController.updater.automaticallyChecksForUpdates }
        set { standardController.updater.automaticallyChecksForUpdates = newValue }
    }
}
