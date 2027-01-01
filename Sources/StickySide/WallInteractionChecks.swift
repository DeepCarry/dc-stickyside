import AppKit
import SwiftUI

// 仅在界面验收进程收集 SwiftUI 最终布局，坐标以窗口内容左上为原点。
enum WallRegion: String {
    case capturePin, detailTags, notchRow, scaleValue, detailActions, detailClose, captureActions, captureClose, searchPanel
    case replay, cardTrigger, sortTrigger, dockChoice, timeChoice, policyChoice, idleChoice, desktopChoice, filterTrigger
    case topArea, fold, checkFilter, allFilter, otherFilter
    case heading, filters, guide, composer, brand, dismiss, browse, search
}

@MainActor
enum WallFrames {
    static var enabled = false
    static var frames: [WallRegion: CGRect] = [:]
}

extension View {
    @MainActor @ViewBuilder
    func measureWall(_ region: WallRegion) -> some View {
        if WallFrames.enabled {
            onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wallContent")) } action: { rect in
                WallFrames.frames[region] = rect
            }
        } else {
            self
        }
    }
}

@MainActor
enum WallInteractionChecks {
    // Capture this process's live window, including AppKit editors, without recording other apps.
    @discardableResult static func shot(_ window: NSWindow, _ path: String) -> Int {
        guard window.isVisible, let view = window.contentView else { return 0 }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return 0 }
        do { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        catch { print(error); return 0 }
        print("PNG", path, view.bounds.size)
        return data.count
    }

