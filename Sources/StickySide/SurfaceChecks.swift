import AppKit
import SwiftUI

/// 以真实 AppKit 窗口检查组件。数据、仓库路径和截图都隔离在测试进程内。
@MainActor enum SurfaceChecks {
    static func run() -> Never {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        Paths.overrideRoot = base
        WallFrames.enabled = true
        var failures = 0
        func check(_ value: Bool, _ title: String) {
            if !value { failures += 1 }
            print(value ? "✓" : "✗", title)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.center()
        print("backingScale", window.backingScaleFactor)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for dark in [false, true] {
            let mode = dark ? "large" : "normal"
            let store = AppStore.demo()
            store.fontScale = dark ? 1.30 : 1
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            func capture<V: View>(_ name: String, _ view: V, _ width: CGFloat, _ height: CGFloat? = nil) {
                WallFrames.frames.removeAll()
                let host = NSHostingView(rootView: view.environmentObject(store)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    .coordinateSpace(name: "wallContent"))
                let idealHeight = host.fittingSize.height
                host.sizingOptions = []
                window.contentView = host
                window.setContentSize(NSSize(width: width, height: height ?? idealHeight))
                window.center()
                RunLoop.main.run(until: Date().addingTimeInterval(0.27))
                let path = "\(mode)-\(name).png"
                check(WallInteractionChecks.shot(window, path) > 0 && abs(host.bounds.width-width) < 1, path)
                if name == "settings" {
                    func findScroll(_ view: NSView) -> NSScrollView? {
                        if let scroll = view as? NSScrollView { return scroll }
                        return view.subviews.lazy.compactMap { findScroll($0) }.first
                    }
                    if let scroll = findScroll(host), let document = scroll.documentView {
                        let step = scroll.contentSize.height - 64
                        let last = max(0, document.bounds.height - scroll.contentSize.height)
                        check(step > 0 && last > 0, "settings scroll")
                        if step > 0 {
                            for page in 1...max(1, Int(ceil(last / step))) {
                                scroll.contentView.scroll(to: NSPoint(x: 0, y: min(last, CGFloat(page) * step)))
                                scroll.reflectScrolledClipView(scroll.contentView)
                                RunLoop.main.run(until: Date().addingTimeInterval(0.12))
                                let pagePath = "\(mode)-settings-\(page).png"
                                check(WallInteractionChecks.shot(window, pagePath) > 0, pagePath)
                            }
                        }
                    } else { check(false, "settings scroll missing") }
                }
                let f = WallFrames.frames
                func row(_ region: WallRegion, height: ClosedRange<CGFloat>, width: CGFloat) {
                    guard let r = f[region] else { check(false, "missing " + region.rawValue); return }
                    print(region.rawValue, r.size)
                    check(height.contains(r.height) && r.width <= width + 1 && r.width >= 24,
                          name + " " + region.rawValue)
                }
                switch name {
                case "notch":
                    row(.notchRow, height: (dark ? 56 : 44)...64, width: 370)
                case "settings":
                    row(.scaleValue, height: 12...26, width: 80)
                case "detail", "checklist":
                    row(.detailActions, height: 24...40, width: 472)
                    row(.detailClose, height: 24...36, width: 36)
                    if let tags = f[.detailTags], let close = f[.detailClose] {
                        check(abs(tags.midY - close.midY) <= 1, name + " tag and close centers")
                    } else { check(false, "missing top bar") }
                case "capture", "capturePinned", "captureImage":
                    if name == "capturePinned" {
                        if let pin = f[.capturePin], let close = f[.captureClose] {
                            check(pin.width >= (dark ? 64 : 50) && close.minX - pin.maxX >= 5 &&
                                  abs(pin.midY - close.midY) <= 1, "pinned label visible and aligned")
                        } else { check(false, "missing pinned label") }
                    }
                    row(.captureActions, height: 24...36, width: 486)
                    row(.captureClose, height: 24...36, width: 36)
                case "search":
                    row(.searchPanel, height: 100...432, width: 560)
                default: break
                }
            }
            let text = store.notes.first { !$0.isLocked && !$0.isChecklist }!
            let checklist = store.notes.first { $0.isChecklist }!
            let locked = store.notes.first { $0.isLocked }!
            capture("settings", SettingsSheet(onClose: {}), 600, 640)
            var long = text
            long.text = String(repeating: "跨语言布局测量 StickySide 12345678901234567890\n", count: 12)
            capture("longDetail", NoteDetailSheet(note: long, onClose: {}), 520)
            capture("detail", NoteDetailSheet(note: text, onClose: {}), 520)
            capture("checklist", NoteDetailSheet(note: checklist, onClose: {}), 520)
            capture("locked", NoteDetailSheet(note: locked, onClose: {}), 520)
            capture("desktop", PinnedNoteView(note: checklist), 280, 200)
            let tagFrame = WallFrames.frames[.desktopChoice] ?? .zero
            check(tagFrame.width >= 50 && tagFrame.minX >= 11 && tagFrame.maxX <= 65,
                  "280pt 桌面便签的双字类型和箭头有独立空间")
            let model = CaptureModel()
            model.walls = store.walls
            model.wallID = store.walls.first?.id
            model.clipboardHasImage = true
            model.hint = CaptureModel.pasteHint
            func quick(_ name: String) {
                capture(name, CaptureView(model: model, onSave: {}, onClose: {}, onPaste: {}), 566, model.image == nil ? 236 : 372)
            }
            quick("capture")
            model.pinned = true
            quick("capturePinned")
            model.pinned = false
            model.choosingWall = true
            quick("chooser")
            model.choosingWall = false
            model.image = NSApp.applicationIconImage
            quick("captureImage")
            let edge = EdgeDeckModel()
            edge.phase = .pull(text.id)
            edge.draft = text.text
            capture("edge", EdgeDeckView(store: store, model: edge), 392, 520)
            let notch = NotchModel()
            notch.notes = Array(store.edgeNotes.prefix(3))
            notch.isExpanded = true
            capture("notch", NotchContentView(model: notch), 370, 32 + NotchGeometry.notesSectionHeight(count: notch.notes.count))
            notch.detailNote = checklist
            notch.draft = checklist.text
            capture("notchDetail", NotchContentView(model: notch), 370, 400)
            let ui = WallUI()
            ui.showSearch = true
            capture("search", SearchPalette(ui: ui), 720, 480)
            store.searchText = "no-results-qa"
            capture("noResults", SearchPalette(ui: ui), 720, 480)
            ui.showSearch = false
            store.searchText = ""
            capture("filter", WallFilterPanel(), 392)
            store.timeFilter = .month
            store.statusFilter = .todo
            store.paperFilter.toggle(.mint)
            store.tagFilter = store.allTags.first
            capture("filterSelected", WallFilterPanel(), 392)
            store.timeFilter = .any
            store.statusFilter = .all
            store.paperFilter.papers = []
            store.tagFilter = nil
            capture("pins", PinnedNotesPopover(), 320)
            store.pinToDesktop(text.id)
            capture("pinned", PinnedNotesPopover(), 320)
            store.viewMode = .list
            capture("list", WallContent(ui: ui), 900, 640)
            capture("trash", TrashSheet(onClose: {}), 520, 420)
            for n in [text, checklist, locked] { store.delete(n.id) }
            capture("trashFull", TrashSheet(onClose: {}), 520, 420)
        }
        try? FileManager.default.removeItem(at: base)
        exit(failures == 0 ? 0 : 1)
    }
}
