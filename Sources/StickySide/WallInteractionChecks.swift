import AppKit
import SwiftUI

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

    static func run(capture: Bool) -> Never {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(capture ? .accessory : .regular)
        NSApp.finishLaunching()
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
            // 图片粘贴提示出现时，底栏给提示让出约 46pt，计时按钮同步左移。
            let hasPasteHint = controller.model.clipboardHasImage
            print("图片粘贴提示", hasPasteHint)
            click(w, hasPasteHint ? 300 : 345, 177)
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
            func toggle() {
                click(w, w.contentView!.bounds.width - 296, 45)
                pump(1.7)
            }
            toggle()
            check(w.styleMask.contains(.fullScreen) && w.frame.width == w.screen?.frame.width, "点击进入系统全屏")
            shot(w, "browse-full.png")
            guard w.styleMask.contains(.fullScreen) else { exit(1) }
            click(w, 237, 109)
            check(store.contentFilter == .checklist && !store.visibleNotes.isEmpty &&
                  store.visibleNotes.allSatisfy { $0.isChecklist }, "全屏筛选清单")
            click(w, 46, 109)
            check(store.contentFilter == .all, "切回全部")
            click(w, w.contentView!.bounds.width - 130, 50)
            (w.firstResponder as? NSTextView)?.insertText("灵感", replacementRange: NSRange(location: NSNotFound, length: 0))
            pump(0.4)
            check(store.searchText == "灵感", "全屏打开搜索并输入")
            shot(w, "browse-search.png")
            click(w, 50, 330)
            check(store.searchText.isEmpty && w.styleMask.contains(.fullScreen), "关闭搜索保留全屏")
            toggle()
            check(!w.styleMask.contains(.fullScreen), "点击退出全屏")
            click(w, 330, 172)
            check((w.firstResponder as? NSTextView)?.string == "QA-draft", "退出后草稿保留")
            shot(w, "browse-after.png")
            toggle()
            if w.styleMask.contains(.fullScreen) {
                w.toggleFullScreen(nil)
                pump(2)
                click(w, 330, 172)
                check(!w.styleMask.contains(.fullScreen) && (w.firstResponder as? NSTextView)?.string == "QA-draft", "系统退出全屏恢复编辑器")
            } else { check(false, "再次进入全屏") }
        }
        exit(failures == 0 ? 0 : 1)
    }
}