    private static func pump(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02),
                                           inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            NSApp.updateWindows()
        }
    }

    private static func click(_ window: NSWindow, _ x: CGFloat, _ y: CGFloat) {
        let view = window.contentView!
        let point = view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            NSApp.postEvent(event, atStart: false)
        }
        pump(0.4)
    }

    static func firstUse() -> Never {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "✓" : "✗", name)
            if !ok { failures += 1 }
        }
        WallFrames.enabled = true
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
                         styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        func tap(_ region: WallRegion) {
            guard let rect = WallFrames.frames[region] else { check(false, "缺少 " + region.rawValue); return }
            click(w, rect.midX, rect.midY)
        }
        func verifyFonts(_ size: CGFloat) {
            func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
                if let result = view as? V { return result }
                for child in view.subviews {
                    if let result = find(type, in: child) { return result }
                }
                return nil
            }
            guard let content = w.contentView,
                  let editor = find(PlainTextScrollView.self, in: content)?.documentView as? NSTextView,
                  let placeholder = find(EditorPlaceholderView.self, in: content) else {
                check(false, "找不到编辑器或占位文字"); return
            }
            check(editor.font?.pointSize == size && placeholder.font.pointSize == size,
                  "编辑器和占位文字均为 \(size) pt")
        }
        func audit(_ name: String, guide: Bool = true) {
            let frames = WallFrames.frames
            guard let heading = frames[.heading], let filters = frames[.filters],
                  let composer = frames[.composer], let brand = frames[.brand] else {
                check(false, "缺少布局测量 " + name); return
            }
            var rows = [heading, filters]
            if guide {
                guard let strip = frames[.guide] else { check(false, "缺少引导条"); return }
                rows.append(strip)
            }
            rows.append(composer)
            let gaps = zip(rows, rows.dropFirst()).map { $1.minY - $0.maxY }
            print(name, "gaps", gaps, "brand", brand, "rows", rows)
            check(gaps.allSatisfy { abs($0 - 16) <= 1 }, name + " 相邻区域间隔 16pt")
            check(rows.allSatisfy { abs($0.minX - composer.minX) <= 1 && abs($0.maxX - composer.maxX) <= 1 },
                  name + " 主列左右对齐")
            if let browse = frames[.browse], let search = frames[.search] {
                check(abs(search.midY - browse.midY) <= 1, name + " 搜索与浏览居中")
            } else { check(false, "缺少标题操作测量") }
            check(heading.minY >= 0 && composer.maxY <= (w.contentView?.bounds.height ?? 0) - 12,
                  name + " 标题和编辑区未超出窗口")
            check(brand.height <= 56 && brand.height >= 28, name + " 侧栏品牌头高度")
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        let missing = VaultManager.resolve(storedPath: "/missing", storedRootExists: false, legacyStoreExists: true)
        check(missing == .needsChoice(.storedMissing), "仓库丢失不回落到旧仓库")
        check(VaultManager.resolve(storedPath: nil, storedRootExists: false, legacyStoreExists: true)
              == .use(Paths.legacySupport), "旧用户沿用原仓库")
        var selected: URL?
        w.contentView = NSHostingView(rootView: VaultChooserView(localBase: base, onSelect: { selected = $0 }))
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        pump(0.7)
        check(shot(w, "welcome.png") > 0, "欢迎页")
        click(w, 240, 233)
        guard let vault = selected else { print("✗ 未选中本地仓库"); exit(1) }
        check(vault.lastPathComponent == "StickySide", "直接开始创建本地仓库")
        check((try? VaultManager.createLocalVault(in: base)) == nil, "同名目录不覆盖")
        Paths.overrideRoot = vault
        let store = AppStore()
        let edge = EdgeDeckController.shared
        edge.attach(store: store)
        let host = NSHostingView(rootView: WallView().environmentObject(store))
        host.sizingOptions = []
        w.contentView = host
        w.setContentSize(NSSize(width: 1100, height: 760))
        AppContext.shared.wallWindow = w
        w.center()
        w.makeKeyAndOrderFront(nil)
        pump(0.9)
        check(store.notes.isEmpty && store.firstUse == .write, "空仓库无示例")
        check(store.add(text: " ", paper: .blue, tag: "") == nil && store.firstUse == .write, "空白不推进")
        audit("write")
        check(shot(w, "write.png") > 0, "首屏截图")
        w.setContentSize(NSSize(width: 720, height: 480))
        store.fontScale = 1.30
        pump(0.6)
        audit("large")
        verifyFonts(19.5)
        check(shot(w, "large.png") > 0, "窄屏大字截图")
        for width in [835, 836, 837] {
            w.setContentSize(NSSize(width: width, height: 580))
            pump(0.25)
            audit("breakpoint-\(width)")
        }
        store.fontScale = 1
        w.setContentSize(NSSize(width: 1100, height: 650))
        pump(0.6)
        verifyFonts(15)
        tap(.composer)
        check(w.firstResponder is NSTextView, "点击输入区获得焦点")
        (w.firstResponder as? NSTextView)?.insertText("QA-first", replacementRange: NSRange(location: NSNotFound, length: 0))
        pump(0.3)
        // ViewThatFits 会预排版未展示的备选行。按可见纸张右下角定位固定的提交按钮。
        if let paper = WallFrames.frames[.composer] {
            click(w, paper.maxX - 48, paper.maxY - 31)
        } else { check(false, "提交时缺少编辑区") }
        pump(0.7)
        audit("retrieve")
        check(shot(w, "retrieve.png") > 0, "retrieve 截图")
        check(store.notes.first?.text == "QA-first" && AppStore().firstUse == .retrieve, "墙上录入并持久化进度")
        store.didPullFromEdge(UUID())
        check(store.firstUse == .retrieve, "无效便签不推进")
        edge.model.phase = .fan
        edge.reposition(animated: false)
        pump(0.4)
        if let panel = NSApp.windows.first(where: { $0.isVisible && $0.level == .floating }) {
            shot(panel, "fan.png")
            click(panel, panel.frame.width / 2, panel.frame.height / 2)
            pump(0.6)
            shot(panel, "pull.png")
            check(edge.model.draft == "QA-first" && edge.model.phase.isPull, "点开边缘便签并读回原文")
        } else { check(false, "边缘窗口出现") }
        check(AppStore().firstUse == .finished, "真实取回后完成")
        audit("finished")
        check(shot(w, "finished.png") > 0, "finished 截图")
        edge.collapse()
        w.setContentSize(NSSize(width: 720, height: 480))
        w.appearance = NSAppearance(named: .darkAqua)
        pump(0.6)
        check(w.contentView?.bounds.size == NSSize(width: 720, height: 480), "最小窗口尺寸")
        audit("compact")
        check(shot(w, "compact.png") > 0, "compact 截图")
        store.dismissFirstUse()
        let old = AppStore()
        check(old.firstUse == nil && old.notes.first?.text == "QA-first", "无进度字段的仓库保留数据且不重放")
        let prefs = UserDefaults(suiteName: UUID().uuidString)!
        let app = base.appendingPathComponent("Trial.app")
        try! FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        store.prepareGuide(bundle: app, defaults: prefs, version: "58")
        check(store.firstUse == .write && store.notes.first?.text == "QA-first", "旧仓库首次识别安装")
        store.dismissFirstUse()
        store.prepareGuide(bundle: app, defaults: prefs, version: "58")
        check(store.firstUse == nil, "重启不重放")
        try! FileManager.default.moveItem(at: app, to: base.appendingPathComponent("Trash.app"))
        try! FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        store.prepareGuide(bundle: app, defaults: prefs, version: "58")
        check(store.firstUse == .write && store.notes.first?.text == "QA-first", "同路径重装保留旧便签并重放")
        store.dismissFirstUse()
        store.prepareGuide(bundle: base, defaults: prefs, version: "59")
        check(store.firstUse == nil, "版本升级不重放")
        store.restartGuide()
        check(AppStore().firstUse == .write, "重新体验持久化")
        w.appearance = NSAppearance(named: .aqua)
        w.setContentSize(NSSize(width: 1100, height: 760))
        store.fontScale = 1
        w.setContentSize(NSSize(width: 944, height: 640))
        w.center()
        let target = store.addWall("TEMP")
        pump(0.6)
        shot(w, "menu-before.png")
        let prior = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        func popup(_ name: String) -> NSWindow? {
            let window = NSApp.windows.first { $0.isVisible && !prior.contains($0.windowNumber) && $0.frame.width > 150 }
            check(window != nil, "展开 " + name)
            if let window {
                print(name, w.frame, window.frame, WallFrames.frames[.brand] as Any)
                check(shot(window, "menu-" + name + ".png") > 0, name)
            }
            return window
        }
        tap(.brand)
        if let panel = popup("light") {
            if let anchor = WallFrames.frames[.brand] {
                let y = w.frame.minY + w.contentView!.bounds.height - anchor.maxY
                check(abs(panel.frame.maxY - y) <= 16 && panel.frame.contains(NSPoint(x: w.frame.minX + anchor.midX, y: panel.frame.midY)), "展开位置贴合品牌入口")
            }
            click(panel, 80, 101)
            check(store.selectedWallID == target.id && !panel.isVisible, "选中墙并关闭")
            shot(w, "menu-after.png")
        }
        w.appearance = NSAppearance(named: .darkAqua)
        store.fontScale = 1.3
        pump(0.4)
        tap(.brand)
        func key(_ panel: NSWindow, _ code: UInt16, _ chars: String) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            NSApp.sendEvent(e)
            pump(0.35)
        }
        if let panel = popup("dark") {
            key(panel, 53, "\u{1b}")
            check(!panel.isVisible && store.selectedWallID == target.id, "Esc 关闭不误选")
        }
        tap(.sortTrigger)
        if let panel = popup("sort") {
            click(panel, 65, 62)
            check(store.sortMode == .oldest && !panel.isVisible, "排序生效")
            shot(w, "menu-sorted.png")
        }
        tap(.brand)
        if let panel = popup("cancel") {
            click(w, 455, 14)
            check(!panel.isVisible && store.selectedWallID == target.id, "点外部取消")
        }
        for n in 1...14 { _ = store.addWall("项目分类与长标题的测试记录第 \(n) 组") }
        pump(0.5)
        tap(.brand)
        if let panel = popup("long") {
            for _ in 0..<10 { key(panel, 125, "\u{f701}") }
            shot(panel, "menu-scroll.png")
            key(panel, 36, "\r")
            check(!panel.isVisible && store.selectedWallID == store.walls[11].id, "方向键滚动后回车选中")
        }
        store.dismissFirstUse()
        store.fontScale = 1
        store.selectedWallID = nil
        w.appearance = NSAppearance(named: .aqua)
        pump(0.6)
        tap(.filterTrigger)
        if let filter = popup("filter") {
            if let t = WallFrames.frames[.timeChoice] {
                click(filter, t.midX, t.midY)
                if let nested = NSApp.windows.first(where: { $0.isVisible && $0 != filter && !prior.contains($0.windowNumber) && $0.frame.width > 150 }) {
                    shot(nested, "menu-time.png")
                    click(nested, 70, 62)
                    check(store.timeFilter == .today && !nested.isVisible, "筛选二级选择生效")
                } else { check(false, "未展开时间") }
            } else { check(false, "时间入口不存在") }
            if filter.isVisible { key(filter, 53, "\u{1b}") }
        }
        pump(0.5)
        tap(.cardTrigger)
        if let panel = popup("card") {
            check(panel.isVisible && w.attachedSheet == nil, "更多操作不打开详情")
            let originalHeight = panel.frame.height
            click(panel, 82, 177)
            check(panel.isVisible && panel.frame.height != originalHeight && shot(panel, "menu-move.png") > 0, "移动到墙子菜单")
            key(panel, 53, "\u{1b}")
            check(panel.isVisible, "返回卡片菜单")
            key(panel, 53, "\u{1b}")
            check(!panel.isVisible, "退出卡片菜单")
        }
        var closed = false
        func settings(_ section: SettingsSection?) {
            let ui = WallUI()
            ui.settingsSection = section
            w.contentView = NSHostingView(rootView: SettingsSheet(ui: ui) { closed = true }
                .environmentObject(store).coordinateSpace(name: "wallContent"))
            w.setContentSize(NSSize(width: 600, height: 640))
            w.center()
            pump(0.7)
        }
        settings(.edge)
        shot(w, "menu-settings.png")
        tap(.dockChoice)
        if let panel = popup("edge") {
            click(panel, 60, 24)
            check(store.edgeSide == .left && !panel.isVisible, "停靠方向选择生效")
            shot(w, "menu-left.png")
        }
        tap(.policyChoice)
        if let panel = popup("policy") {
            click(panel, 60, 24)
            check(store.unlockPolicy == .session && !panel.isVisible, "本次运行启用闲置重锁")
        }
        tap(.idleChoice)
        if let panel = popup("idle") {
            click(panel, 60, 100)
            check(store.idleRelock == .minutes60 && !panel.isVisible, "闲置重锁改为一小时")
            shot(w, "menu-security.png")
        }
        if let note = store.notes.first {
            w.contentView = NSHostingView(rootView: PinnedNoteView(note: note)
                .environmentObject(store).coordinateSpace(name: "wallContent"))
            w.setContentSize(NSSize(width: 320, height: 210))
            w.center()
            pump(0.5)
            shot(w, "menu-desktop.png")
            tap(.desktopChoice)
            if let panel = popup("tags") {
                click(panel, 70, 100)
                check(store.notes.first?.tag == "待办" && store.notes.first?.text == "- [ ] QA-first" && !panel.isVisible, "桌面类型切换写回")
                shot(w, "menu-tagged.png")
            }
        }
        settings(nil)
        shot(w, "menu-replay.png")
        tap(.replay)
        check(closed && store.firstUse == .write && store.notes.first?.text == "- [ ] QA-first", "点重新体验关闭设置并保留便签")
        store.dismissFirstUse()
        var future = try! JSONDecoder.archive.decode(Archive.self, from: Data(contentsOf: Paths.storeFile))
        future.firstUse = "unknown"
        try! JSONEncoder.archive.encode(future).write(to: Paths.storeFile, options: .atomic)
        let newer = AppStore()
        check(newer.firstUse == nil && newer.notes.first?.text == "- [ ] QA-first", "未知引导阶段不损坏存档")
        pump(0.6)
        Paths.overrideRoot = base.appendingPathComponent("skip")
        let skip = AppStore()
        w.appearance = NSAppearance(named: .aqua)
        w.contentView = NSHostingView(rootView: WallView().environmentObject(skip))
        // 更换 NSHostingView 会重算窗口初始尺寸，安装后再固定验收宽度。
        w.setContentSize(NSSize(width: 1100, height: 650))
        pump(0.7)
        tap(.dismiss)
        check(w.contentView?.bounds.width == 1100, "跳过场景窗口宽度")
        audit("skip", guide: false)
        check(shot(w, "skip.png") > 0, "跳过截图")
        check(skip.firstUse == nil && AppStore().firstUse == nil && skip.notes.isEmpty, "点击跳过后重读不再提示")
        pump(0.5)
        try? FileManager.default.removeItem(at: base)
        exit(failures == 0 ? 0 : 1)
    }

    static func run(capture: Bool) -> Never {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(capture ? .accessory : .regular)
        NSApp.finishLaunching()
        WallFrames.enabled = !capture
        let store = AppStore.demo()
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "✓" : "✗", name)
            if !ok { failures += 1 }
        }
        if capture {
            let controller = CaptureController.shared
            controller.attach(store: store)
            controller.show()
            pump(0.8)
            guard let w = NSApp.windows.compactMap({ $0 as? CapturePanel }).first else { exit(1) }
            check(w.isVisible && w.isOnActiveSpace && w.isKeyWindow, "面板在当前空间接收输入")
            (w.firstResponder as? NSTextView)?.insertText("QA-24", replacementRange: NSRange(location: NSNotFound, length: 0))
            pump(0.3)
            let target = controller.model.walls[1]
            shot(w, "capture-before.png")
            click(w, 65, 177)
            check(controller.model.choosingWall, "点击墙名打开列表")
            shot(w, "capture-list.png")
            click(w, 100, 112)
            check(!controller.model.choosingWall && controller.model.wallID == target.id, "点击第二面墙")
            // 粘贴提示在顶栏，底部计时按钮不再随剪贴板状态移动。
            click(w, 345, 177)
            check(controller.model.temporary, "点亮 24h")
            shot(w, "capture-selected.png")
            click(w, 490, 177)
            check(!w.isVisible && store.notes.last?.text == "QA-24" && store.notes.last?.wallID == target.id &&
                  store.notes.last?.expiresAt != nil, "保存至目标墙并关闭")
            controller.show()
            pump(0.5)
            check(!controller.model.temporary && controller.model.text.isEmpty, "重开后清空草稿和计时开关")
            click(w, 65, 177)
            click(w, 510, 48)
            check(!controller.model.choosingWall && w.isVisible, "取消选墙仍可继续编辑")
            controller.hide()
            for i in 1...12 { _ = store.addWall("长列表第\(i)面墙") }
            controller.show()
            pump(0.5)
            click(w, 65, 177)
            click(w, 100, 112)
            check(controller.model.wallID == target.id && !controller.model.choosingWall, "可滚动列表选择工作墙")
            controller.hide()
        } else {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.collectionBehavior = [.fullScreenPrimary]
            w.contentView = NSHostingView(rootView: WallView().environmentObject(store))
            w.setContentSize(NSSize(width: 1100, height: 760))
            AppContext.shared.wallWindow = w
            w.center()
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            pump(1)
            click(w, 330, 172)
            (w.firstResponder as? NSTextView)?.insertText("QA-draft", replacementRange: NSRange(location: NSNotFound, length: 0))
            pump(0.4)
            check((w.firstResponder as? NSTextView)?.string == "QA-draft", "输入草稿")
            shot(w, "browse-before.png")
            func tap(_ region: WallRegion) {
                guard let r = WallFrames.frames[region] else { check(false, "missing " + region.rawValue); return }
                click(w, r.midX, r.midY)
            }
            func toggle() { tap(.browse); pump(1.7) }
            let originalHeight = WallFrames.frames[.topArea]!.height
            tap(.fold)
            let foldedHeight = WallFrames.frames[.topArea]!.height
            check(foldedHeight < originalHeight - 100 && !w.styleMask.contains(.fullScreen), "窗口收起编辑区")
            shot(w, "browse-folded.png")
            toggle()
            check(w.styleMask.contains(.fullScreen) && w.frame.width == w.screen?.frame.width, "点击进入系统全屏")
            shot(w, "browse-full.png")
            guard w.styleMask.contains(.fullScreen) else { exit(1) }
            print("top heights", originalHeight, foldedHeight, WallFrames.frames[.topArea]!.height)
            check(WallFrames.frames[.topArea]!.height <= 56, "全屏工具行不高于 56pt")
            tap(.checkFilter)
            check(store.contentFilter == .checklist && !store.visibleNotes.isEmpty &&
                  store.visibleNotes.allSatisfy { $0.isChecklist }, "全屏筛选清单")
            tap(.allFilter)
            check(store.contentFilter == .all, "切回全部")
            tap(.search)
            (w.firstResponder as? NSTextView)?.insertText("灵感", replacementRange: NSRange(location: NSNotFound, length: 0))
            pump(0.4)
            check(store.searchText == "灵感", "全屏打开搜索并输入")
            shot(w, "browse-search.png")
            click(w, 50, 330)
            check(store.searchText.isEmpty && w.styleMask.contains(.fullScreen), "关闭搜索保留全屏")
            toggle()
            check(!w.styleMask.contains(.fullScreen), "点击退出全屏")
            check(WallFrames.frames[.topArea]?.height == foldedHeight, "退出仍为收起状态")
            tap(.fold)
            tap(.composer)
            check((w.firstResponder as? NSTextView)?.string == "QA-draft", "退出后草稿保留")
            shot(w, "browse-after.png")
            // 系统退出后 AppKit 可能还原出宽于屏幕的窗口，先让按钮回到可见区。
            if let visible = w.screen?.visibleFrame, w.frame.width > visible.width {
                w.setFrame(w.constrainFrameRect(NSRect(origin: visible.origin, size: NSSize(
                    width: visible.width, height: min(w.frame.height, visible.height))), to: w.screen),
                    display: true)
                pump(0.6)
            }
            print("再次进入", w.frame, WallFrames.frames[.browse] as Any)
            toggle()
            if w.styleMask.contains(.fullScreen) {
                store.fontScale = 1.3
                pump(0.5)
                shot(w, "browse-large.png")
                check(WallFrames.frames[.topArea]!.height <= 56, "放大全屏仍为单行")
                if w.frame.width < 1180 {
                    // AppKit 弹窗的外边距随 SDK 变化，用新出现的窗口和实际筛选结果判断。
                    let existing = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
                    tap(.filters)
                    if let panel = NSApp.windows.first(where: {
                        $0.isVisible && !existing.contains($0.windowNumber) && $0.frame.width > 150
                    }) {
                        check(shot(panel, "browse-types.png") > 0, "展开类型选择")
                        click(panel, 70, 70)
                        check(store.contentFilter == .text && !panel.isVisible, "收窄后仍可筛选")
                    } else { check(false, "类型选择未展开") }
                }
                store.fontScale = 1
                w.toggleFullScreen(nil)
                pump(2)
                tap(.composer)
                check(!w.styleMask.contains(.fullScreen) && (w.firstResponder as? NSTextView)?.string == "QA-draft", "系统退出全屏恢复编辑器")
            } else { check(false, "再次进入全屏") }
        }
        exit(failures == 0 ? 0 : 1)
    }
}
