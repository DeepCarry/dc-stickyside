import SwiftUI
import AppKit
import Combine

// MARK: - 桌面钉住窗口（Task 2 + Task 3）
//
// 一张钉住的便签一个独立 NSPanel，层级默认桌面+1（壁纸上面、桌面图标下面），
// 手动置顶后升到 .floating。内容是 Task 3 的 PinnedNoteView（拖拽条 + 置顶开关 +
// 取下按钮 + liveSave 详情编辑器），Task 2 的 EmptyView 占位已换掉（Ruling 4）。
// 样式照 CapturePanel（Capture.swift:33）与 EdgePanel（EdgeDeck.swift:178）：
// .borderless + .nonactivatingPanel，canBecomeKey = true（Task 0 Spike 已验证
// 桌面+1 层级的面板可以成为 key 窗口并接受输入，设计 §7）。
// 本机（Linux VM）无 Swift 工具链、无 macOS，编译未验证——以 Mac 上构建为准。

// MARK: - 面板

final class DesktopPinPanel: NSPanel {
    /// 这扇窗钉的是哪张便签；控制器用它把窗口和 pin 对上号。
    let noteID: UUID

    init(noteID: UUID) {
        self.noteID = noteID
        super.init(contentRect: AppStore.desktopPinDefaultFrame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = false
        level = DesktopPinController.desktopLevel
        // Task 0 Spike 没有观察到 Mission Control / 切 Space 的行为
        //（CI 只跑了合成按键，真机观察仍待补，设计 §7）；
        // 先按计划值走：跟随所在 Space，Mission Control 里作辅助窗口。
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        // 阴影必须关掉：透明内容 + 无边框窗口时，系统按窗口矩形画方形阴影，
        // 四个直角会压在圆角卡片外面（同 CapturePanel 的理由）。阴影由 SwiftUI 自绘。
        hasShadow = false
        isMovableByWindowBackground = false
        // App 退到后台时钉住的便签不能跟着消失：回到桌面才看到它们，
        // 而回到桌面时 App 本来就是未激活的（同 CapturePanel / EdgePanel）。
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - 控制器

@MainActor
final class DesktopPinController {
    static let shared = DesktopPinController()

    /// 默认层级：桌面+1。kCGDesktopWindowLevel 本身在壁纸下面、看不见，
    /// +1 才是可见层（和 Task 0 探针同一算法，main.swift 的 --desktoptest-spike 分支）。
    static var desktopLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow) + 1))
    }

    private weak var store: AppStore?
    private var panels: [UUID: DesktopPinPanel] = [:]
    /// 每个面板内容所绑的 store（ObjectIdentifier）：syncPins 复用面板时，
    /// 只有绑的 store 变了才重建 contentView（Task 3，Task 2 复查 Minor 4）。
    /// 同一个 store 下绝不重建——$notes 每次墙里改字都会调 syncPins，
    /// 重建会把 NSHostingView 连同桌面编辑器的草稿/焦点一起丢掉。
    private var contentStoreIDs: [UUID: ObjectIdentifier] = [:]
    private var cancellables = Set<AnyCancellable>()
    /// 飞入进行中的面板 id：syncPins 的普通 setFrame 路径在飞行途中不抢方向盘，
    /// 否则一轮 $notes 事件就能把飞到一半的窗口直接拽到终点、动画白做。
    /// 动画收尾或面板被清掉时移除。
    private var flyInFlightIDs: Set<UUID> = []
    /// 本次运行里已经飞入过的面板 id——Task 5 测试的观测点：动画配没配上，
    /// 断言就看这个旗子 + 落点后的 frame，不逐帧量像素（Ruling 9）。
    /// 只增不减：UUID 16 字节，钉多少张也不会胀；取下面板也不清，
    /// 重钉同一张会再飞一次、再记一次，本来就是同一回事。
    /// 不 private：--desktoptest 在同一模块里读它。
    var flyInAnimatedIDs: Set<UUID> = []
    /// 正在拖动 / 缩放的面板 id（Task 3 Minor M7）：syncPins 在这期间
    /// 不对这张窗调 setFrame——$notes 一变就把拖到一半的窗口拽回旧 frame，
    /// 松手前一直往回跳。拖拽/缩放的起点立旗、松手清旗（见 PinnedNoteView）。
    private var framesInProgress: Set<UUID> = []
    /// 启动恢复时不飞入：attach 后第一次 syncPins 建的是已钉好的旧窗口，
    /// 直接摆到保存的 frame；飞入 + toast 只属于用户当场钉的那一下。
    private var suppressFlyIn = false
    /// 屏幕变化的观察 token（EdgeDeck.screenObserver 同款写法）：单例常驻，
    /// 只装一次，attach 换 store 也不重复装。
    /// Task 6 协调员决定（M4）：同时观察两个通知——原计划点的
    /// NSScreen.screensDidChangeNotification 在 AppKit 里不存在（CI 报错
    /// type 'NSScreen' has no member），所以两个 token 都观察
    /// NSApplication.didChangeScreenParametersNotification（EdgeDeck.swift:241 /
    /// Notch.swift:388 同款；显示器增减、分辨率 / 排列变化时都发）。
    /// 两个都只调同一个 syncPins() 做重钳，syncPins 是幂等的，多发一次无害。
    private var screenChangeObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?
    private var screenObserverInstalled = false

    /// 接上 store，开始按 desktopPins / notes 的变化同步窗口。
    /// 照 EdgeDeckController.attach（EdgeDeck.swift）的订阅写法；
    /// 不同的是这里允许换 store（自测里单例要先后接不同的店）：
    /// 换了就取消旧订阅、按新店的 pins 重建窗口；接同一个店时只重同步一次。
    func attach(store: AppStore) {
        if self.store === store {
            syncPins()
            return
        }
        self.store = store
        cancellables.removeAll()
        // Published sends the initial values immediately during subscription.
        suppressFlyIn = true
        defer { suppressFlyIn = false }
        // @Published 在 willSet 先发新值：同步订阅里再读 store 属性还是旧值
        //（Notch 0.3.20 的 H1 同款病灶，见 Notch.swift:524-527——那次是 ON 路径
        // 被 guard 静默拦住）。所以这里不调无参 syncPins()（它读 store 旧值，
        // 窗口总比钉住晚一步、取下也等不到下一次变化），而是把订阅发来的新值
        // 当权威值传进去；没变的另外两项由 syncPins 读 store（那一刻没在赋值，
        // 读到的就是新值）。
        store.$desktopPins
            .sink { [weak self] pins in self?.syncPins(desktopPins: pins) }
            .store(in: &cancellables)
        // 墙里改 / 删 / 锁都会走 $notes：删了、锁了的便签窗口要立刻下来，
        // 不等下一轮 pin 变化（锁/删的钩子虽然已经取下 pin，但多一道订阅
        // 是同一份同步的兜底，不另外轮询）。
        store.$notes
            .sink { [weak self] notes in self?.syncPins(notes: notes) }
            .store(in: &cancellables)
        // 外观切换（系统浅/深、设置里改）也要同步面板：attach 原来只订了
        // $desktopPins 与 $notes，外观变了 syncPins 不跑、桌面窗就停在旧外观
        //（Task 3 复查 Minor M2）。syncPins 里每轮都下发 panel.appearance。
        store.$appearance
            .sink { [weak self] appearance in self?.syncPins(appearance: appearance) }
            .store(in: &cancellables)
        // 屏幕变化（显示器插拔 / 分辨率变）：Task 2 的 clamp 只在 syncPins 里跑，
        // 显示器拔了若没人再调 syncPins，钉住的窗口就 stranded 在看不见的地方。
        // 收到通知就重跑一次 syncPins，每扇窗重新按 Task 2 的规则钳回可见区。
        // EdgeDeck.screenObserver 同款写法（token 留着、闭包里 MainActor.assumeIsolated）。
        // Task 6 M4：两个通知都在同一个 screenObserverInstalled 门里装，
        // attach 换 store / 重复 attach 都不会重复订阅其中任何一个；
        // 两个 token 各自留着（与 EdgeDeck 的 screenObserver 单 token 同款做法）。
        if !screenObserverInstalled {
            screenObserverInstalled = true
            screenChangeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncPins() }
            }
            screenParametersObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncPins() }
            }
        }
        syncPins()
    }

    /// 按当前 desktopPins 重建窗口：一张活着的、没锁的便签一扇窗，
    /// 已有的复用，只调 frame / 层级；pin 没了的关掉。
    /// syncPins 是幂等的：同一状态调多次，窗口不动（frame 相等时不 setFrame，
    /// 已可见时不重复 orderFront），所以 $notes 每次变化都调它也无妨。
    /// 三个参数是订阅发来的新值（见 attach 的注释）：传了就以它为准，
    /// 没传才读 store——直接调 syncPins() 的调用点都不在一次属性赋值当中，
    /// 读到的就是新值。
    func syncPins(desktopPins freshPins: [DesktopPin]? = nil,
                  notes freshNotes: [Note]? = nil,
                  appearance freshAppearance: Appearance? = nil) {
        guard let store else { return }
        let pins = freshPins ?? store.desktopPins
        let notes = freshNotes ?? store.notes
        let appearance = freshAppearance ?? store.appearance
        let liveIDs = Set(notes
            .filter { !$0.isLocked && $0.deletedAt == nil }
            .map(\.id))
        var seen = Set<UUID>()
        for pin in pins {
            // 显示时再守一次：读盘过滤（Store.load）只管落盘时，
            // 运行时锁 / 删走 store 钩子取 pin，万一有漏网的也不上桌面。
            guard liveIDs.contains(pin.noteID) else { continue }
            guard let frame = Self.clampedFrame(for: pin) else { continue }
            guard let note = notes.first(where: { $0.id == pin.noteID }) else { continue }
            seen.insert(pin.noteID)
            let isNewPanel = panels[pin.noteID] == nil
            let panel: DesktopPinPanel
            if let existing = panels[pin.noteID] {
                panel = existing
            } else {
                let p = DesktopPinPanel(noteID: pin.noteID)
                panels[pin.noteID] = p
                panel = p
            }
            // Task 3：内容只在“新建面板”或“绑的 store 变了”时重建。
            // 旧代码的 EmptyView 占位无所谓复用哪家 store；PinnedNoteView 是
            // store 绑定的（environmentObject + liveSave 写回），面板在 store A 下
            // 建出来、换到 store B 后复用，会继续往 A 写——Task 2 复查 Minor 4。
            // 另一个办法是 attach 换 store 时关掉全部面板，但那会闪掉所有桌面窗；
            // 重建 contentView 只换内容，窗口本身不动，焦点/位置都不丢。
            // 同 store 下不重建：$notes 每改一个字都调 syncPins，重建会丢草稿和焦点。
            if contentStoreIDs[pin.noteID] != ObjectIdentifier(store) {
                panel.contentView = NSHostingView(
                    rootView: PinnedNoteView(note: note).environmentObject(store))
                contentStoreIDs[pin.noteID] = ObjectIdentifier(store)
            }
            // 独立面板不在主窗口的外观树里：照 CaptureController.show() 的做法，
            // 每次同步都把当前外观下发给面板，否则主窗口切浅色、
            // 桌面窗还是深色（反过来也一样）。
            panel.appearance = appearance.nsAppearance
            let level: NSWindow.Level = pin.alwaysOnTop ? .floating : Self.desktopLevel
            if panel.level != level { panel.level = level }
            if isNewPanel && !suppressFlyIn && !framesInProgress.contains(pin.noteID) {
                // Task 5 飞入：新面板先摆到飞入起点，再 0.25s easeOut 飞到保存的 frame。
                // 起点是屏幕中央（见 flyInOrigin 的注释：没有调用方传卡片 frame）。
                // 落点后弹一次 toast（首次钉是投屏提示，之后是“已钉到桌面”）。
                panel.setFrame(Self.flyInOrigin(for: frame), display: false)
                if !panel.isVisible { panel.orderFront(nil) }
                flyInAnimatedIDs.insert(pin.noteID)
                flyInFlightIDs.insert(pin.noteID)
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.flyInDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(frame, display: true)
                }
                // AppKit's window animator may defer its completion when the host
                // only pumps the run loop. Always settle the current panel at the
                // deadline, using the latest saved frame and presentation state.
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.flyInDuration) { [weak self, weak panel] in
                    guard let self, let panel, self.panels[pin.noteID] === panel,
                          self.flyInFlightIDs.remove(pin.noteID) != nil else { return }
                    self.syncPins()
                    self.showPinToast(for: pin.noteID)
                }
            } else {
                // M7：在拖 / 缩的窗口不抢 setFrame；飞入途中的也不抢（动画自己走）。
                if !framesInProgress.contains(pin.noteID),
                   !flyInFlightIDs.contains(pin.noteID),
                   panel.frame != frame {
                    panel.setFrame(frame, display: true)
                }
                if !panel.isVisible { panel.orderFront(nil) }
            }
        }
        // 先收 key 再关：直接改字典会撞「遍历中修改」的运行时错误。
        let stale = panels.keys.filter { !seen.contains($0) }
        for id in stale {
            contentStoreIDs.removeValue(forKey: id)
            // 飞行中的动画不再有窗口可落：清掉在途旗子，免得下次重钉同一张时
            // 普通路径被一个永远不会完成的动画拦住。flyInAnimatedIDs 不清
            //（它是“飞过”的记录，不是进行态，见它的注释）。
            flyInFlightIDs.remove(id)
            // M2（Task 5 复查）：手势取消 / 面板中途关闭时 onEnded 不跑，
            // 旗子留在这里清——否则这张便签的 setFrame 永远被拦住。
            framesInProgress.remove(id)
            if let panel = panels.removeValue(forKey: id) {
                // close() orders the panel out. AppKit may list it until other owners release it.
                panel.close()
            }
        }
    }

    func managesPanel(for noteID: UUID) -> Bool { panels[noteID] != nil }

    /// 置顶开关的唯一入口：先写 store（pin 的 alwaysOnTop），再立刻同步窗口层级。
    /// store 方法本身是空操作安全的（没钉住 / 已是目标状态时不动），这里不另做判断。
    func setAlwaysOnTop(_ id: UUID, _ on: Bool) {
        store?.setDesktopAlwaysOnTop(id, on)
        syncPins()
    }

    /// 拖动 / 缩放开始：立旗，syncPins 在这期间不对这张窗调 setFrame（M7）。
    /// 幂等：Set.insert，重入无害。
    func beginFrameInteraction(_ id: UUID) {
        framesInProgress.insert(id)
    }

    /// 拖动 / 缩放结束：清旗。必须在回写 frame（updateDesktopFrame）之前调，
    /// 否则那次回写触发的 syncPins 还会被旗子拦住、窗口贴不到网格上。
    /// 幂等：Set.remove，不在里面也没事。
    func endFrameInteraction(_ id: UUID) {
        framesInProgress.remove(id)
    }

    /// 钉成功后的 toast：首次钉是投屏提示（设计 §6.4“只提醒一次”），
    /// 之后每次是“已钉到桌面”。ToastCenter 一次只显示一条，所以首次钉
    /// 不另弹“已钉到桌面”——提示本身就是钉成功的反馈。
    /// 只在飞入收尾时调用：启动恢复（suppressFlyIn）不弹，
    /// 动画没跑完也不提前弹；0.25s 内又取下了也不弹（还钉着才算钉成功）。
    private func showPinToast(for noteID: UUID) {
        guard let store, store.isDesktopPinned(noteID) else { return }
        if !store.desktopScreenShareTipShown {
            store.desktopScreenShareTipShown = true
            ToastCenter.shared.show("桌面上的便签在投屏 / 截屏时也会一同出现", seconds: 6)
        } else {
            ToastCenter.shared.show("已钉到桌面")
        }
    }

    // MARK: 位置钳制

    /// 飞入时长（设计 §6.3“钉成功飞入动画”；计划 Task 5 步骤 3：0.25s easeOut）。
    static let flyInDuration: TimeInterval = 0.25
    /// 拖动 / 缩放松手后贴齐的网格间距（设计 §6.4“自动贴齐网格防乱”）。
    static let gridSpacing: CGFloat = 20

    /// 飞入起点：与目标同尺寸、落在目标屏幕可见区中央。
    /// 计划说“从墙卡片的 frame 飞过来”，但 Task 4 的墙入口调的是
    /// pinToDesktop(note.id, frame: nil, displayID: nil)，没有任何调用方
    /// 传卡片 frame——这里没有卡片 frame 可接。起点取屏幕中央是诚实的
    /// fallback；卡片 frame 的接线（WallView 把卡片 frame 传进来）是
    /// 未来的活，不在本任务里假装已接、也不改 WallView。
    /// 抽成静态函数是给 --desktoptest 断言用的（起点可算、落点可验，
    /// 飞行途中不逐帧量像素）。
    static func flyInOrigin(for target: CGRect) -> CGRect {
        let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGRect(x: vf.midX - target.width / 2, y: vf.midY - target.height / 2,
                      width: target.width, height: target.height)
    }

    /// 拖动 / 缩放松手后把窗口原点贴到 20pt 网格（设计 §6.4）。
    /// 只贴原点、不改尺寸；只在拖拽/缩放的松手点调用，
    /// store.updateDesktopFrame 本身不贴——编程式的 frame 回写
    ///（Task 1 测试断言的 [10, 20, 280, 200]）不受影响。
    /// 抽成静态函数是给 --desktoptest 断言用的。
    static func snappedFrame(_ frame: CGRect) -> CGRect {
        var f = frame
        f.origin.x = (frame.origin.x / gridSpacing).rounded() * gridSpacing
        f.origin.y = (frame.origin.y / gridSpacing).rounded() * gridSpacing
        return f
    }

    /// 把 pin 的 frame 钳到它所在显示器的可见区里。
    /// 返回 nil 有两种情况：frame 数组残缺（少于 4 个数）、或里面有 NaN/无限大
    ///（Task 3 补的守卫：坏数进 CGRect 会让 setFrame / intersects 行为未定义。
    /// Task 5 起 Store.load 的 validDesktopPins 也查 isFinite，这里是第二道防线：
    /// 运行时拼出来的 pin（测试里直接 append 的脏 pin）不走 load，
    /// 显示前仍要在这里拦一次。Task 3 复查 Minor M6 修正本注释。）
    static func clampedFrame(for pin: DesktopPin) -> CGRect? {
        guard pin.frame.count == 4,
              pin.frame.allSatisfy({ $0.isFinite }) else { return nil }
        var rect = CGRect(x: pin.frame[0], y: pin.frame[1],
                          width: max(pin.frame[2], AppStore.desktopPinMinSize.width),
                          height: max(pin.frame[3], AppStore.desktopPinMinSize.height))
        let screens = NSScreen.screens
        guard let screen = targetScreen(displayID: pin.displayID, screens: screens) else { return rect }
        let vf = screen.visibleFrame
        rect.size.width = min(rect.size.width, vf.width)
        rect.size.height = min(rect.size.height, vf.height)
        guard rect.intersects(vf) else {
            // 整张都在屏幕外（显示器拔了 / 坐标飞了）：回主屏可见区左下起 120pt，
            // 和默认钉住位置同一 inset，保证找得回来。
            // 计划原文写的是绝对坐标 (120, 120)；这里用可见区原点 +120，
            // 菜单栏 / Dock 把可见区顶起时也不会把窗推到可见区外面去。
            let main = NSScreen.main ?? screens.first ?? screen
            let mvf = main.visibleFrame
            rect.size.width = min(rect.size.width, mvf.width)
            rect.size.height = min(rect.size.height, mvf.height)
            rect.origin = CGPoint(x: mvf.minX + 120, y: mvf.minY + 120)
            return rect
        }
        // 只露一半的拉回可见区内：位置不动的前提下，至少保证整张都在屏里。
        rect.origin.x = min(max(rect.origin.x, vf.minX), vf.maxX - rect.size.width)
        rect.origin.y = min(max(rect.origin.y, vf.minY), vf.maxY - rect.size.height)
        return rect
    }

    /// pin 记的显示器还在就用它；没记、或那块屏已不在，就退回主屏。
    /// 没有任何屏幕（无头环境）时返回 nil，调用方原样用 frame。
    private static func targetScreen(displayID: UInt32?, screens: [NSScreen]) -> NSScreen? {
        if let displayID,
           let match = screens.first(where: { $0.displayID == displayID }) {
            return match
        }
        return NSScreen.main ?? screens.first
    }
}

// MARK: - NSScreen 显示器编号

extension NSScreen {
    /// CGDirectDisplayID：pin.displayID 存的就是这个值。
    /// deviceDescription 里 NSScreenNumber 是 NSNumber，取 uint32Value。
    var displayID: UInt32 {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

// MARK: - 桌面详情页（Task 3）
//
// VStack(spacing: 0)：顶栏（拖拽 + 置顶 + 取下，常驻可见）＋ 复用的墙详情编辑器
// （liveSave + flexibleWidth，关掉它自己的 ×）＋ 右下角缩放手柄（常驻可见）。
// 只有顶栏能拖动：内容区从不拖动，点内容就是编辑（设计 §5 第 2 条）；
// 置顶 / 取下 / 缩放手柄也常驻可见，绝不 hover 才出现（设计 §5 第 2–4 条、§6.3）。
// 背景是不透明便签纸色 + SwiftUI 自绘阴影，任何壁纸上字都可读（设计 §6.1；
// 毛玻璃层 2026-12-03 Task 3 复查已删，见 §6.1）。
struct PinnedNoteView: View {
    @EnvironmentObject private var store: AppStore
    let note: Note

    /// 顶栏拖拽要调 window.performDrag(with:)：SwiftUI 手势拿不到 NSEvent，
    /// 所以窗口句柄由 WindowAccessor（NoteWallApp.swift）探出来，存在这里。
    @State private var window: NSWindow?
    /// 缩放手柄拖动起点的窗口 frame：拖动中只改窗口 frame，松手才写 store
    ///（updateDesktopFrame 里有落盘，每动一格都写盘太重）。
    @State private var resizeStartFrame: CGRect?

    /// 墙里最新的那份：拖拽条的 tag / 纸色 / 置顶态都跟着 store 走，
    /// 不用建面板那一刻的快照——syncPins 同 store 下不重建 contentView，
    /// 所以快照会旧；environmentObject 的 store 是活的，这里每次渲染都重读。
    /// 注意：NoteDetailSheet 的草稿箱（box）仍用建视图时的 note 初始化，
    /// 墙里改字不会中途冲掉桌面正在敲的字（和墙里详情页的草稿模型一致）。
    private var liveNote: Note {
        store.notes.first(where: { $0.id == note.id }) ?? note
    }
    private var isOnTop: Bool {
        store.desktopPins.first(where: { $0.noteID == note.id })?.alwaysOnTop ?? false
    }

    var body: some View {
        VStack(spacing: 0) {
            dragBar
            NoteDetailSheet(note: liveNote, onClose: {}, liveSave: true,
                            flexibleWidth: true, showCloseButton: false)
            resizeBar
        }
        .background(
            // 不透明纸色 + SwiftUI 自绘阴影（设计 §6.1，2026-12-03 复查决定）：
            // 毛玻璃层已删——纸色本身不透明，那层平时就被纸色盖住、看不见，
            // 留着只是死代码；纸改透明会改纸色相对墙里的呈现，须另行决策，
            // 不在此轮做。可读性由不透明纸色 + 阴影达成。
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(liveNote.paper.paper)
            // 阴影由 SwiftUI 自绘：面板 hasShadow = false（同 CapturePanel 的理由，
            // 系统阴影会在圆角外面画方形），这里按圆角形状画。
            .shadow(color: .black.opacity(0.25), radius: 12, x: 0, y: 4)
        )
    }

    // MARK: 顶栏——唯一能拖动的地方

    private var dragBar: some View {
        ZStack {
            // 拖拽层在最底层：点在按钮上走按钮，点在其他地方走 performDrag。
            // grip / tag 文字关掉 hitTesting，点在字上也能拖（字本身不需要点按）。
            DesktopDragHandleView(
                onDragStart: { DesktopPinController.shared.beginFrameInteraction(note.id) },
                onDragEnd: { frame in
                    // 先清旗再回写：回写触发的 syncPins 要把窗口贴到网格上，
                    // 旗子还在就会拦住那次 setFrame（见 endFrameInteraction）。
                    DesktopPinController.shared.endFrameInteraction(note.id)
                    store.updateDesktopFrame(note.id, DesktopPinController.snappedFrame(frame),
                                             displayID: nil)
                })
            // 必须显式铺满：裸 NSViewRepresentable 不保证占满 ZStack，
            // 没尺寸的拖拽层等于顶栏大半区域拖不动（Task 3 复查 Blocker B2）。
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 6) {
                Image(systemName: "line.horizontal.3")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(liveNote.paper.ink.opacity(0.45))
                    .allowsHitTesting(false)
                Text(liveNote.tag.isEmpty ? "便签" : liveNote.tag)
                    .font(.ui(T.auxSize, .medium))
                    .foregroundStyle(liveNote.paper.ink.opacity(0.7))
                    .allowsHitTesting(false)
                    .lineLimit(1)
                Spacer(minLength: 8)
                topToggle
                unpinButton
            }
            .padding(.horizontal, 10)
        }
        .frame(height: 28)
        .background(WindowAccessor { window = $0 })
    }

    /// 置顶开关：一点切换，状态一眼能分清——置顶时是深色实心底 + 纸色字，
    /// 桌面态是淡底 + 墨色字（设计 §5 第 3 条、§6.3）。
    private var topToggle: some View {
        Button {
            store.setDesktopAlwaysOnTop(note.id, !isOnTop)
        } label: {
            Text("置顶")
                .font(.ui(T.captionSize, .medium))
                .foregroundStyle(isOnTop ? liveNote.paper.paper : liveNote.paper.ink.opacity(0.75))
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isOnTop
                              ? liveNote.paper.ink.opacity(0.85)
                              : liveNote.paper.ink.opacity(0.08))
                )
        }
        .buttonStyle(.plain).handCursor()
        .accessibilityLabel(isOnTop ? "取消置顶" : "置顶")
        .help(isOnTop ? "已置顶：这张便签浮在其他窗口上面。点按回到桌面层。"
                      : "置顶：让这张便签浮在其他窗口上面")
    }

    /// 取下按钮：图钉弹起态（空心 pin——填实的是“已按下去”，空心的是“弹起”，
    /// 点按就是把钉住的便签从桌面上起下来；设计 §5 第 4 条）。
    /// 取下 ≠ 删除：便签还留在墙里（store.unpinFromDesktop 只删 pin）。
    private var unpinButton: some View {
        Button {
            store.unpinFromDesktop(note.id)
        } label: {
            Image(systemName: "pin")
                .font(.icon(12, .medium))
                .foregroundStyle(liveNote.paper.ink.opacity(0.75))
                .frame(width: 22, height: 22)
                .background(Circle().fill(liveNote.paper.ink.opacity(0.08)))
        }
        .buttonStyle(.plain).handCursor()
        .accessibilityLabel("从桌面取下")
        .help("从桌面取下（便签还留在墙里）")
    }

    // MARK: 缩放手柄——右下角，常驻可见

    private var resizeBar: some View {
        HStack {
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(liveNote.paper.ink.opacity(0.45))
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
                .gesture(resizeGesture)
        }
        .frame(height: 22)
    }

    /// 右下角缩放的 frame 算法（Task 3 复查 Blocker B1 修正）：
    /// 顶边固定不动——往下拉（translation.height > 0）是长高，底边往下走；
    /// 往上拉是缩短，底边往上走。旧算法是 `start.height - translation.height`
    /// 且 origin 不动：往下拉反而缩短、顶边跟着往下掉，手柄脱离光标。
    /// 下限夹到 280×200 时同一公式仍保顶边不动。
    /// 抽成静态函数是给 --desktoptest 断言用的（手势本身无法在测试里直接驱动）。
    static func resizedFrame(start: CGRect, translation: CGSize) -> CGRect {
        let width = max(start.width + translation.width,
                        AppStore.desktopPinMinSize.width)
        let height = max(start.height + translation.height,
                         AppStore.desktopPinMinSize.height)
        var frame = start
        frame.size = CGSize(width: width, height: height)
        frame.origin.y = start.origin.y + start.height - height
        return frame
    }

    /// 拖动中直接改窗口 frame（不经过 store，不落盘）；松手才调
    /// store.updateDesktopFrame 持久化——280×200 下限由它最后再夹一次。
    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard let window else { return }
                if resizeStartFrame == nil {
                    resizeStartFrame = window.frame
                    // M7：缩放一开始就立旗，墙里 keystroke 触发的 syncPins
                    // 在这期间不对这张窗调 setFrame，不会把缩放拖到一半的窗口拽回旧 frame。
                    DesktopPinController.shared.beginFrameInteraction(note.id)
                }
                guard let start = resizeStartFrame else { return }
                window.setFrame(Self.resizedFrame(start: start,
                                                  translation: value.translation),
                                display: true)
            }
            .onEnded { _ in
                // 先清旗再回写（同拖拽条的 onDragEnd），再把松手位置贴到 20pt 网格。
                DesktopPinController.shared.endFrameInteraction(note.id)
                if let window {
                    store.updateDesktopFrame(note.id, DesktopPinController.snappedFrame(window.frame),
                                             displayID: nil)
                }
                resizeStartFrame = nil
            }
    }
}

/// 顶栏的拖拽层：一个透明 NSView，mouseDown 里调 window.performDrag(with:)。
/// SwiftUI 的 DragGesture 拿不到 NSEvent，performDrag 必须在 mouseDown 里调，
/// 所以这里用 NSViewRepresentable 而不用手势（手势改窗口 origin 是另一条路，
/// 但拿不到系统拖拽的 Space 跟随行为）。
/// 放在 ZStack 最底层：按钮在它上面，照常点按；grip / tag 文字关了 hitTesting，
/// 点在字上也落到这里。
/// 注意：这里特意不用 private——--desktoptest 要按类型找到底下的
/// DesktopDragHandleNSView，断言它的 frame 铺满顶栏（Task 3 复查 B2）。
struct DesktopDragHandleView: NSViewRepresentable {
    var onDragStart: (() -> Void)?
    var onDragEnd: ((CGRect) -> Void)?

    func makeNSView(context: Context) -> NSView {
        let v = DesktopDragHandleNSView()
        v.onDragStart = onDragStart
        v.onDragEnd = onDragEnd
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let handle = nsView as? DesktopDragHandleNSView else { return }
        handle.onDragStart = onDragStart
        handle.onDragEnd = onDragEnd
    }

    final class DesktopDragHandleNSView: NSView {
        var onDragStart: (() -> Void)?
        var onDragEnd: ((CGRect) -> Void)?
        override func mouseDown(with event: NSEvent) {
            // 窗口不在时不立旗：onDragStart 立了旗、onDragEnd 不跑，旗子就漏了，
            // syncPins 从此再也不调这张窗的 frame。实践中视图一定在面板里，
            // 这里只是把“立旗必有对应的清旗”写死。
            guard let window else { return }
            // M7：performDrag 是同步的（松开才返回），开始前立旗；
            // 清旗在调用方的 onDragEnd 里（回写 frame 也在那里，
            // 顺序必须是「清旗 → 回写」）。
            onDragStart?()
            window.performDrag(with: event)
            // performDrag 是同步的：鼠标松开才返回，回来时窗口已经停在新位置，
            // 这时把 frame 写回 store（updateDesktopFrame 里夹 280×200 下限 + 落盘）。
            onDragEnd?(window.frame)
        }
    }
}
