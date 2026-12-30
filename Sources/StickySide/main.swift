import AppKit
import SwiftUI
import Carbon.HIToolbox

let args = CommandLine.arguments

// 测试模式支持把输出写进文件：用 `open -n -a StickySide.app --args --clickfliptest --out /tmp/x`
// 启动时，进程是被 LaunchServices 拉起来的（能正常拿到前台身份，和用户真实使用一致），
// 但拿不到终端 stdout。
if let i = args.firstIndex(of: "--out"), i + 1 < args.count {
    freopen(args[i + 1], "w", stdout)
    setvbuf(stdout, nil, _IOLBF, 0)
}

// 离屏渲染：把真实视图渲成 PNG
if args.contains("--snapshot") {
    MainActor.assumeIsolated { _ = Snapshot.runIfRequested() }
    exit(0)
}

// 菜单栏图标：形状、留白、卷边、勾选挖空（不弹 UI，纯位图断言）
if args.contains("--menubaricon") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "✓ \(name)" : "✗ \(name)\(detail.isEmpty ? "" : "  ← \(detail)")")
            if !ok { failures += 1 }
        }

        let image = MenuBarIcon.make()
        check("画布 18×18", image.size == NSSize(width: 18, height: 18), "\(image.size)")
        // 菜单栏里所有图标都是单色的：必须是模板图，系统按明暗自动反色
        check("是模板图（系统自动反色，单色）", image.isTemplate)
        check("带无障碍描述", image.accessibilityDescription == "随手贴")
        check("备了 1x/2x/3x 三档（外接屏不糊）", image.representations.count >= 3,
              "\(image.representations.count)")

        guard let one = MenuBarIcon.bitmap(scale: 1),
              let two = MenuBarIcon.bitmap(scale: 2),
              let three = MenuBarIcon.bitmap(scale: 3) else {
            print("✗ 栅格化失败"); exit(1)
        }
        let m1 = MenuBarIcon.measure(one, scale: 1)
        let m2 = MenuBarIcon.measure(two, scale: 2)
        let m3 = MenuBarIcon.measure(three, scale: 3)
        func pct(_ d: Double) -> String { String(format: "%.1f%%", d * 100) }
        print("  诊断 1x：覆盖 \(pct(m1.coverage)) bbox \(m1.bbox)")
        print("  诊断 2x：覆盖 \(pct(m2.coverage)) bbox \(m2.bbox)")
        print("  诊断 3x：覆盖 \(pct(m3.coverage)) bbox \(m3.bbox)")
        if args.contains("--iconmap") {
            // 点阵真值：`#` 不透明、`+` 半透、`.` 透明。
            // 行标签是**设计 y**（原点左下），所以最上面一行就是图标的上边。
            for (rep, tag) in [(one, "1x"), (two, "2x")] {
                let w = rep.pixelsWide, h = rep.pixelsHigh
                let s = CGFloat(w) / 18
                print("\n  [\(tag)] " + (0..<w).map { String($0 % 10) }.joined()
                      + "   ← x（像素列，÷\(Int(s)) 即 pt）")
                for dy in stride(from: h - 1, through: 0, by: -1) {
                    var row = ""
                    for x in 0..<w {
                        let a = rep.colorAt(x: x, y: h - 1 - dy)?.alphaComponent ?? 0
                        row += a > 0.5 ? "#" : (a > 0.1 ? "+" : ".")
                    }
                    print(String(format: "%3d  ", dy) + row)
                }
            }
        }

        // 实心版：纸面是填满的，覆盖率必然明显高于线稿；太高说明三张粘成一块、缝被吃掉
        check("1x 覆盖率在 40%~54%（实心纸面，实得 \(pct(m1.coverage))）", (0.40...0.54).contains(m1.coverage))
        check("2x 覆盖率在 42%~56%（实得 \(pct(m2.coverage))）", (0.42...0.56).contains(m2.coverage))

        // 尺寸：三张纸摊开后的包围盒（实测 16×15pt）
        check("内容宽 ≥ 15pt（实得 \(String(format: "%.1f", m2.bbox.width))）", m2.bbox.width >= 15.0)
        check("内容高 ≥ 13.5pt（实得 \(String(format: "%.1f", m2.bbox.height))）", m2.bbox.height >= 13.5)
        // 18pt 画布要留出呼吸：四周各 ≥0.75pt（实测 1.0pt）
        check("四周留白 ≥ 0.75pt（2x bbox \(m2.bbox)）",
              m2.bbox.minX >= 0.75 && m2.bbox.minY >= 0.75 &&
              m2.bbox.maxX <= 17.25 && m2.bbox.maxY <= 17.25)
        check("四角透明（实得 \(m1.opaqueCorners) 个不透明角）", m1.opaqueCorners == 0)

        func ink2(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Int {
            MenuBarIcon.ink(in: two, rect: NSRect(x: x, y: y, width: w, height: h), scale: 2)
        }
        func hole2(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Int {
            MenuBarIcon.holes(in: two, rect: NSRect(x: x, y: y, width: w, height: h), scale: 2)
        }

        // ① 关系要对：形状实心、内容镂空
        let blank = hole2(4.6, 3.4, 4.0, 1.4)         // 第四行字下面那块空白纸面
        let content = hole2(4.0, 5.8, 6.0, 6.8)       // 勾选框 + 四条线所在的整块
        print("  诊断 纸面空白区 \(blank) px（应 0） 内容区镂空 \(content) px（应 >0）")
        check("纸面是实心的（空白处 \(blank) px 透明）", blank == 0)
        check("内容是镂空的（内容区 \(content) px 透明）", content >= 20)

        let checkBox = hole2(4.5, 10.9, 1.5, 1.5)     // 勾选框内部
        print("  诊断 勾选框镂空 \(checkBox) px")
        check("勾选框内部镂空（实得 \(checkBox) px）", checkBox >= 3)

        // ② 三张纸：左右两侧都露出后纸，并且用透明缝与前纸隔开
        let leftBack = ink2(0.9, 4.5, 1.8, 9.5)
        let rightBack = ink2(15.2, 4.5, 1.8, 9.5)
        let leftSeam = hole2(2.85, 5.0, 0.35, 4.0)
        let rightSeam = hole2(14.8, 5.0, 0.35, 4.0)
        print("  诊断 左后纸 \(leftBack) 右后纸 \(rightBack) 左缝 \(leftSeam) 右缝 \(rightSeam)")
        check("左侧露出后纸（实得 \(leftBack) px）", leftBack >= 20)
        check("右侧露出后纸（实得 \(rightBack) px）", rightBack >= 20)
        check("左侧有透明缝（实得 \(leftSeam) px）", leftSeam >= 4)
        check("右侧有透明缝（实得 \(rightSeam) px）", rightSeam >= 4)

        // ③ 顶部：后两张纸的顶边高过前纸，露出"还叠着"的那一截
        let topBack = ink2(5.5, 14.8, 7.0, 0.8)
        print("  诊断 顶部露出的一截 \(topBack) px")
        check("顶部露出后纸的边（实得 \(topBack) px）", topBack >= 10)

        // 存一份实拍用的位图，方便肉眼复核（不进断言）
        let dir = URL(fileURLWithPath: "shots/menubar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (rep, tag) in [(one, "1x"), (two, "2x"), (three, "3x")] {
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: dir.appendingPathComponent("live-\(tag).png"))
            }
        }
        // 放大实拍：3x 位图按最近邻放大 8 倍，深/浅两底各一份（模板图会反色）
        let zoom = 8, cellPx = 54 * zoom
        let ZW = cellPx * 2 + 36, ZH = cellPx + 48
        let zrep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: ZW, pixelsHigh: ZH,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                    isPlanar: false, colorSpaceName: .deviceRGB,
                                    bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: zrep)
        let zc = NSGraphicsContext.current!.cgContext
        zc.interpolationQuality = .none
        for (i, dark) in [true, false].enumerated() {
            let x = CGFloat(12 + i * (cellPx + 12))
            zc.setFillColor(dark
                ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1).cgColor
                : NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1).cgColor)
            zc.fill(NSRect(x: x, y: 12, width: CGFloat(cellPx), height: CGFloat(cellPx)))
            // 白化/黑化：模板图只有 alpha，靠蒙版换色
            let tinted = MenuBarIcon.bitmap(scale: 3) { _ in MenuBarIcon.drawGlyph(scale: 3) }
            if let t = tinted, let cg = t.cgImage {
                let shade = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 54, pixelsHigh: 54,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: shade)
                let sc = NSGraphicsContext.current!.cgContext
                sc.setFillColor((dark ? NSColor.white : NSColor.black).cgColor)
                sc.fill(NSRect(x: 0, y: 0, width: 54, height: 54))
                sc.setBlendMode(.destinationIn)
                sc.draw(cg, in: NSRect(x: 0, y: 0, width: 54, height: 54))
                NSGraphicsContext.restoreGraphicsState()
                if let scg = shade.cgImage {
                    zc.draw(scg, in: NSRect(x: x, y: 12, width: CGFloat(cellPx), height: CGFloat(cellPx)))
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        if let data = zrep.representation(using: .png, properties: [:]) {
            try? data.write(to: dir.appendingPathComponent("live-zoom.png"))
        }

        print(failures == 0 ? "menubaricon 全部通过" : "menubaricon \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 诊断：三张纸的叠放几何对照（挑几何用，不进断言）
if args.contains("--mbgeom") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        struct V { var name: String; var s: CGFloat; var dx: CGFloat; var dy: CGFloat
                   var rot: CGFloat; var gap: CGFloat }
        let vs: [V] = [
            V(name: "T1 585/135/170 r9.5", s: 585, dx: 135, dy: 170, rot: 9.5, gap: 0.85),
            V(name: "T2 585/130/175 r10", s: 585, dx: 130, dy: 175, rot: 10, gap: 0.85),
            V(name: "T3 570/140/172 r10", s: 570, dx: 140, dy: 172, rot: 10, gap: 0.85),
            V(name: "T4 600/130/175 r9", s: 600, dx: 130, dy: 175, rot: 9, gap: 0.85),
            V(name: "T5 560/142/175 r10.5", s: 560, dx: 142, dy: 175, rot: 10.5, gap: 0.85),
            V(name: "T6 540/145/178 r11", s: 540, dx: 145, dy: 178, rot: 11, gap: 0.85)
        ]
        let cell = 54 * 6                     // 3x 位图放大 6 倍 = 324
        let colW = cell + 16
        let W = vs.count * colW + 16
        let H = cell + 30 + 160 + 24
        let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.setFillColor(NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).cgColor)
        ctx.fill(NSRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .none

        for (i, v) in vs.enumerated() {
            let x = CGFloat(8 + i * colW)
            let L = MenuBarIcon.card(side: v.s, rot: v.rot, x: -v.dx, y: -v.dy, cornerRatio: 0.088)
            let R = MenuBarIcon.card(side: v.s, rot: -v.rot + 1, x: v.dx, y: -v.dy + 12, cornerRatio: 0.088)
            func render(_ scale: CGFloat, px: Int) -> NSBitmapImageRep? {
                MenuBarIcon.bitmap(scale: scale, drawing: { _ in
                    MenuBarIcon.drawGlyph(left: L, right: R, front: MenuBarIcon.frontCard,
                                          gap: v.gap, contentHint: scale < 1.5 ? 1.5 : 1)
                })
            }
            // 白化（模板图只有 alpha）
            func white(_ rep: NSBitmapImageRep?) -> CGImage? {
                guard let rep, let cg = rep.cgImage else { return nil }
                let n = rep.pixelsWide
                let shade = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: shade)
                let sc = NSGraphicsContext.current!.cgContext
                sc.setFillColor(NSColor.white.cgColor)
                sc.fill(NSRect(x: 0, y: 0, width: n, height: n))
                sc.setBlendMode(.destinationIn)
                sc.draw(cg, in: NSRect(x: 0, y: 0, width: n, height: n))
                NSGraphicsContext.restoreGraphicsState()
                return shade.cgImage
            }
            let big = render(3, px: 54)
            if let m = big.map({ MenuBarIcon.measure($0, scale: 3) }) {
                print(String(format: "%-26@ cover %.1f%%  bbox x %.2f…%.2f  y %.2f…%.2f",
                             v.name as NSString, m.coverage * 100,
                             m.bbox.minX, m.bbox.maxX, m.bbox.minY, m.bbox.maxY))
            }
            ctx.setFillColor(NSColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1).cgColor)
            ctx.fill(NSRect(x: x, y: CGFloat(H) - CGFloat(cell) - 8, width: CGFloat(cell), height: CGFloat(cell)))
            if let cg = white(big) {
                ctx.draw(cg, in: NSRect(x: x, y: CGFloat(H) - CGFloat(cell) - 8,
                                        width: CGFloat(cell), height: CGFloat(cell)))
            }
            // 下面两格：36px 放大 4 倍、18px 放大 8 倍
            let rowY = CGFloat(H) - CGFloat(cell) - 8 - 150
            for (k, (scale, zoom)) in [(CGFloat(2), 4), (1, 8)].enumerated() {
                let px = 36 * zoom / 2
                let gx = x + CGFloat(k) * (CGFloat(px) + 8)
                ctx.setFillColor(NSColor(srgbRed: 0.19, green: 0.19, blue: 0.20, alpha: 1).cgColor)
                ctx.fill(NSRect(x: gx, y: rowY, width: CGFloat(px), height: CGFloat(px)))
                if let cg = white(render(scale, px: 0)) {
                    ctx.draw(cg, in: NSRect(x: gx, y: rowY, width: CGFloat(px), height: CGFloat(px)))
                }
            }
            (v.name as NSString).draw(at: NSPoint(x: x, y: CGFloat(H) - CGFloat(cell) - 26),
                                      withAttributes: [.font: NSFont.systemFont(ofSize: 10),
                                                       .foregroundColor: NSColor(white: 0.62, alpha: 1)])
        }
        NSGraphicsContext.restoreGraphicsState()
        try? out.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: "/tmp/mbgeom.png"))
        print("wrote /tmp/mbgeom.png \(W)x\(H)")
        exit(0)
    }
}

// 菜单栏右键菜单：条目、顺序、快捷键、target 是否都绑上了。
// 「加了菜单项但 target 为 nil / 忘了设 action」是这类菜单最常见的静默失败：
// 菜单看着正常，点下去什么都没发生。
if args.contains("--menutest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "✓ \(name)" : "✗ \(name)\(detail.isEmpty ? "" : "  ← \(detail)")")
            if !ok { failures += 1 }
        }

        let delegate = AppDelegate()
        let menu = AppDelegate.makeStatusMenu(target: delegate)

        let titles = menu.items.compactMap { $0.isSeparatorItem ? nil : $0.title }
        check("条目顺序：新建便签 / 打开随手贴 / 检查更新… / 设置… / 退出",
              titles == ["新建便签", "打开随手贴", "检查更新…", "设置…", "退出"], "\(titles)")

        let seps = menu.items.enumerated().filter { $0.element.isSeparatorItem }.map(\.offset)
        check("两条分隔线，分别在检查更新之后与设置之后（实得 \(seps)）", seps == [3, 5])

        let actionable = menu.items.filter { !$0.isSeparatorItem }
        check("每项都绑了 target（点下去不会静默失败）",
              actionable.allSatisfy { $0.target != nil },
              actionable.filter { $0.target == nil }.map(\.title).joined(separator: ","))
        check("每项都有 action", actionable.allSatisfy { $0.action != nil })
        check("每项都是 enabled", actionable.allSatisfy(\.isEnabled))

        guard let settings = actionable.first(where: { $0.title == "设置…" }) else {
            print("✗ 找不到「设置…」"); exit(1)
        }
        check("设置项快捷键是 ⌘,（macOS 惯例）", settings.keyEquivalent == ",")
        check("设置项 action 指向 openPreferences",
              settings.action == #selector(AppDelegate.openPreferences))

        // plan-052 Task 4：只断言接线，不真的调检查（会弹 Sparkle 界面/联网）。
        guard let update = actionable.first(where: { $0.title == "检查更新…" }) else {
            print("✗ 找不到「检查更新…」"); exit(1)
        }
        check("检查更新项 action 指向 checkForUpdates",
              update.action == #selector(AppDelegate.checkForUpdates))

        guard let quit = actionable.first(where: { $0.title == "退出" }) else {
            print("✗ 找不到「退出」"); exit(1)
        }
        check("退出项快捷键是 ⌘Q", quit.keyEquivalent == "q")

        // 点「设置…」会发生什么：把「待弹设置」的旗子立起来，供 WallView 消费
        AppContext.shared.pendingOpenSettings = false
        delegate.openPreferences()
        check("点「设置…」会立起待弹设置的旗子", AppContext.shared.pendingOpenSettings)
        AppContext.shared.pendingOpenSettings = false

        print(failures == 0 ? "menutest 全部通过" : "menutest \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 把菜单真正弹到屏幕上再截一张：条目顺序、⌘, 有没有显示出来，只有看图才靠谱。
// 不点菜单栏图标（那要辅助功能授权），直接 `popUp` 一份同样内容的菜单。
if args.contains("--menupreview") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        let delegate = AppDelegate()
        let menu = AppDelegate.makeStatusMenu(target: delegate)
        let i = args.firstIndex(of: "--out")
        let path = (i != nil && i! + 1 < args.count) ? args[i! + 1] : "/tmp/statusmenu.png"

        let shot = Timer(timeInterval: 1.1, repeats: false) { _ in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-x", path]
            try? proc.run()
            proc.waitUntilExit()
            menu.cancelTracking()
        }
        RunLoop.main.add(shot, forMode: .common)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            menu.popUp(positioning: nil, at: NSPoint(x: 980, y: 700), in: nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            print("wrote \(path)")
            exit(0)
        }
        NSApp.run()
    }
}

// 自检：快捷键注册 / 冲突 / 回滚（不弹任何 UI）
if args.contains("--hotkeys") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }

        let center = HotKeyCenter.shared
        center.install()

        // 基准配置用冷门组合，避免本机真实安装的工具干扰断言
        func combo(_ keyCode: Int, _ mods: UInt32) -> HotkeyCombo {
            HotkeyCombo(keyCode: UInt32(keyCode), carbonModifiers: mods)
        }
        let cold = UInt32(cmdKey | optionKey | controlKey)
        let base = HotkeyConfig(newNote: combo(kVK_F14, cold), openWall: combo(kVK_F15, cold))
        check("基准配置注册成功", center.apply(base) == nil)
        check("两位都处于注册状态", center.isActive(base.newNote) && center.isActive(base.openWall))

        // 冲突回滚：先占住一个组合，再整组换成它——必须失败，且失败后原配置原样生效
        let victim = combo(kVK_F13, cold)
        var probe = base
        probe.openWall = victim
        if let held = center.hold(victim) {
            check("被占用的组合注册失败并指明是哪一位", center.apply(probe) == .openWall)
            check("失败后整组回滚：原来的两位仍然生效",
                  center.isActive(base.newNote) && center.isActive(base.openWall))
            check("失败后整组回滚：被占用的组合没有被注册", !center.isActive(victim))
            center.release(held)
        } else {
            check("占住测试组合（前置）", false)
        }
        check("占用释放后同一配置可以换上", center.apply(probe) == nil)
        check("换上后新组合生效", center.isActive(victim) && center.isActive(base.newNote))

        // 默认组合的现状（只报告，不判失败：被 Raycast 之类占用是正常环境差异）
        for (slot, combo2) in [(HotkeySlot.newNote, HotkeyConfig.standard.newNote),
                               (HotkeySlot.openWall, HotkeyConfig.standard.openWall)] {
            let free = center.isAvailable(combo2)
            print("\(slot.rawValue) \(combo2.display): \(free ? "可用" : "被占用")")
        }

        // 录键控件最易错的一环：NSEvent 的修饰键 → Carbon 掩码
        if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                     modifierFlags: [.command, .shift],
                                     timestamp: 0, windowNumber: 0, context: nil,
                                     characters: "K", charactersIgnoringModifiers: "k",
                                     isARepeat: false, keyCode: UInt16(kVK_ANSI_K)) {
            let combo = HotkeyCombo(event: ev)
            check("按键事件转组合键（⌘⇧K）", combo.display == "⇧ ⌘ K")
            check("事件里的组合能通过校验", HotkeyRules.problem(combo) == nil)
        } else {
            check("按键事件转组合键（⌘⇧K）", false)
        }
        if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                     modifierFlags: [],
                                     timestamp: 0, windowNumber: 0, context: nil,
                                     characters: "k", charactersIgnoringModifiers: "k",
                                     isARepeat: false, keyCode: UInt16(kVK_ANSI_K)) {
            check("裸字母事件会被规则拦住", HotkeyRules.problem(HotkeyCombo(event: ev)) != nil)
        } else {
            check("裸字母事件会被规则拦住", false)
        }

        print(failures == 0 ? "全部通过" : "\(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 设计对照：点击态「等比放大」的候选尺寸（只出图，不装面板）
if args.contains("--notchratio") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        guard let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }),
              let g = NotchMetrics.geometry(for: s) else {
            print("· 当前屏幕没有刘海，跳过")
            exit(0)
        }
        let png = args.first(where: { $0.hasSuffix(".png") }) ?? "/tmp/notch-ratio.png"
        print(NotchRatioPreview.render(geometry: g, screenWidth: s.frame.width, to: png)
              ? "候选图    \(png)" : "✗ 渲染失败")
        exit(0)
    }
}

// 自检：刘海入口几何（两个入口必须完全落在物理刘海之外）
if args.contains("--notchtest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        guard let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) else {
            print("· 当前屏幕没有刘海，跳过检查")
            exit(0)
        }
        guard let g = NotchMetrics.geometry(for: s) else {
            print("✗ 无法读取刘海几何")
            exit(1)
        }

        let rects = g.buttonRects(panelWidth: g.expandedWidth)
        let leftClear = g.leftX - rects.left.maxX
        let rightClear = rects.right.minX - g.rightX

        print("屏幕      \(Int(s.frame.width)) × \(Int(s.frame.height))")
        print("物理刘海  x \(Int(g.leftX)) … \(Int(g.rightX))   宽 \(Int(g.width))  高 \(Int(g.height))")
        print("面板宽度  收起 \(Int(g.collapsedWidth)) / 展开 \(Int(g.expandedWidth))")
        print("左入口    x \(Int(rects.left.minX)) … \(Int(rects.left.maxX))   距刘海 \(Int(leftClear))")
        print("右入口    x \(Int(rects.right.minX)) … \(Int(rects.right.maxX))   距刘海 \(Int(rightClear))")

        // 净距小于 8pt 在视觉上就等于贴着刘海，判失败
        let clearOK = leftClear >= 8 && rightClear >= 8
        print(clearOK ? "✓ 两个入口都完全避开物理刘海" : "✗ 入口会被物理刘海遮挡")

        // 收起态：必须与刘海同宽，且一个像素都不画
        let collapsedX0 = g.centerX - g.collapsedWidth / 2
        let sameWidth = abs(g.collapsedWidth - g.width) < 0.5
        print("收起面板  x \(Int(collapsedX0)) … \(Int(collapsedX0 + g.collapsedWidth))   与刘海同宽 \(sameWidth ? "是" : "否")")

        let collapsedModel = NotchModel()
        collapsedModel.notchWidth = g.width
        collapsedModel.isExpanded = false
        let cr = ImageRenderer(content: NotchContentView(model: collapsedModel)
            .frame(width: g.collapsedWidth, height: g.height))
        cr.scale = 2
        let painted = cr.cgImage.map(NotchPixel.countVisible) ?? 0
        let blankOK = painted == 0
        print(blankOK ? "✓ 收起态零像素（不会在刘海周围留黑）"
                      : "✗ 收起态画了 \(painted) 个像素，会压在菜单栏上")

        let ok = clearOK && sameWidth && blankOK

        // 对照图：收起 / 展开 两种状态叠在模拟菜单栏上
        let png = args.first(where: { $0.hasSuffix(".png") }) ?? "/tmp/notch-preview.png"

        @MainActor
        func renderPanel(expanded: Bool, width: CGFloat) -> CGImage? {            let m = NotchModel()
            m.notchWidth = g.width
            m.isExpanded = expanded
            let r = ImageRenderer(content: NotchContentView(model: m)
                .frame(width: width, height: g.height))
            r.scale = 2
            return r.cgImage
        }
        let collapsedCG = renderPanel(expanded: false, width: g.collapsedWidth)
        let expandedCG = renderPanel(expanded: true, width: g.expandedWidth)

        func notchPath(width: CGFloat, height: CGFloat, radius: CGFloat) -> NSBezierPath {
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 0, y: height))
            p.line(to: NSPoint(x: 0, y: radius))
            p.appendArc(withCenter: NSPoint(x: radius, y: radius),
                        radius: radius, startAngle: 180, endAngle: 270)
            p.line(to: NSPoint(x: width - radius, y: 0))
            // 从当前点 (width-radius, 0) 起弧：270° → 360°，逆时针走到 (width, radius)
            p.appendArc(withCenter: NSPoint(x: width - radius, y: radius),
                        radius: radius, startAngle: 270, endAngle: 360)
            p.line(to: NSPoint(x: width, y: height))
            p.close()
            return p
        }

        let W = g.expandedWidth + 90
        let rowH: CGFloat = 86
        let H = 22 + rowH * 2 + 16
        let canvas = NSImage(size: NSSize(width: W, height: H))
        canvas.lockFocus()
        NSColor(srgbRed: 0.98, green: 0.975, blue: 0.965, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: W, height: H).fill()

        func drawRow(_ index: Int, title: String, cg: CGImage?, panelW: CGFloat) {
            let stripY = H - 22 - CGFloat(index + 1) * rowH + rowH - 32
            let strip = NSRect(x: 18, y: stripY, width: W - 36, height: 32)

            // 菜单元栏：模拟浅色半透明
            let grad = NSGradient(colors: [
                NSColor(srgbRed: 0.945, green: 0.925, blue: 0.898, alpha: 1),
                NSColor(srgbRed: 0.902, green: 0.876, blue: 0.846, alpha: 1)
            ])!
            grad.draw(in: strip, angle: -90)

            // 物理刘海（硬件）：黑色 + 下圆角
            let nx = strip.midX - g.width / 2
            let path = notchPath(width: g.width, height: 32, radius: 9)
            let tf = AffineTransform(translationByX: nx, byY: strip.minY)
            path.transform(using: tf)
            NSColor.black.setFill()
            path.fill()

            // 面板渲染（收起态是真的什么都没有）
            if let cg {
                NSGraphicsContext.current?.imageInterpolation = .high
                NSImage(cgImage: cg, size: NSSize(width: panelW, height: 32))
                    .draw(in: NSRect(x: strip.midX - panelW / 2, y: strip.minY,
                                     width: panelW, height: 32))
            }

            let t = title as NSString
            t.draw(at: NSPoint(x: 18, y: stripY - 26), withAttributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: NSColor(srgbRed: 0.30, green: 0.29, blue: 0.28, alpha: 1)])
        }

        drawRow(0, title: "收起（默认）：面板与刘海同宽、不画任何像素 —— 刘海保持原生圆角", cg: collapsedCG, panelW: g.collapsedWidth)
        drawRow(1, title: "展开（鼠标悬停）：向两侧长出黑色两翼，入口贴在刘海两侧外 12pt", cg: expandedCG, panelW: g.expandedWidth)

        canvas.unlockFocus()
        if let tiff = canvas.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: png))
            print("对照图    \(png)")
        }
        exit(ok ? 0 : 1)
    }
}

// 调试：把捕获面板显示几秒，供外部截屏取证（不落任何数据）
// 调试：把捕获面板显示 5 秒，供外部截屏取证（不落任何数据）
if args.contains("--wallclicktest") || args.contains("--captureclicktest") {
    MainActor.assumeIsolated { WallInteractionChecks.run(capture: args.contains("--captureclicktest")) }
}

if args.contains("--wallchoicetest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let store = AppStore.demo()
        let capture = CaptureController.shared
        capture.attach(store: store)
        capture.model.text = "临时草稿"
        capture.model.temporary = true
        capture.show()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let panel = NSApp.windows.compactMap({ $0 as? CapturePanel }).first,
              panel.isVisible, panel.collectionBehavior.contains(.fullScreenAuxiliary),
              let original = capture.model.wallID else { exit(1) }
        func press(_ code: UInt16) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                        timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                        characters: "", charactersIgnoringModifiers: "",
                                        isARepeat: false, keyCode: code)!
            panel.keyDown(with: event)
        }
        capture.model.choosingWall = true
        press(125)
        guard let next = capture.model.highlightedWall, next != original else { exit(1) }
        press(53)
        guard panel.isVisible, capture.model.wallID == original, !capture.model.choosingWall else { exit(1) }
        capture.model.choosingWall = true
        press(125)
        press(36)
        guard capture.model.wallID == next, !capture.model.choosingWall else { exit(1) }
        capture.save()
        guard let saved = store.notes.last, saved.text == "临时草稿", saved.wallID == next,
              saved.expiresAt != nil else { exit(1) }
        capture.hide()
        print("✓ 快捷添加面板选墙、取消、确认、倒计时保存")
        exit(0)
    }
}

if args.contains("--capturetest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        ScrollChrome.startWatching()
        // 必须持有强引用：CaptureController 里是 weak
        let probeStore = AppStore(inMemory: true)
        CaptureController.shared.attach(store: probeStore)
        CaptureController.shared.show()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        // 量「光标 vs 占位文字」的垂直偏差：必须用真实面板（离屏渲染没有插入点）
        if let w = NSApp.windows.first(where: { $0.isVisible && $0.level == .floating }) {
            print("panel isKey=\(w.isKeyWindow) firstResponder=\(type(of: w.firstResponder ?? NSView()))")
            try? FileManager.default.createDirectory(
                at: URL(fileURLWithPath: "shots", isDirectory: true), withIntermediateDirectories: true)
            let sp = Process()
            sp.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            sp.arguments = ["-x", "-l", "\(w.windowNumber)", "shots/capture-cursor.png"]
            try? sp.run()
            sp.waitUntilExit()
        }
        RunLoop.main.run(until: Date().addingTimeInterval(3.0))
        for w in NSApp.windows where w.isVisible {
            print("panel \(Int(w.frame.width))×\(Int(w.frame.height)) at (\(Int(w.frame.minX)), \(Int(w.frame.minY)))")
            var total = 0, notOverlay = 0
            func scan(_ v: NSView?) {
                guard let v else { return }
                if let sv = v as? NSScrollView {
                    total += 1
                    if sv.scrollerStyle != .overlay { notOverlay += 1 }
                }
                for sub in v.subviews { scan(sub) }
            }
            scan(w.contentView)
            print(notOverlay == 0 ? "✓ 滚动条全部 overlay（\(total) 个 NSScrollView）"
                                  : "✗ 有 \(notOverlay)/\(total) 个滚动条仍是常驻样式")
        }
        exit(0)
    }
}

if args.contains("--edgevisibilitytest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        let store = AppStore(inMemory: true)
        store.edgeEnabled = false
        let wall = Wall(name: "边缘条测试", isDefault: true)
        let note = Note(wallID: wall.id, text: "边缘条开关测试")
        store.loadDemo(notes: [note], walls: [wall])
        let controller = EdgeDeckController.shared
        controller.attach(store: store)

        var failures = 0
        func check(_ name: String, _ predicate: () -> Bool) {
            let deadline = Date().addingTimeInterval(0.5)
            while !predicate() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            let passed = predicate()
            print(passed ? "✓ \(name)" : "✗ \(name)")
            if !passed { failures += 1 }
        }
        func visiblePanel() -> EdgePanel? {
            NSApp.windows.compactMap { $0 as? EdgePanel }.first { $0.isVisible }
        }

        check("启动时已关闭的边缘条保持隐藏") { visiblePanel() == nil }
        store.edgeEnabled = true
        check("开启边缘条时显示细条") { visiblePanel() != nil }
        store.edgeEnabled = false
        check("关闭边缘条时隐藏面板") { visiblePanel() == nil }
        store.edgeEnabled = true
        check("再次开启时恢复细条") { visiblePanel() != nil }
        if visiblePanel() != nil {
            controller.hoverChanged(true)
            check("恢复后的边缘条可以展开") {
                (visiblePanel()?.frame.width ?? 0) > EdgeDeckGeom.restWidth + EdgeDeckGeom.overshoot
            }
        }

        if let other = store.add(text: "另外一张便签", paper: .blue, tag: "", wallID: wall.id) {
            controller.pull(note.id)
            check("可以抽出便签") { controller.model.phase.pulledID == note.id }
            store.delete(note.id)
            check("抽出的便签被删除时收起，其他便签仍可访问") {
                controller.model.phase == .rest && visiblePanel() != nil
            }
            store.delete(other.id)
        } else {
            check("创建第二张测试便签") { false }
        }
        check("最后一张可显示便签被删除时隐藏边缘条") { visiblePanel() == nil }
        _ = store.add(text: "新便签", paper: .yellow, tag: "", wallID: wall.id)
        check("新增可显示便签时恢复边缘条") { visiblePanel() != nil }
        store.edgeEnabled = false
        store.edgeEnabled = true
        store.edgeEnabled = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("快速切换后以最终关闭状态为准") { visiblePanel() == nil }
        exit(failures == 0 ? 0 : 1)
    }
}

// 边缘条：把三态跑起来做几何断言 + 供外部截屏取证（不注入任何系统事件）
if args.contains("--edgetest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        // 必须与真实 App 一致用 .regular：.accessory 下窗口 isVisible 为 true
        // 但 WindowServer 并不一定真正上屏，截屏与窗口列表都拿不到，断言会变成假阳性
        NSApp.setActivationPolicy(.regular)

        let es = AppStore.demo()
        EdgeDeckController.shared.attach(store: es)
        let ctl = EdgeDeckController.shared

        func windowFrame() -> CGRect? {
            NSApp.windows.first { $0.isVisible && $0.level == .floating }?.frame
        }
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
        }
        let vf = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        // 截图取证：自己调 screencapture，时机完全可控（外部 sleep 掐不准）
        let shotDir = URL(fileURLWithPath: "shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: shotDir, withIntermediateDirectories: true)
        func shot(_ name: String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", shotDir.appendingPathComponent("edge-\(name).png").path]
            try? p.run()
            p.waitUntilExit()
        }

        // ① 细条
        ctl.model.phase = .rest
        ctl.reposition(animated: false)
        // 窗口刚上屏时 WindowServer 可能还没把 frame 同步回来：固定等 0.4s 在
        // 连续跑多组测试时会偶发读到旧 frame（假阳性），改成轮询等它稳定。
        var restFrame: CGRect?
        for _ in 0..<12 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            if let f = windowFrame(),
               abs(f.width - (EdgeDeckGeom.restWidth + EdgeDeckGeom.overshoot)) < 0.5 {
                restFrame = f
                break
            }
        }
        if let f = restFrame ?? windowFrame() {
            check("细条宽度 = 12pt + 屏幕外 overshoot",
                  abs(f.width - (EdgeDeckGeom.restWidth + EdgeDeckGeom.overshoot)) < 0.5)
            check("细条右缘越过屏幕边缘 overshoot",
                  abs(f.maxX - (vf.maxX + EdgeDeckGeom.overshoot)) < 0.5)
        } else {
            check("细条面板存在", false)
        }
        shot("rest")

        // ② 扇开（底部带两颗常驻圆钮）
        ctl.model.phase = .fan
        ctl.reposition(animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        if let f = windowFrame() {
            let pad = EdgeDeckGeom.bleed(for: .fan)
            let n = EdgeDeckGeom.stackCapacity(visibleHeight: vf.height, requested: es.edgeNotes.count)
            let expectH = EdgeDeckGeom.stackHeight(count: min(n, es.edgeNotes.count))
                + EdgeDeckGeom.actionBlockHeight + pad * 2
            check("扇开高度 = 签叠 + 按钮区 + 上下衬边",
                  abs(f.height - expectH) < 1)
            check("扇开宽度 = 签宽 + 内侧衬边 + overshoot",
                  abs(f.width - (EdgeDeckGeom.tabWidth + pad + EdgeDeckGeom.overshoot)) < 0.5)
            check("扇开时纸签仍贴屏幕边缘（衬边只在屏幕内侧）",
                  abs(EdgeDeckGeom.contentEdge(side: es.edgeSide, frame: f, bleed: pad) - vf.maxX) < 0.5)
        } else {
            check("扇开面板存在", false)
        }
        shot("fan")

        // ③ 抽出：面板 + 仍在的签列 + 两颗圆钮。停 3s 供人工核对
        if let n = es.edgeNotes.first {
            ctl.pull(n.id)
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            if let f = windowFrame() {
                let pad = EdgeDeckGeom.bleed(for: .pull(n.id))
                check("抽出宽度 = 面板 + 签列 + 内侧衬边 + overshoot",
                      abs(f.width - (EdgeDeckGeom.noteWidth + EdgeDeckGeom.tabWidth
                                     + pad + EdgeDeckGeom.overshoot)) < 0.5)
                check("抽出时纸签仍贴屏幕边缘（零缝隙）",
                      abs(EdgeDeckGeom.contentEdge(side: es.edgeSide, frame: f, bleed: pad) - vf.maxX) < 0.5)
                check("抽出高度装得下面板与签列",
                      f.height >= EdgeDeckGeom.noteHeight(text: ctl.model.draft) - 1)
                check("衬边 ≥ 阴影实际扩散（2×半径 + 偏移）",
                      pad >= EdgeDeckGeom.noteShadowBleed)
            } else {
                check("抽出面板存在", false)
            }
            print("pull \(Int(windowFrame()?.width ?? 0))×\(Int(windowFrame()?.height ?? 0))")
            shot("pull")

            // 抽出面板的编辑器同样要过输入法这一关：它每次 onEdit 都会写回 store，
            // 是比主界面更容易触发 SwiftUI 重算的地方
            let edgeWin = NSApp.windows.first { $0.isVisible && $0.level == .floating }
            if let tv = findView(NSTextView.self, in: edgeWin?.contentView) {
                // 抽出的是已有便签，框里本来就有正文；组合串会追加在光标处
                let original = tv.string
                tv.setMarkedText("ni'hao", selectedRange: NSRange(location: 6, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
                RunLoop.main.run(until: Date().addingTimeInterval(0.35))
                check("抽出面板组合输入：拼音没被删",
                      tv.hasMarkedText() && tv.string == original + "ni'hao")
                es.update(n)     // 模拟 onEdit 写回 store 引起的整树重算
                RunLoop.main.run(until: Date().addingTimeInterval(0.35))
                check("抽出面板写回 store 后拼音仍在",
                      tv.hasMarkedText() && tv.string == original + "ni'hao")
                tv.string = n.text
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            } else {
                check("抽出面板找到编辑器", false)
            }

            // 用户报的现象：抽第 3 张、随手按回车，它会跳到第 1 位、面板跟着上移。
            // 这里直接模拟「写回刷新 updatedAt」，窗口 frame 必须一动不动。
            if es.edgeNotes.count >= 3 {
                ctl.collapse()
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let third = es.edgeNotes[2]
                ctl.pull(third.id)
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                let before = windowFrame()
                es.update(third)          // 只刷新 updatedAt，正文不变
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                let after = windowFrame()
                check("编辑写回后面板不跳位（顺序已冻结）",
                      before != nil && after != nil && abs(before!.minY - after!.minY) < 0.5
                      && abs(before!.height - after!.height) < 0.5)
                check("被编辑的那张仍在原序号",
                      ctl.model.ordered(es.edgeNotes).firstIndex(where: { $0.id == third.id }) == 2)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(3.0))
        }
        ctl.collapse()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        check("收起后回到细条宽度",
              abs((windowFrame()?.width ?? 0) - (EdgeDeckGeom.restWidth + EdgeDeckGeom.overshoot)) < 0.5)
        exit(0)
    }
}

// 设置页：真实窗口里跑一遍再截图。
// 离屏渲染只能给 Toggle 画替身、把 Menu 降级成静态胶囊，只有真窗口才能看出
// 系统控件有没有在自己的 label 外面多塞一圈 padding。
if args.contains("--settingstest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        let store = AppStore.demo()
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: SettingsSheet.windowWidth, height: 640),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        win.title = "设置"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        if args.contains("dark") { win.appearance = NSAppearance(named: .darkAqua) }
        win.contentView = NSHostingView(
            rootView: SettingsSheet(onClose: {}).environmentObject(store))
        win.center()
        // 命令行二进制没有正常的 App 激活流程：不显式 activate + 抬层级，
        // 窗口会老老实实待在别人后面，截出来的就是误报
        win.level = .floating
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(1.8))

        let f = win.frame
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: "shots", isDirectory: true), withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // 按窗口 ID 截，不用 -R 区域：窗口可能落在扩展屏上，屏幕坐标一算就偏
        p.arguments = ["-x", "-l", "\(win.windowNumber)", "shots/settings-real.png"]
        try? p.run()
        p.waitUntilExit()
        print("settings window \(Int(f.width))×\(Int(f.height)) id \(win.windowNumber)")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        exit(0)
    }
}

// MARK: - 桌面钉住 Spike（Task 0）
//
// 验证 kCGDesktopWindowLevel + 1 的窗口能不能成为 key 窗口、接受文字输入。
// 探针而已，不是生产代码：生产编辑器仍是 PlainTextEditor（DEV-STANDARD §4），
// 这里只用 SwiftUI TextEditor 作 key-focus 探针（不涉及中文输入）。
// 只在真机上跑 `--desktoptest-spike` 时执行；结论写进设计文档 §7。
// 本机（Linux VM）无 Swift 工具链、无 macOS，编译未验证——以 Mac 上构建为准。

/// NSPanel 子类：只有 NSPanel 能 override canBecomeKey（plain NSWindow 不行）。
/// 样式照 CapturePanel：.borderless + .nonactivatingPanel。
final class DesktopSpikePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // 无边框窗口开系统阴影会画方形阴影压在圆角外面（同 CapturePanel 的理由）。
        hasShadow = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 探针视图：@State 持有文本，不用 .constant——只有可变 binding 才能观测到
/// 合成按键是否真的落进编辑器（constant binding 下打字无任何可见变化，断言不可证伪）。
struct DesktopSpikeView: View {
    @State private var text = "spike"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("desktop+1 spike — 在此打字")
                .font(.system(size: 12, weight: .semibold))
            TextEditor(text: $text)
                .frame(height: 96)
                .border(Color.gray.opacity(0.4))
        }
        .padding(12)
        .frame(width: 420, height: 160, alignment: .topLeading)
        .background(Color.yellow)
    }
}

if args.contains("--desktoptest-spike") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        let desktopLevel = CGWindowLevelForKey(.desktopWindow)
        let panel = DesktopSpikePanel()
        panel.level = NSWindow.Level(rawValue: Int(desktopLevel + 1))
        panel.contentView = NSHostingView(rootView: DesktopSpikeView())
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        let isKey = panel.isKeyWindow
        print("spike desktop level=\(desktopLevel) panel level=\(panel.level.rawValue) isKeyWindow=\(isKey)")

        // 合成按键是否落进编辑器：先把 TextEditor 的 NSTextView 设为 firstResponder，
        // 再发一个真实的 keyDown 事件（字符 "x"），看文本是否从 "spike" 变成 "spikex"。
        // 事件经 NSApp.sendEvent 路由：只有 key 窗口的 firstResponder 才会收到它，
        // 所以文本变了 = 窗口真能成为 key 并接受输入。
        var typed = false
        if let tv = findView(NSTextView.self, in: panel.contentView) {
            let madeFirst = panel.makeFirstResponder(tv)
            // 光标显式移到文末：合成 "x" 只有插在 "spike" 末尾才会得到 "spikex"；
            // 不设 selection 时 caret 可能在 location 0，合成键会打出 "xspike"，
            // 让 typed 误判 false（窗口实际已成 key 且接受了输入）。
            tv.selectedRange = NSRange(location: tv.string.count, length: 0)
            print("spike firstResponder=\(type(of: panel.firstResponder ?? NSView())) makeFirstResponder=\(madeFirst)")
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: panel.windowNumber, context: nil,
                                            characters: "x", charactersIgnoringModifiers: "x",
                                            isARepeat: false, keyCode: 7) {
                NSApp.sendEvent(event)
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                typed = tv.string == "spikex"
                print("spike text after synthetic key: \"\(tv.string)\" typed=\(typed)")
            } else {
                print("spike synthetic event construction failed")
            }
        } else {
            print("spike NSTextView not found")
        }

        let keyOK = isKey && typed
        print("spike desktop+1 key=\(keyOK)")

        // 截图取证：供运行者肉眼核对 (b) 桌面可见性（窗口在壁纸上是否看得见）。
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: "shots", isDirectory: true), withIntermediateDirectories: true)
        let sp = Process()
        sp.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        sp.arguments = ["-x", "-l", "\(panel.windowNumber)", "shots/desktop-spike.png"]
        try? sp.run()
        sp.waitUntilExit()

        // 停住等人工观察 (b)(c)：窗口是否被普通窗口盖住、Mission Control / 切 Space /
        // 显示桌面时的行为。看完按 ⌃C 退出，或等 120s 后自动退出。
        print("spike observing for 120s: check coverage by a normal window, Mission Control, other Space, Show Desktop — then Ctrl-C or wait")
        RunLoop.main.run(until: Date().addingTimeInterval(120))
        exit(keyOK ? 0 : 1)
    }
}

// MARK: - 桌面钉住自测（Task 1 起）
//
// --desktoptest：钉住状态、存档往返、锁/删自动取下。Tasks 2–6 往同一分支追加断言，
// 只加不改写。Linux VM 无 Swift 工具链、无 macOS，编译未验证——以 Mac 构建/CI 为准。
if args.contains("--desktoptest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }

        // (a) demo 店的便签能钉住；落盘店 saveNow() 后重读，钉住还在。
        let demo = AppStore.demo()
        // 锁定 fixture 不依赖 demo() 自带的锁：CI 上没有生物识别时真实
        // BiometricGate 的 kind 是 .none，demo() 里的 lock 会静默失败，
        // (c) 拿不到锁定的便签。TestAuthenticator 的 kind 固定是 .touchID，
        // lock 的 available 门恒过，fixture 一定能锁上。
        demo.authenticator = TestAuthenticator(allow: true)
        guard let demoNote = demo.notes.first(where: { $0.hasContent && !$0.isLocked }) else {
            check("demo 里有可钉的便签", false)
            exit(1)
        }
        check("可钉的便签 canDesktopPin == true", demo.canDesktopPin(demoNote))
        demo.pinToDesktop(demoNote.id)
        check("pinToDesktop 后 isDesktopPinned == true", demo.isDesktopPinned(demoNote.id))
        check("钉住后 desktopPins 里只有这一张", demo.desktopPins.count == 1)
        check("默认 frame 是 360×280 @ (120,120)",
              demo.desktopPins.first?.frame == [120, 120, 360, 280])

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("stickyside-desktoptest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Paths.overrideRoot = root
        func cleanup() {
            // 先放空 0.5s：防抖保存（350ms）可能还挂着——必须在 overrideRoot
            // 仍指着临时目录时让它落完盘，否则它会在 restore 之后写到真实存档。
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            Paths.overrideRoot = nil
            try? FileManager.default.removeItem(at: root)
        }
        let store = AppStore()
        guard let note = store.add(text: "钉住测试", paper: .yellow, tag: "测试") else {
            check("落盘店能新建便签", false)
            cleanup()
            exit(1)
        }
        store.pinToDesktop(note.id)
        store.saveNow()
        let reloaded = AppStore()
        check("saveNow() 后重读，钉住还在", reloaded.isDesktopPinned(note.id))
        check("重读的 frame 还是默认 360×280",
              reloaded.desktopPins.first(where: { $0.noteID == note.id })?.frame == [120, 120, 360, 280])

        // 钉住后再改置顶 / frame / 取下
        reloaded.setDesktopAlwaysOnTop(note.id, true)
        check("setDesktopAlwaysOnTop(true) 生效",
              reloaded.desktopPins.first(where: { $0.noteID == note.id })?.alwaysOnTop == true)
        reloaded.updateDesktopFrame(note.id, CGRect(x: 10, y: 20, width: 100, height: 50), displayID: nil)
        check("updateDesktopFrame 把宽高夹到最小 280×200",
              reloaded.desktopPins.first(where: { $0.noteID == note.id })?.frame == [10, 20, 280, 200])
        reloaded.unpinFromDesktop(note.id)
        check("unpinFromDesktop 后不再钉住", !reloaded.isDesktopPinned(note.id))
        check("取下后 desktopPins 为空", reloaded.desktopPins.isEmpty)
        // 取下最后一张后落盘的存档里不应再有 desktopPins 这个 key
        //（saveNow() 里空数组记 nil，合成编码会省掉 nil 字段）。
        let diskAfterUnpin = (try? String(contentsOf: Paths.storeFile, encoding: .utf8)) ?? ""
        check("取下后落盘的存档里没有 desktopPins 字段", !diskAfterUnpin.contains("desktopPins"))
        cleanup()

        // (b) 没有 desktopPins 字段的老存档仍能解码
        let legacyJSON = """
        {"version":2,"notes":[],"walls":[],"sortMode":"newest","contentFilter":"all",\
        "didSeed":true,"lockEnabled":false,"checkCountVisible":true}
        """.data(using: .utf8)!
        let legacy = try? JSONDecoder.archive.decode(Archive.self, from: legacyJSON)
        check("没有 desktopPins 字段的老存档能解码", legacy != nil)
        check("老存档的 desktopPins 是 nil", legacy?.desktopPins == nil)
        // 带 desktopPins 的存档往返
        var pinArchive = Archive()
        pinArchive.desktopPins = [DesktopPin(noteID: demoNote.id, frame: [120, 120, 360, 280],
                                             displayID: nil, alwaysOnTop: false, pinnedAt: Date())]
        if let data = try? JSONEncoder.archive.encode(pinArchive),
           let back = try? JSONDecoder.archive.decode(Archive.self, from: data) {
            check("desktopPins 写进存档能读回",
                  back.desktopPins?.first?.noteID == demoNote.id
                    && back.desktopPins?.first?.frame == [120, 120, 360, 280])
        } else {
            check("desktopPins 写进存档能读回", false)
        }

        // (c) 锁定的便签不能钉；删了也会取下。锁后自动取下（sealNote 钩子）
        // 不在这里验：--locktest 覆盖锁定路径，Task 6 再补锁后取下的断言。
        guard let fixture = demo.add(text: "锁定测试", paper: .yellow, tag: "测试") else {
            check("能新建锁定测试用的便签", false)
            exit(1)
        }
        check("锁定 fixture 成功", demo.lock(fixture.id))
        guard let locked = demo.notes.first(where: { $0.id == fixture.id && $0.isLocked }) else {
            check("fixture 已锁定", false)
            exit(1)
        }
        check("canDesktopPin(锁定的便签) == false", !demo.canDesktopPin(locked))
        demo.pinToDesktop(locked.id)
        check("pinToDesktop(锁定的便签) 是空操作", !demo.isDesktopPinned(locked.id))
        // 删：demo 店是内存店，delete 只改状态不落盘，正好验「删了就取下」
        demo.delete(demoNote.id)
        check("删除后自动从桌面取下", !demo.isDesktopPinned(demoNote.id))

        // Task 2：窗口管理器——一张钉住的便签一个桌面窗口。
        // 控制器是单例：本进程里只 attach 一次，测完取下，窗口随之关闭。
        NSApp.setActivationPolicy(.regular)
        guard let pinNote = demo.add(text: "桌面钉住窗口测试", paper: .yellow, tag: "测试") else {
            check("能新建桌面窗口测试用的便签", false)
            exit(1)
        }
        DesktopPinController.shared.attach(store: demo)
        var savedFrame = AppStore.desktopPinDefaultFrame
        let pinScreen = NSScreen.main ?? NSScreen.screens.first
        if let visibleFrame = pinScreen?.visibleFrame {
            savedFrame.origin = CGPoint(x: visibleFrame.minX + 40, y: visibleFrame.minY + 40)
            savedFrame.size.width = min(savedFrame.width, visibleFrame.width - 40)
            savedFrame.size.height = min(savedFrame.height, visibleFrame.height - 40)
        }
        demo.pinToDesktop(pinNote.id, frame: savedFrame, displayID: pinScreen?.displayID)
        // 命令行二进制没有正常的 App 激活流程：不显式 activate，窗口会待在
        // 别人后面（settingstest / spike 同款），钉住面板可能不上屏。
        NSApp.activate(ignoringOtherApps: true)
        // $desktopPins 的订阅是同步触发的；多跑一拍 RunLoop 是保险，
        // 防止窗口创建 / 排序的投递时序让断言抢跑。
        // Task 5：新面板有 0.25s 飞入动画，0.3s 只剩 50ms 余量给 animator 落点；
        // 放到 0.6s——下面断言的是落点后的 frame，不是飞行途中的某一帧。
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let desktopLevel = DesktopPinController.desktopLevel
        func pinWindows() -> [DesktopPinPanel] {
            NSApp.windows.compactMap { $0 as? DesktopPinPanel }.filter(\.isVisible)
        }
        // (a) 钉住后 NSApp.windows 里有一个可见窗口，层级在桌面交互层和普通窗口之间，frame 等于保存的 frame
        check("(a) pin 后 NSApp.windows 里有一个桌面钉住窗口", pinWindows().count == 1)
        if let w = pinWindows().first {
            check("(a) 钉住窗口可见", w.isVisible)
            check("(a) 钉住窗口在桌面便签层", w.level == desktopLevel)
            check("(a) 钉住窗口 frame 等于保存的 frame",
                  w.frame == savedFrame)
        } else {
            check("(a) 钉住窗口可见", false)
            check("(a) 钉住窗口在桌面便签层", false)
            check("(a) 钉住窗口 frame 等于保存的 frame", false)
        }
        // (b) 置顶切到 .floating，取消置顶回到桌面便签层
        DesktopPinController.shared.setAlwaysOnTop(pinNote.id, true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("(b) setAlwaysOnTop(true) 后窗口升到 .floating",
              pinWindows().first?.level == .floating)
        DesktopPinController.shared.setAlwaysOnTop(pinNote.id, false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("(b) setAlwaysOnTop(false) 后窗口回到桌面便签层",
              pinWindows().first?.level == desktopLevel)
        // AppKit keeps retained panels in NSApp.windows even after close().
        let removedPanel = pinWindows().first
        demo.unpinFromDesktop(pinNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("(c) 取下后面板离开屏幕且不再由控制器管理",
              removedPanel?.isVisible == false && pinWindows().isEmpty
                && !DesktopPinController.shared.managesPanel(for: pinNote.id))

        // Task 3：桌面详情页——实时保存与自适应高度，
        // 墙里默认 NoteDetailSheet 行为不变。
        // (a) live save：钉一张便签，在桌面编辑器里敲一个字，1 秒内 store 里
        // 的正文就变了，且全程没点保存/关闭（面板写回后还可见）。
        guard let liveNote = demo.add(text: "桌面实时保存测试", paper: .yellow, tag: "测试") else {
            check("能新建 liveSave 测试用的便签", false)
            exit(1)
        }
        demo.pinToDesktop(liveNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let panel = pinWindows().first(where: { $0.noteID == liveNote.id }),
           let tv = findView(NSTextView.self, in: panel.contentView) {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let madeFirst = panel.makeFirstResponder(tv)
            tv.selectedRange = NSRange(location: tv.string.count, length: 0)
            check("(a) liveSave：桌面编辑器能拿到第一响应者", madeFirst)
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: panel.windowNumber, context: nil,
                                            characters: "x", charactersIgnoringModifiers: "x",
                                            isARepeat: false, keyCode: 7) {
                NSApp.sendEvent(event)
                // 350ms 防抖 + 写回：等满 1 秒再验（计划：1 秒内写回）。
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                let after = demo.notes.first(where: { $0.id == liveNote.id })?.text ?? ""
                check("(a) liveSave：敲字后 1 秒内 store.update 已写回（未点保存/关闭）",
                      after == "桌面实时保存测试x")
                // 注意：这里不能只断言 panel.isVisible——onClose 是 {}，面板
                // 不管怎样都可见，那个断言是空的（Task 3 复查 Minor M1）。
                // 改断言编辑器仍是第一响应者：若写回关了面板/重建了内容，
                // firstResponder 早就不是这支 NSTextView 了。
                check("(a) liveSave：写回后编辑器仍是第一响应者（未因保存而关闭/重建）",
                      panel.firstResponder === tv)
            } else {
                check("(a) liveSave：合成按键事件构造成功", false)
            }
        } else {
            check("(a) liveSave：找到桌面编辑器的 NSTextView", false)
        }
        // (b) flexible height：窗口从 280 长到 500，编辑器跟着长高，
        // 不是 Sheets.swift 里写死的 150。量 PlainTextScrollView 的 frame——
        // min/maxHeight 修饰符挂在 PlainTextEditor（即这个 ScrollView）上；
        // 它里面的 NSTextView 是内容驱动高度（isVerticallyResizable + 容器高
        // 无限大，Bindings.swift），量它量错了视图（Task 3 复查 I2）。
        if let panel = pinWindows().first(where: { $0.noteID == liveNote.id }) {
            panel.setFrame(CGRect(x: panel.frame.origin.x, y: panel.frame.origin.y,
                                  width: 360, height: 280), display: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let h280 = findView(PlainTextScrollView.self, in: panel.contentView)?.frame.height ?? 0
            panel.setFrame(CGRect(x: panel.frame.origin.x, y: panel.frame.origin.y,
                                  width: 360, height: 500), display: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let h500 = findView(PlainTextScrollView.self, in: panel.contentView)?.frame.height ?? 0
            check("(b) 自适应高度：窗口 280→500 时编辑器长高（\(Int(h280))→\(Int(h500))）",
                  h500 > h280)
        } else {
            check("(b) 自适应高度：找到 liveSave 测试的面板", false)
        }
        // A pinned note must fit and scroll in the smallest supported window.
        let longText = (1...35).map { "第 \($0) 行 · 桌面便签滚动测试" }.joined(separator: "\n")
        let compactFrame = CGRect(x: 120, y: 120, width: 280, height: 200)
        if let longNote = demo.add(text: longText, paper: .yellow, tag: "想法") {
            demo.pinToDesktop(longNote.id, frame: compactFrame)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            if let panel = pinWindows().first(where: { $0.noteID == longNote.id }),
               let host = panel.contentView,
               let scroll = findView(PlainTextScrollView.self, in: host),
               let editor = scroll.documentView as? NSTextView {
                check("桌面便签在桌面交互层上方、普通窗口下方",
                      panel.level.rawValue > Int(CGWindowLevelForKey(.desktopIconWindow))
                        && panel.level.rawValue < NSWindow.Level.normal.rawValue)
                panel.layoutIfNeeded()
                let viewport = scroll.convert(scroll.bounds, to: host)
                check("最小尺寸下正文视口完整落在面板内并为顶栏、页脚留出空间",
                      viewport.minY >= 24 && viewport.maxY <= host.bounds.height - 28
                        && viewport.height >= 55 && host.bounds.contains(viewport))
                check("长正文提供垂直滚动条", scroll.hasVerticalScroller)
                check("正文接收未激活窗口的首次点击", editor.acceptsFirstMouse(for: nil))
                editor.scrollRangeToVisible(NSRange(location: (longText as NSString).length, length: 0))
                check("最小尺寸下长正文可滚到末尾", scroll.contentView.bounds.minY > 0)

                var wallEdit = longNote
                wallEdit.text += "\n从便签墙加的结尾"
                demo.update(wallEdit)
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                check("桌面无待保存文字时同步便签墙的正文更新", editor.string == wallEdit.text)
            } else {
                check("最小尺寸下找到长正文编辑器", false)
            }
            demo.unpinFromDesktop(longNote.id)
        } else {
            check("创建长正文测试便签", false)
        }
        // (d) resize frame 数学：往下拉长高、顶边不动；往上拉缩短、顶边不动；
        // 夹到下限时顶边仍不动（Task 3 复查 Blocker B1：旧算法往下拉是缩短、
        // 顶边跟着动，手柄脱离光标）。手势本身无法在测试里直接驱动，
        // 这里断言手势调的同一个静态函数，frame 方向就是手势方向。
        let rStart = CGRect(x: 100, y: 200, width: 360, height: 300)
        let rDown = PinnedNoteView.resizedFrame(start: rStart,
                                                translation: CGSize(width: 40, height: 50))
        check("(d) resize：往右下拖 40/50 时宽+40、高+50、顶边不动",
              rDown.width == 400 && rDown.height == 350 && rDown.maxY == rStart.maxY)
        let rUp = PinnedNoteView.resizedFrame(start: rStart,
                                              translation: CGSize(width: 0, height: -80))
        check("(d) resize：往上拖 80 时高-80、顶边不动",
              rUp.height == 220 && rUp.maxY == rStart.maxY
                && rUp.origin.y == rStart.origin.y + 80)
        let rClamp = PinnedNoteView.resizedFrame(start: rStart,
                                                 translation: CGSize(width: -500, height: -500))
        check("(d) resize：夹到 280×200 下限时顶边仍不动",
              rClamp.width == 280 && rClamp.height == 200 && rClamp.maxY == rStart.maxY)
        if let panel = pinWindows().first(where: { $0.noteID == liveNote.id }),
           let drag = findView(DesktopDragHandleView.DesktopDragHandleNSView.self,
                               in: panel.contentView) {
            check("顶栏拖动区覆盖左侧，且为右侧按钮留出空间",
                  drag.frame.width >= panel.frame.width * 0.65
                    && drag.frame.width < panel.frame.width && abs(drag.frame.height - 32) < 0.5)
        } else {
            check("找到顶栏拖动区", false)
        }
        demo.unpinFromDesktop(liveNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        // (c) 墙详情页保留固定宽度与保存、关闭入口。
        let wallHost = NSHostingView(rootView: NoteDetailSheet(note: liveNote, onClose: {})
            .environmentObject(demo)
            .environment(\.showDesktopPinTestTargets, true))
        check("(c) 墙里默认 NoteDetailSheet 仍宽 520", wallHost.fittingSize.width == 520)
        let wallWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        wallWin.isReleasedWhenClosed = false
        wallWin.contentView = wallHost
        wallWin.makeKeyAndOrderFront(nil)
        // 同 Task 2：命令行二进制须显式 activate，否则托管视图的内容
        // 可能不渲染，按钮也就找不到了（settingstest / spike 同款）。
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        check("(c) 墙里默认 NoteDetailSheet 仍有「保存」按钮",
              !DesktopPinTestTarget.find("保存", in: wallWin.contentView).isEmpty)
        check("(c) 墙里默认 NoteDetailSheet 仍有关闭按钮",
              !DesktopPinTestTarget.find("关闭", in: wallWin.contentView).isEmpty)
        wallWin.close()

        // Task 4：用真实视图的控件范围向窗口派发鼠标事件。
        var lockedPinInvoked = false
        let lockedCardHost = NSHostingView(rootView: NoteCard(
            note: locked, onToggleDesktopPin: { lockedPinInvoked = true },
            canDesktopPin: demo.canDesktopPin(locked))
            .environment(\.showDesktopPinTestTargets, true))
        let lockedCardWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                                     styleMask: [.titled], backing: .buffered, defer: false)
        lockedCardWin.isReleasedWhenClosed = false
        lockedCardWin.contentView = lockedCardHost
        lockedCardWin.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let pinButton = DesktopPinTestTarget.find("钉到桌面", in: lockedCardWin.contentView).first {
            let clicked = pinButton.click()
            check("Task 4 (a) 锁定便签的卡片钉住按钮置灰且不响应点击",
                  clicked && !pinButton.isEnabled && !lockedPinInvoked)
            check("Task 4 (a) 置灰按钮配置了锁定原因",
                  pinButton.help == "已锁定的便签不能钉到桌面")
        } else {
            check("Task 4 (a) 找到锁定便签卡片上的「钉到桌面」按钮", false)
            check("Task 4 (a) 锁定便签的卡片钉住按钮置灰", false)
            check("Task 4 (a) 置灰按钮带原因「已锁定的便签不能钉到桌面」", false)
        }
        lockedCardWin.close()
        // (b) 点卡片钉住按钮：调 pinToDesktop，按钮切到按下态。
        guard let tapNote = demo.add(text: "点按钉住测试", paper: .yellow, tag: "测试") else {
            check("能新建点按测试用的便签", false)
            exit(1)
        }
        // 与 WallView.cardBody 同款接线：回调里按 store 的现态钉/取。
        // tapCard 是 assumeIsolated 闭包里的嵌套函数，不继承 MainActor 隔离，
        // 体内调 AppStore（@MainActor）的方法会报 "synchronous nonisolated
        // context"——与 renderPanel 同款，加 @MainActor（CI Run #100，5 错）。
        @MainActor
        func tapCard(_ note: Note) -> NSView {
            NSHostingView(rootView: NoteCard(
                note: note,
                onToggleDesktopPin: {
                    demo.isDesktopPinned(note.id)
                        ? demo.unpinFromDesktop(note.id)
                        : demo.pinToDesktop(note.id, frame: nil, displayID: nil)
                },
                isDesktopPinned: demo.isDesktopPinned(note.id),
                canDesktopPin: demo.canDesktopPin(note))
                .environment(\.showDesktopPinTestTargets, true))
        }
        let tapWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        tapWin.isReleasedWhenClosed = false
        tapWin.contentView = tapCard(tapNote)
        tapWin.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let windowsBeforeTap = pinWindows().count
        if let pinButton = DesktopPinTestTarget.find("钉到桌面", in: tapWin.contentView).first,
           pinButton.click() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            check("Task 4 (b) 点卡片钉住按钮后 store 里钉上了", demo.isDesktopPinned(tapNote.id))
            check("Task 4 (b) 点按后桌面上多了一扇钉住窗口",
                  pinWindows().count == windowsBeforeTap + 1)
        } else {
            check("Task 4 (b) 找到卡片上的「钉到桌面」按钮", false)
            check("Task 4 (b) 点卡片钉住按钮后 store 里钉上了", false)
            check("Task 4 (b) 点按后桌面上多了一扇钉住窗口", false)
        }
        // 按下态：WallView 收到 $desktopPins 后用新值重建 NoteCard；
        // 这里重挂同一张卡片（isDesktopPinned 取 store 的新值），
        // 断言按钮的无障碍标签与图钉状态一起切到「从桌面取下」。
        // 图钉 glyph 本身（pin → pin.fill）由同一个 isDesktopPinned 参数驱动，
        // 断言的是这个参数的可见出口；真机上 glyph 的样子由 Task 6 目验。
        tapWin.contentView = tapCard(tapNote)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        check("Task 4 (b) 钉上后按钮切到按下态「从桌面取下」",
              !DesktopPinTestTarget.find("从桌面取下", in: tapWin.contentView).isEmpty)
        tapWin.close()
        // (b) 的便签在这里就取下：(c) 断言「已钉」列表恰好是 listA/listB，
        // 留着它会把列表污染成三张，(c) 的精确断言与「全部取下后没有钉住窗口」
        // 必败。收尾那行 unpinFromDesktop(tapNote.id) 于是成了无害的 no-op
        // （Store.unpinFromDesktop 本身对未钉的 id 直接 return），留着当兜底。
        demo.unpinFromDesktop(tapNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        // (c) 「已钉」列表：内容恰好是已钉的活便签；从列表取下，桌面窗口跟着关。
        guard let listA = demo.add(text: "已钉列表甲", paper: .yellow, tag: "测试"),
              let listB = demo.add(text: "已钉列表乙", paper: .yellow, tag: "测试") else {
            check("能新建已钉列表测试用的便签", false)
            exit(1)
        }
        demo.pinToDesktop(listA.id)
        demo.pinToDesktop(listB.id)
        // 指向已删便签的脏 pin 不进列表：列表只认还活着的便签。
        let bogusPinID = UUID()
        demo.desktopPins.append(DesktopPin(noteID: bogusPinID, frame: [120, 120, 360, 280],
                                           displayID: nil, alwaysOnTop: false, pinnedAt: Date()))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let rowIDs = PinnedNotesPopover.pinnedNotes(in: demo).map(\.id)
        check("Task 4 (c) 已钉列表恰好是两张已钉的便签",
              Set(rowIDs) == Set([listA.id, listB.id]))
        check("Task 4 (c) 列表不含指向已删便签的脏 pin", rowIDs.count == 2)
        // 列表视图本身也挂出来验：每行一个「取下」，点一行，那张的窗口就关。
        let listHost = NSHostingView(rootView: PinnedNotesPopover().environmentObject(demo)
            .environment(\.showDesktopPinTestTargets, true))
        let listWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 300),
                               styleMask: [.titled], backing: .buffered, defer: false)
        listWin.isReleasedWhenClosed = false
        listWin.contentView = listHost
        listWin.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let unpinButtons = DesktopPinTestTarget.find("取下", in: listWin.contentView)
        check("Task 4 (c) 列表里每张已钉便签各有一个「取下」", unpinButtons.count == 2)
        if let first = unpinButtons.first, first.click() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let stillPinned = [listA.id, listB.id].filter { demo.isDesktopPinned($0) }
            let unpinned = [listA.id, listB.id].filter { !demo.isDesktopPinned($0) }
            check("Task 4 (c) 从列表取下一张后恰好一张不再钉住", unpinned.count == 1)
            check("Task 4 (c) 取下后它的桌面窗口关了",
                  unpinned.allSatisfy { id in
                      !pinWindows().contains { $0.noteID == id }
                          && !DesktopPinController.shared.managesPanel(for: id)
                  })
            check("Task 4 (c) 另一张还钉着、窗口还在",
                  stillPinned.count == 1
                    && pinWindows().contains { $0.noteID == stillPinned[0] })
        } else {
            check("Task 4 (c) 从列表取下一张后恰好一张不再钉住", false)
            check("Task 4 (c) 取下后它的桌面窗口关了", false)
            check("Task 4 (c) 另一张还钉着、窗口还在", false)
        }
        // 「全部取下」：列表里的便签与桌面窗口一起清空（脏 pin 不在列表里，不归它管）。
        if let allButton = DesktopPinTestTarget.find("全部取下", in: listWin.contentView).first,
           allButton.click() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            check("Task 4 (c) 「全部取下」后列表里的便签都不钉了",
                  !demo.isDesktopPinned(listA.id) && !demo.isDesktopPinned(listB.id))
            check("Task 4 (c) 「全部取下」后没有钉住窗口了", pinWindows().isEmpty)
        } else {
            check("Task 4 (c) 找到「全部取下」按钮", false)
            check("Task 4 (c) 「全部取下」后列表里的便签都不钉了", false)
            check("Task 4 (c) 「全部取下」后没有钉住窗口了", false)
        }
        listWin.close()
        // 收尾：把 (b) 的点按便签取下、脏 pin 清掉，--desktoptest 不留窗口。
        demo.unpinFromDesktop(tapNote.id)
        demo.desktopPins.removeAll { $0.noteID == bogusPinID }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // Task 5：打磨——飞入动画、20pt 网格、屏幕变化重钳、首次钉的投屏提示。
        // (a) 飞入：断言两个诚实的观测点——动画配上了（flyInAnimatedIDs 有这张）
        // 和落点后的 frame 等于保存的 frame；飞行途中不逐帧量像素（Ruling 9）。
        // 落点要等 animator 走完 0.25s：轮询等它，不要固定睡一个数就判。
        guard let flyNote = demo.add(text: "飞入动画测试", paper: .yellow, tag: "测试") else {
            check("能新建飞入测试用的便签", false)
            exit(1)
        }
        demo.pinToDesktop(flyNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("Task 5 (a) 钉住后飞入动画已配置（flyInAnimatedIDs 有这张）",
              DesktopPinController.shared.flyInAnimatedIDs.contains(flyNote.id))
        var flySettled = false
        for _ in 0..<20 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if let w = pinWindows().first(where: { $0.noteID == flyNote.id }),
               w.frame == AppStore.desktopPinDefaultFrame {
                flySettled = true
                break
            }
        }
        check("Task 5 (a) 飞入落点后 frame 等于保存的 frame", flySettled)
        // 起点本身可算：同尺寸、落在主屏可见区中央（卡片 frame 没人传，见 flyInOrigin）。
        let flyOrigin = DesktopPinController.flyInOrigin(for: AppStore.desktopPinDefaultFrame)
        let mainVF = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        check("Task 5 (a) 飞入起点在主屏可见区中央",
              abs(flyOrigin.midX - mainVF.midX) < 1.0 && abs(flyOrigin.midY - mainVF.midY) < 1.0
                && flyOrigin.size == AppStore.desktopPinDefaultFrame.size)
        // (b) 屏幕变化：把窗口手动推到屏幕外（模拟显示器拔掉后窗口 stranded），
        // 再发一个 didChangeScreenParametersNotification，窗口要被钳回主屏可见区。
        // 注意：pinToDesktop 时 syncPins 已经钳过一次，所以“推离”必须手动做，
        // 否则断言的只是“钉住时就钳好了”，不是“通知来了重钳”。
        if let flyPanel = pinWindows().first(where: { $0.noteID == flyNote.id }),
           let flyPin = demo.desktopPins.first(where: { $0.noteID == flyNote.id }),
           let expected = DesktopPinController.clampedFrame(for: flyPin) {
            let stranded = CGRect(x: mainVF.maxX + 500, y: mainVF.maxY + 500, width: 360, height: 280)
            flyPanel.setFrame(stranded, display: true)
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            check("Task 5 (b) 屏幕变化通知后窗口被钳回可见区",
                  flyPanel.frame == expected && mainVF.contains(flyPanel.frame))
        } else {
            check("Task 5 (b) 找到飞入测试的面板与 pin", false)
            check("Task 5 (b) 屏幕变化通知后窗口被钳回可见区", false)
        }
        // (c) 首次钉的投屏提示：只出现一次。
        // 前面的 Task 2–4 块已经钉过很多张，同一份 demo 店的旗子早被消费了——
        // 这里先把旗子拨回 false，模拟一个第一次钉的用户，再验“一次”的语义。
        demo.desktopScreenShareTipShown = false
        guard let tipNote = demo.add(text: "投屏提示测试甲", paper: .yellow, tag: "测试"),
              let tipNote2 = demo.add(text: "投屏提示测试乙", paper: .yellow, tag: "测试") else {
            check("能新建投屏提示测试用的便签", false)
            exit(1)
        }
        demo.pinToDesktop(tipNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        check("Task 5 (c) 第一次钉后弹出投屏提示",
              ToastCenter.shared.message == "桌面上的便签在投屏 / 截屏时也会一同出现")
        check("Task 5 (c) 提示弹出后旗子已立", demo.desktopScreenShareTipShown)
        demo.pinToDesktop(tipNote2.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        check("Task 5 (c) 第二次钉不再弹投屏提示、只弹“已钉到桌面”",
              ToastCenter.shared.message == "已钉到桌面")
        check("Task 5 (c) 旗子仍立着（提示只出现一次）", demo.desktopScreenShareTipShown)
        // 旗子进存档：Archive 往返（Task 1 (b) 同款写法）。
        var tipArchive = Archive()
        tipArchive.desktopScreenShareTipShown = true
        if let data = try? JSONEncoder.archive.encode(tipArchive),
           let back = try? JSONDecoder.archive.decode(Archive.self, from: data) {
            check("Task 5 (c) 投屏提示旗子写进存档能读回", back.desktopScreenShareTipShown == true)
        } else {
            check("Task 5 (c) 投屏提示旗子写进存档能读回", false)
        }
        // 网格：纯函数断言（拖拽手势本身无法在测试里直接驱动，松手点的接线见代码）。
        check("Task 5 网格：原点 (123, 97) 贴到 (120, 100)",
              DesktopPinController.snappedFrame(CGRect(x: 123, y: 97, width: 360, height: 280)).origin
                == CGPoint(x: 120, y: 100))
        check("Task 5 网格：已在网格上的原点不动、尺寸不动",
              DesktopPinController.snappedFrame(CGRect(x: 120, y: 100, width: 360, height: 280))
                == CGRect(x: 120, y: 100, width: 360, height: 280))
        // M7：拖动/缩放进行中，syncPins 不把窗口拽回旧 frame；结束后恢复。
        // 用 begin/end + 手动移窗模拟“拖到一半时墙里来了一个 keystroke”。
        if let flyPanel = pinWindows().first(where: { $0.noteID == flyNote.id }) {
            let savedFrame = flyPanel.frame
            DesktopPinController.shared.beginFrameInteraction(flyNote.id)
            let midDrag = CGRect(x: savedFrame.origin.x + 53, y: savedFrame.origin.y + 27,
                                 width: savedFrame.width, height: savedFrame.height)
            flyPanel.setFrame(midDrag, display: true)
            DesktopPinController.shared.syncPins()   // 模拟 $notes 事件触发的同步
            check("Task 5 M7：拖动进行中 syncPins 不把窗口拽回旧 frame",
                  flyPanel.frame == midDrag)
            DesktopPinController.shared.endFrameInteraction(flyNote.id)
            DesktopPinController.shared.syncPins()
            check("Task 5 M7：拖动结束后 syncPins 恢复到保存的 frame",
                  flyPanel.frame == savedFrame)
        } else {
            check("Task 5 M7：找到飞入测试的面板", false)
            check("Task 5 M7：拖动进行中 syncPins 不把窗口拽回旧 frame", false)
            check("Task 5 M7：拖动结束后 syncPins 恢复到保存的 frame", false)
        }
        // M3：桌面 liveSave 只合并正文，不盖掉墙里同时改的 tag。
        // 敲字 → 200ms 内墙里改 tag（还在 350ms 防抖窗口里）→ 再等 1 秒验。
        guard let mergeNote = demo.add(text: "桌面合并保存测试", paper: .yellow, tag: "原标签") else {
            check("能新建合并保存测试用的便签", false)
            exit(1)
        }
        demo.pinToDesktop(mergeNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let panel = pinWindows().first(where: { $0.noteID == mergeNote.id }),
           let tv = findView(NSTextView.self, in: panel.contentView) {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let madeFirst = panel.makeFirstResponder(tv)
            tv.selectedRange = NSRange(location: tv.string.count, length: 0)
            check("Task 5 M3：桌面编辑器能拿到第一响应者", madeFirst)
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: panel.windowNumber, context: nil,
                                            characters: "x", charactersIgnoringModifiers: "x",
                                            isARepeat: false, keyCode: 7) {
                NSApp.sendEvent(event)
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                // 墙里改 tag：发生在防抖窗口内；旧的整份写回会在这里把 tag 盖回“原标签”。
                if var wallCopy = demo.notes.first(where: { $0.id == mergeNote.id }) {
                    wallCopy.tag = "墙里改的"
                    demo.update(wallCopy)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(1.0))
                let after = demo.notes.first(where: { $0.id == mergeNote.id })
                check("Task 5 M3：桌面敲的字写回了", after?.text == "桌面合并保存测试x")
                check("Task 5 M3：墙里同时改的 tag 没被 liveSave 盖掉",
                      after?.tag == "墙里改的")
            } else {
                check("Task 5 M3：合成按键事件构造成功", false)
            }
        } else {
            check("Task 5 M3：找到合并保存测试的面板/编辑器", false)
        }
        demo.unpinFromDesktop(mergeNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        // (c)/(d)：load() 的桌面 pin 过滤——去重（留第一个）+ isFinite。
        // NaN 进不了 JSON 文件（编码就抛错），所以 NaN/inf 在这里以内存值直接断言；
        // 去重另有一条落盘级断言（见下面）。
        let validPin = DesktopPin(noteID: listA.id, frame: [120, 120, 360, 280],
                                  displayID: nil, alwaysOnTop: false, pinnedAt: Date())
        let dupPin = DesktopPin(noteID: listA.id, frame: [200, 200, 360, 280],
                                displayID: nil, alwaysOnTop: false, pinnedAt: Date())
        let nanPin = DesktopPin(noteID: listB.id, frame: [Double.nan, 120, 360, 280],
                                displayID: nil, alwaysOnTop: false, pinnedAt: Date())
        let infPin = DesktopPin(noteID: listB.id, frame: [Double.infinity, 120, 360, 280],
                                displayID: nil, alwaysOnTop: false, pinnedAt: Date())
        let shortPin = DesktopPin(noteID: listB.id, frame: [120, 120],
                                  displayID: nil, alwaysOnTop: false, pinnedAt: Date())
        let kept = AppStore.validDesktopPins([validPin, dupPin, nanPin, infPin, shortPin],
                                             notes: demo.notes)
        check("Task 5 (c)(d)：load 过滤去重留第一个、NaN/inf/残缺 frame 都丢掉",
              kept.count == 1 && kept[0].noteID == listA.id && kept[0].frame == [120, 120, 360, 280])
        // 去重的落盘级：同一张便签的两条 pin 写进存档，重读后只剩一条（第一条）。
        let root2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("stickyside-desktoptest-dedupe-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root2, withIntermediateDirectories: true)
        Paths.overrideRoot = root2
        let dstore = AppStore()
        if let dnote = dstore.add(text: "去重测试", paper: .yellow, tag: "测试") {
            dstore.pinToDesktop(dnote.id)
            dstore.desktopPins.append(DesktopPin(noteID: dnote.id, frame: [200, 200, 360, 280],
                                                 displayID: nil, alwaysOnTop: false, pinnedAt: Date()))
            dstore.saveNow()
            let dreloaded = AppStore()
            check("Task 5 (c)：落盘后重读，重复的 pin 只剩一条",
                  dreloaded.desktopPins.filter { $0.noteID == dnote.id }.count == 1)
            check("Task 5 (c)：留下的那条是第一条的 frame",
                  dreloaded.desktopPins.first(where: { $0.noteID == dnote.id })?.frame == [120, 120, 360, 280])
        } else {
            check("Task 5 (c)：能新建去重测试用的便签", false)
        }
        // 先放空 0.5s 再 restore：同 root 块，防抖保存（350ms）必须在
        // overrideRoot 仍指着 root2 时落完盘，否则写到真实存档。
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        Paths.overrideRoot = nil
        try? FileManager.default.removeItem(at: root2)
        // 收尾：Task 5 的三张便签取下，不留窗口。
        demo.unpinFromDesktop(flyNote.id)
        demo.unpinFromDesktop(tipNote.id)
        demo.unpinFromDesktop(tipNote2.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        // Task 6：整理——全分支通读后的合并断言（前面各块只加不改写，
        // 这里只补 Task 6 负责的两条 + M4 的行为断言，不动已有断言的语义）。
        // 通读结论（见 task-6-report §2）：块顺序合理——Task 1 建态 →
        // Task 2 窗口 → Task 3 编辑器 → Task 4 入口 → Task 5 打磨，
        // 每块收尾都把自己钉的便签取下、把脏 pin 清掉，不污染下一块；
        // 唯一发现的重复断言是 Task 4 (a) 的 canDesktopPin 谓词
        //（Task 1 (c) 已断言过），已在上面删掉，按钮置灰的断言仍在。
        // 其余断言无死断言、无重复：Task 5 (c) 的 Archive 往返与下面
        // M6(ii) 的落盘重读是两层（Codable 字段 vs load() 落盘），都要留。
        // (i) Task 1 残留：钉 → 删 → 撤销 → 重做，最后一定是不钉住。
        // 删（delete/setDeleted(true)）取下；撤销恢复（setDeleted(false)）
        // 只恢复 deletedAt、不重钉；重做再删一次还是不钉住。走的正是
        // setDeleted 的两条钩子路径，此前没有任何断言覆盖它们。
        // undo/redo 必须是连续的三步：delete 是当时 undo 栈顶，中间
        // 不能插任何 pushUndo 的操作（pinToDesktop / setDeleted 都不入栈）。
        guard let undoNote = demo.add(text: "删了撤销重做测试", paper: .yellow, tag: "测试") else {
            check("能新建删/撤销/重做测试用的便签", false)
            exit(1)
        }
        demo.pinToDesktop(undoNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        check("Task 6 (i)：钉上后 isDesktopPinned == true", demo.isDesktopPinned(undoNote.id))
        demo.delete(undoNote.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("Task 6 (i)：删除后自动从桌面取下", !demo.isDesktopPinned(undoNote.id))
        check("Task 6 (i)：删除后便签进了回收站",
              demo.notes.first(where: { $0.id == undoNote.id })?.deletedAt != nil)
        demo.undo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("Task 6 (i)：撤销删除后便签回来了",
              demo.notes.first(where: { $0.id == undoNote.id })?.deletedAt == nil)
        check("Task 6 (i)：撤销恢复后仍不钉住（恢复不重钉）",
              !demo.isDesktopPinned(undoNote.id))
        demo.redo()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("Task 6 (i)：重做删除后便签又进了回收站",
              demo.notes.first(where: { $0.id == undoNote.id })?.deletedAt != nil)
        check("Task 6 (i)：重做删除后仍不钉住（setDeleted(true) 再取下一次）",
              !demo.isDesktopPinned(undoNote.id))
        check("Task 6 (i)：重做删除后没有这张便签的桌面窗口",
              !pinWindows().contains { $0.noteID == undoNote.id }
                && !DesktopPinController.shared.managesPanel(for: undoNote.id))
        // 注意：undoNote 到此故意留在回收站（deletedAt != nil）；收尾断言只验 pins/windows、不数 demo.notes，后面加块如要数 notes 须先处理它。
        // (ii) Task 5 M6(i)：投屏提示旗子的落盘级往返——set 旗子、saveNow、
        // 用 load() 重读（不是只做 Archive 的 Codable 往返，见下面注释）。
        // Task 5 (c) 只验了 Archive 编码/解码能带这个字段；字段进了 Archive
        // 不等于 saveNow 真写盘、load() 真读回（saveNow 里漏写一行就断在这里）。
        let root3 = FileManager.default.temporaryDirectory
            .appendingPathComponent("stickyside-desktoptest-tipflag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root3, withIntermediateDirectories: true)
        Paths.overrideRoot = root3
        let tstore = AppStore()
        check("Task 6 M6(ii)：新店的投屏提示旗子默认 false",
              tstore.desktopScreenShareTipShown == false)
        tstore.desktopScreenShareTipShown = true
        tstore.saveNow()
        let treloaded = AppStore()
        check("Task 6 M6(ii)：落盘后重读，投屏提示旗子还在",
              treloaded.desktopScreenShareTipShown == true)
        // 先放空 0.5s 再 restore：同 root 块，防抖保存（350ms）必须在
        // overrideRoot 仍指着 root3 时落完盘，否则写到真实存档。
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        Paths.overrideRoot = nil
        try? FileManager.default.removeItem(at: root3)
        // M4（Task 6 协调员决定）：两个屏幕通知都接。Task 5 (b) 已验
        // NSApplication.didChangeScreenParametersNotification 的重钳（原计划
        // 的 NSScreen.screensDidChangeNotification 在 AppKit 里不存在）；
        // 这里再验一次同一通知同样把 stranded 的窗口钳回可见区。
        guard let m4Note = demo.add(text: "屏幕参数通知测试", paper: .yellow, tag: "测试") else {
            check("能新建屏幕参数通知测试用的便签", false)
            exit(1)
        }
        demo.pinToDesktop(m4Note.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        if let m4Panel = pinWindows().first(where: { $0.noteID == m4Note.id }),
           let m4Pin = demo.desktopPins.first(where: { $0.noteID == m4Note.id }),
           let m4Expected = DesktopPinController.clampedFrame(for: m4Pin) {
            let m4Stranded = CGRect(x: mainVF.maxX + 500, y: mainVF.maxY + 500,
                                    width: 360, height: 280)
            m4Panel.setFrame(m4Stranded, display: true)
            NotificationCenter.default.post(
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            check("Task 6 M4：屏幕参数通知后窗口被钳回可见区",
                  m4Panel.frame == m4Expected && mainVF.contains(m4Panel.frame))
        } else {
            check("Task 6 M4：找到屏幕参数通知测试的面板与 pin", false)
            check("Task 6 M4：屏幕参数通知后窗口被钳回可见区", false)
        }
        demo.unpinFromDesktop(m4Note.id)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        // Rapid unpin/re-pin must not let the old flight settle the new panel.
        demo.pinToDesktop(m4Note.id)
        let interruptedPanel = pinWindows().first { $0.noteID == m4Note.id }
        demo.unpinFromDesktop(m4Note.id)
        let replacementFrame = AppStore.desktopPinDefaultFrame.offsetBy(dx: 20, dy: 20)
        demo.pinToDesktop(m4Note.id, frame: replacementFrame)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let replacementPanels = pinWindows().filter { $0.noteID == m4Note.id }
        check("飞入中取下再钉住：旧窗关闭，新窗按保存位置落定",
              interruptedPanel?.isVisible == false && replacementPanels.count == 1
                && replacementPanels.first !== interruptedPanel
                && replacementPanels.first?.frame == replacementFrame)
        demo.unpinFromDesktop(m4Note.id)

        // The first Published delivery during attachment restores saved pins.
        let restoredStore = AppStore.demo()
        guard let restoredNote = restoredStore.notes.first(where: { restoredStore.canDesktopPin($0) }) else {
            check("恢复测试有可钉的便签", false)
            exit(1)
        }
        restoredStore.pinToDesktop(restoredNote.id)
        DesktopPinController.shared.attach(store: restoredStore)
        check("恢复已钉便签时直接显示在保存位置，无飞入或通知",
              pinWindows().first { $0.noteID == restoredNote.id }?.frame == AppStore.desktopPinDefaultFrame
                && !DesktopPinController.shared.flyInAnimatedIDs.contains(restoredNote.id)
                && !restoredStore.desktopScreenShareTipShown)
        restoredStore.unpinFromDesktop(restoredNote.id)
        DesktopPinController.shared.attach(store: demo)

        // Task 6 收尾断言（Task 4 B1 的教训写成断言）：整个 --desktoptest
        // 跑完，demo 店里不留钉住的便签、屏幕上不留桌面钉住窗口。
        // 后面再加块，也必须先把自己的 pin 收干净，否则这行就红。
        check("Task 6 收尾：跑完 demo 店里没有钉住的便签", demo.desktopPins.isEmpty)
        check("Task 6 收尾：跑完没有桌面钉住窗口了", pinWindows().isEmpty)

        print(failures == 0 ? "desktoptest PASS" : "desktoptest FAIL (\(failures) failures)")
        exit(failures == 0 ? 0 : 1)
    }
}

// MARK: - 输入法组合态回归
//
// v0.9 的回归：占位探针每 120ms 发布一次 @Published，SwiftUI 重算整棵含
// TextEditor 的视图树并把空 binding 写回 NSTextView，用户敲的拼音字母被抹掉。
// 这组断言直接用真实的 NSHostingView + TextEditor 复现「打字中」的场景。

final class IMETestBuf: ObservableObject {
    @Published var text = ""
    /// 模拟无关的 store / Toast 发布，检验视图重算会不会顺带吃掉组合文本
    @Published var noise = 0
}

struct IMETestView: View {
    @ObservedObject var buf: IMETestBuf

    var body: some View {
        ZStack(alignment: .topLeading) {
            EditorPlaceholder(text: "记下点什么…", color: T.textFaint, fontSize: 15)
                .frame(maxWidth: .infinity, minHeight: 76, maxHeight: 76, alignment: .topLeading)
                .allowsHitTesting(false)
            PlainTextEditor(text: buf.bind(\.text), fontSize: 15, ink: T.text)
                .frame(height: 76)
            // 让 buf.noise 的变化真的触发整棵树重算（而不是只在对象里改了个值）
            Text("\(buf.noise)").hidden().frame(width: 0, height: 0)
        }
        .frame(width: 420, height: 160, alignment: .topLeading)
        .background(Color.white)
    }
}

func findView<T: NSView>(_ type: T.Type, in root: NSView?) -> T? {
    guard let root else { return nil }
    if let hit = root as? T { return hit }
    for sub in root.subviews {
        if let hit = findView(type, in: sub) { return hit }
    }
    return nil
}

if args.contains("--imetest") || args.contains("--probretest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        let buf = IMETestBuf()
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160),
                           styleMask: [.titled], backing: .buffered, defer: false)
        win.title = "imetest"
        win.contentView = NSHostingView(rootView: IMETestView(buf: buf))
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))

        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }
        func settle(_ seconds: Double = 0.25) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        let tv = findView(NSTextView.self, in: win.contentView)
        let holder = findView(EditorPlaceholderView.self, in: win.contentView)
        check("找到 TextEditor 的 NSTextView", tv != nil)
        check("找到原生占位的 EditorPlaceholderView", holder != nil)

        if let tv, let holder {
            win.makeFirstResponder(tv)
            settle()
            check("空输入框：占位可见", holder.hasContent == false)
            check("占位不拦鼠标事件", holder.hitTest(.zero) == nil)

            // ① 中文输入法敲第一个字母：setMarkedText，binding 仍是空串
            tv.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
            settle(0.35)
            check("★ 组合输入第 1 个字母没有被删掉（tv.string == \"n\"）", tv.string == "n")
            check("组合输入未上屏：占位已隐藏", holder.hasContent)

            // ② 继续拼：整串拼音都要留住，不能每敲一个就被清一次
            tv.setMarkedText("ni'hao", selectedRange: NSRange(location: 6, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
            settle(0.35)
            check("★ 连续拼音 ni'hao 完整保留", tv.string == "ni'hao")
            check("多字母组合期间占位保持隐藏", holder.hasContent)

            // ③ 打字过程中别处发了 @Published（Toast / store 之类），也不能吃字
            buf.noise += 1
            settle(0.35)
            check("★ 无关 @Published 触发视图重算后，拼音仍在", tv.string == "ni'hao")
            check("组合期间草稿里没有混进拼音", buf.text.isEmpty)

            // ④ 选词上屏：binding 与 text view 同步，占位继续藏
            buf.text = "你好"
            tv.string = "你好"
            settle(0.35)
            check("选词上屏后正文正确", tv.string == "你好")
            check("有正文时占位隐藏", holder.hasContent)

            // ⑤ 清空：占位回来
            buf.text = ""
            tv.string = ""
            settle(0.35)
            check("清空输入框：占位重新出现", holder.hasContent == false)
            check("清空后 tv.string 为空", tv.string.isEmpty)

            // ⑥ 英文直接输入（不用输入法）也不该被占位逻辑干扰；
            //    更关键的是要同步进 binding，否则 ⌘↩ / 保存按钮读到的还是空串
            tv.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
            settle(0.35)
            check("直接键入 hello 完整保留", tv.string == "hello")
            check("★ 键入内容同步进 binding（⌘↩ / 保存按钮才存得上）", buf.text == "hello")

            // ⑦ 只改外层 binding（清空草稿 / 载入别的便签）文本框也要跟着走
            buf.text = ""
            settle(0.35)
            check("★ 外部清空草稿后文本框同步清空", tv.string.isEmpty)
            buf.text = "载入的正文"
            settle(0.35)
            check("★ 外部载入正文后文本框同步显示", tv.string == "载入的正文")
        }
        print(failures == 0 ? "imetest 全部通过" : "imetest \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 真实主界面窗口：占位是否画得出来、输入法组合时是否收起、字有没有被吞
/// `--gridtest` 用：收集 MasonryLayout.placeSubviews 的真实落点
final class LayoutFrameRecorder {
    var frames: [CGRect] = []
}

// 手型光标的迟滞状态机：纯逻辑，不碰真鼠标。
// 用户报的 bug 是「点纸签时光标在箭头和手型之间来回闪」——根因是点击那一下
// 窗口变宽 + 视图树重建，让「是否命中垫片」在几十毫秒里反复真假，而老逻辑
// 一帧没命中就立刻切回箭头。这里把那个场景直接编成序列，断言不会闪。
if args.contains("--handtest") {
    MainActor.assumeIsolated {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }
        let t0: TimeInterval = 1000

        // ① 进入要跟手：命中第一帧就变
        var s = HandCursorLogic()
        check("命中第一帧即变手型", s.step(hit: true, mouseDown: false, moved: true, now: t0) == .toHand && s.isHand)
        check("区域内保持，不重复写光标", s.step(hit: true, mouseDown: false, moved: true, now: t0 + 0.04) == .none)

        // ② 单帧、双帧、三帧未命中都不切（垫片重建期间就是这样）
        let singleMiss = s.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.08)
        let twoMiss = s.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.12)
        let threeMiss = s.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.16)
        check("瞬间未命中 1 帧不切箭头（实得 \(singleMiss)）", singleMiss == .none && s.isHand)
        check("连续 2 帧未命中不切", twoMiss == .none && s.isHand)
        check("连续 3 帧未命中不切", threeMiss == .none && s.isHand)

        // ③ 第 4 帧才真的离开
        check("连续 4 帧未命中才回箭头",
              s.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.20) == .toArrow && !s.isHand)

        // ④ 「命中 / 未命中」交替 20 次 —— 就是用户看到的闪烁场景
        var flicker = HandCursorLogic()
        _ = flicker.step(hit: true, mouseDown: false, moved: true, now: t0)
        var arrowCount = 0
        for i in 0..<20 {
            let hit = i % 2 == 0
            if flicker.step(hit: hit, mouseDown: false, moved: true, now: t0 + 0.04 * Double(i + 1)) == .toArrow {
                arrowCount += 1
            }
        }
        check("命中/未命中交替 20 帧，0 次切回箭头（实得 \(arrowCount) 次）", arrowCount == 0 && flicker.isHand)

        // ⑤ 按住鼠标时不切：点击那一下本来就只有一两百毫秒
        var down = HandCursorLogic()
        _ = down.step(hit: true, mouseDown: true, moved: true, now: t0)
        var downArrow = 0
        for i in 0..<10 {
            if down.step(hit: false, mouseDown: true, moved: true, now: t0 + 0.04 * Double(i + 1)) == .toArrow {
                downArrow += 1
            }
        }
        check("鼠标键按住时未命中 10 帧也不切（实得 \(downArrow) 次）", downArrow == 0 && down.isHand)

        // ⑥ 布局动画期间由 hold() 钉住
        var held = HandCursorLogic()
        held.hold(until: t0 + 0.6)
        _ = held.step(hit: true, mouseDown: false, moved: true, now: t0)
        var heldArrow = 0
        for i in 0..<14 {     // 14 × 40ms = 560ms，仍在 hold 窗口内
            if held.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.04 * Double(i + 1)) == .toArrow {
                heldArrow += 1
            }
        }
        check("hold 期间未命中 14 帧不切（实得 \(heldArrow) 次）", heldArrow == 0 && held.isHand)
        check("hold 过期后仍未命中 → 回箭头",
              held.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.62) == .toArrow && !held.isHand)

        // ⑦ 动一下之后停住（移到输入框就是这样）：仍然要能离开
        var movedOnce = HandCursorLogic()
        _ = movedOnce.step(hit: true, mouseDown: false, moved: true, now: t0)
        _ = movedOnce.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.04)   // 移动中
        var stopped = 0
        for i in 0..<3 {   // 停住后再数 3 帧
            if movedOnce.step(hit: false, mouseDown: false, moved: false, now: t0 + 0.08 + 0.04 * Double(i))
                == .toArrow { stopped += 1 }
        }
        check("动过之后手停住，仍能回箭头（实得 \(stopped) 次）", stopped == 1 && !movedOnce.isHand)

        // ⑧ 手没动、只是布局变了（窗口变宽 / 垫片重建）：一直保持手型
        var still = HandCursorLogic()
        _ = still.step(hit: true, mouseDown: false, moved: true, now: t0)
        var stillArrow = 0
        for i in 0..<20 {
            if still.step(hit: false, mouseDown: false, moved: false, now: t0 + 0.04 * Double(i + 1))
                == .toArrow { stillArrow += 1 }
        }
        check("手没动时未命中 20 帧也不切（布局抖动不该拨光标，实得 \(stillArrow) 次）",
              stillArrow == 0 && still.isHand)
        // 手一动，离开判定立刻恢复
        var moved = 0
        for i in 0..<4 {
            if still.step(hit: false, mouseDown: false, moved: true, now: t0 + 1.0 + 0.04 * Double(i))
                == .toArrow { moved += 1 }
        }
        check("手一动，未命中 4 帧就回箭头（实得 \(moved) 次）", moved == 1 && !still.isHand)

        // ⑧ 真的离开（鼠标持续移动着走开）仍要回箭头，别把「稳定」做成「卡住」
        var leave = HandCursorLogic()
        _ = leave.step(hit: true, mouseDown: false, moved: true, now: t0)
        for i in 1...3 { _ = leave.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.04 * Double(i)) }
        check("移开后第 4 帧回箭头",
              leave.step(hit: false, mouseDown: false, moved: true, now: t0 + 0.2) == .toArrow)

        // ⑧ 迟滞窗口长度有上界：不能长到「移开了还赖着手型」
        check("离开去抖 ≤ 200ms（实得 \(HandCursorLogic().leaveTicks * 40)ms）",
              HandCursorLogic().leaveTicks * 40 <= 200)

        print(failures == 0 ? "handtest 全部通过" : "handtest \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 回归（v0.9.15）：边缘悬浮窗口**不再**接手型光标。
// floating 面板（窗口动画 + SwiftUI 视图树重建）和 WindowServer 的光标管理
// 反复打架，补了三层（迟滞状态机 / runloop 观察者 / 事件监视器）仍偶发可见闪烁，
// 用户拍板：边缘窗口保持系统默认光标。这里守住新行为——指着纸签、点击抽出、
// 抽出后停留，全程不得出现手型；谁要是把 `.handCursor` 挂回 EdgeDeck，这项立刻红。
if args.contains("--clickfliptest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "✓ \(name)" : "✗ \(name)\(detail.isEmpty ? "" : "  ← \(detail)")")
            if !ok { failures += 1 }
        }
        func H() -> CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
        func warp(_ p: NSPoint) { CGWarpMouseCursorPosition(CGPoint(x: p.x, y: H() - p.y)) }
        func settle(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        func cg(_ t: CGEventType, _ p: NSPoint, _ jitter: CGFloat = 0) {
            CGEvent(mouseEventSource: nil, mouseType: t,
                    mouseCursorPosition: CGPoint(x: p.x + jitter, y: H() - p.y),
                    mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        // 这个测试二进制没有跑 NSApp.run()，CGEvent 合成的事件不会自己派发。
        // 手动 postEvent + sendEvent 才能真的走到 addLocalMonitorForEvents 那条路。
        func postLocal(_ t: NSEvent.EventType, _ p: NSPoint) {
            let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: 0, context: nil,
                                       eventNumber: 1, clickCount: t == .leftMouseDown ? 1 : 0,
                                       pressure: t == .leftMouseDown ? 1 : 0)
            if let e { NSApp.postEvent(e, atStart: false) }
        }
        func pump() {
            for _ in 0..<3 {
                if let e = NSApp.nextEvent(matching: [.any], until: Date().addingTimeInterval(0.002),
                                           inMode: .default, dequeue: true) {
                    NSApp.sendEvent(e)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
        }
        guard let originalPoint = Optional(NSEvent.mouseLocation) else { exit(1) }
        CGAssociateMouseAndMouseCursorPosition(1)

        let store = AppStore.demo()
        let ctl = EdgeDeckController.shared
        ctl.attach(store: store)
        ctl.model.phase = .fan
        ctl.reposition(animated: false)
        settle(1.2)
        guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.level == .floating }) else {
            check("边缘条面板上屏", false); exit(1)
        }
        // 边缘窗口里不该再有任何手型垫片（v0.9.15 起停用）
        func collect(_ v: NSView?, into out: inout [HandCursorView]) {
            guard let v else { return }
            if let h = v as? HandCursorView { out.append(h) }
            for s in v.subviews { collect(s, into: &out) }
        }
        var pads: [HandCursorView] = []
        collect(panel.contentView, into: &pads)
        check("边缘窗口没有注册手型垫片（实得 \(pads.count) 个）", pads.isEmpty)

        func decoyPadVisible(_ w: NSWindow) -> String {
            MainActor.assumeIsolated {
                guard let cv = w.contentView else { return "无 contentView" }
                return "pad windowRect=\(HandCursorRegistry.windowRect(of: cv)) visible=\(w.isVisible)"
            }
        }

        // 活垫片必须在场：注册表为空时轮询 timer 不会启动，tick 不跑，
        // 「点击宽限期凭空命中」这类回归就永远测不到——v0.9.15 的测试就是这么假绿的：
        // 边缘窗口摘了垫片 → timer 停了 → 状态机根本没运行 → 断言 isHand==false 恒成立。
        // 挂一个远离边缘条的活垫片，让状态机真的每 40ms 判定一次，再看它动不动。
        let decoy = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 120, height: 80),
                             styleMask: [.titled], backing: .buffered, defer: false)
        decoy.title = "clickfliptest-decoy"
        decoy.contentView = HandCursorView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        decoy.makeKeyAndOrderFront(nil)
        // 新窗口会被 AppKit 级联挪位（实测 frame.minY 从 60 漂到 122），必须钉回去；
        // 位置不对的话对照点会落到别的 App 的窗口上（covered 判定正确地不命中）。
        decoy.setFrameOrigin(NSPoint(x: 60, y: 60))
        // 协作式激活经常无视第一次 activate，多试几轮；拿不到前台后面 panel.makeKey 也会失败
        for _ in 0..<30 where !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        settle(0.3)
        check("活垫片已让状态机跑起来（ticks > 0）", HandCursorRegistry.shared.ticks > 0)

        // 正向对照：状态机链路必须是活的——指着活垫片真的变手型、移开真的回箭头。
        // 否则后面「边缘窗口不进手型」的断言可能只是「状态机没跑」的假象。
        warp(NSPoint(x: 120, y: 100)); settle(0.4)
        check("对照：指着活垫片会变手型（判定链路活着）", HandCursorRegistry.shared.isHand)
        if !HandCursorRegistry.shared.isHand {
            print("  诊断 对照帧：\(HandCursorRegistry.shared.lastTickDebug)")
            print("  " + HandCursorRegistry.shared.debugDescribe(NSEvent.mouseLocation))
            print("  诊断 decoy frame=\(decoy.frame) pad=\(decoyPadVisible(decoy))")
        }
        let bleed = EdgeDeckGeom.bleed(for: .fan)
        let colX = panel.frame.minX + EdgeDeckGeom.overshoot + bleed
        let tab0 = NSPoint(x: colX + EdgeDeckGeom.tabWidth * 0.42,
                           y: panel.frame.minY + panel.frame.height - bleed - EdgeDeckGeom.tabHeight * 0.62)
        warp(tab0); settle(0.6)
        check("对照：从活垫片移走后回了箭头", !HandCursorRegistry.shared.isHand)
        check("指着纸签：状态机不进手型", !HandCursorRegistry.shared.isHand)
        check("指着纸签：真实光标不是手型", NSCursor.current !== NSCursor.pointingHand)

        // v0.9.17 回归：面板底下压着活垫片时，指着面板也不许进手型。
        // 旧命中判定不看遮挡：垫片在别的窗口里、被 floating 面板盖住，照样判 hit——
        // 前几版测试都把对照垫片放在远离面板的地方，这条路径从来没被测到。
        let decoyUnder = NSWindow(contentRect: NSRect(x: tab0.x - 60, y: tab0.y - 40, width: 120, height: 80),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        decoyUnder.title = "clickfliptest-decoy-under"
        decoyUnder.contentView = HandCursorView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        decoyUnder.makeKeyAndOrderFront(nil)
        decoyUnder.setFrameOrigin(NSPoint(x: tab0.x - 60, y: tab0.y - 40))
        panel.orderFront(nil)   // 面板必须仍在最上（floating 层级本来就高于普通窗口，再钉一次）
        settle(0.3)
        warp(tab0); settle(0.6)
        check("面板底下压着垫片：状态机不进手型", !HandCursorRegistry.shared.isHand)
        check("面板底下压着垫片：真实光标不是手型", NSCursor.current !== NSCursor.pointingHand)

        guard let first = store.edgeNotes.first else { check("有可抽的便签", false); exit(1) }
        let hand0 = HandCursorRegistry.shared.handSwitches
        let arrow0 = HandCursorRegistry.shared.arrowSwitches
        let reassert0 = HandCursorRegistry.shared.reasserts

        // 真实按下的那一下（CGEvent 动物理光标 + 本地事件走监视器）
        cg(.leftMouseDown, tab0); postLocal(.leftMouseDown, tab0); pump()
        settle(0.02)
        ctl.pull(first.id)

        // 点击 + 窗口动画 + 视图树重建全程，手型一次都不该出现
        var handFrames = 0
        let frames = 40
        for i in 0..<frames {
            let jitter = CGFloat((i % 5) - 2) * 1.2       // ±2.4pt 手抖
            cg(.mouseMoved, tab0, jitter)
            postLocal(.mouseMoved, NSPoint(x: tab0.x + jitter, y: tab0.y))
            pump()
            settle(0.012)
            if HandCursorRegistry.shared.isHand { handFrames += 1 }
            if NSCursor.current === NSCursor.pointingHand { handFrames += 1 }
            if i == frames / 2 {
                cg(.leftMouseUp, tab0); postLocal(.leftMouseUp, tab0); pump()
            }
        }
        let handDelta = HandCursorRegistry.shared.handSwitches - hand0
        let arrowDelta = HandCursorRegistry.shared.arrowSwitches - arrow0
        let reassertDelta = HandCursorRegistry.shared.reasserts - reassert0
        print("  诊断 \(frames) 帧：出现手型 \(handFrames) 帧次，"
              + "handSwitches +\(handDelta)，arrowSwitches +\(arrowDelta)，"
              + "手型重申 +\(reassertDelta)，NSApp.isActive=\(NSApp.isActive)")
        check("点击抽出全程状态机与真实光标都不进手型（实得 \(handFrames) 帧次）", handFrames == 0)
        check("全程没有切过手型（实得 \(handDelta) 次）", handDelta == 0)
        check("全程没有切过箭头（实得 \(arrowDelta) 次）", arrowDelta == 0)
        // reassert 只在 isHand 为真时才计数；它涨了就说明状态机曾经以为是手型
        check("全程没有重申过手型（实得 \(reassertDelta) 次）", reassertDelta == 0)
        check("抽出态建立（面板成为 key）", panel.isKeyWindow)

        // 收尾：收起 + 移开，状态机仍不该沾手型
        ctl.collapse()
        settle(0.4)
        warp(NSPoint(x: 200, y: 200))
        settle(0.5)
        check("移开后仍不是手型", !HandCursorRegistry.shared.isHand)

        decoy.orderOut(nil)
        decoyUnder.orderOut(nil)
        warp(originalPoint)
        print(failures == 0 ? "clickfliptest 全部通过" : "clickfliptest \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 一键复制（v0.9.18）：文字 + 图片一起进剪贴板，锁定便签拒绝复制。
// 用独立命名的剪贴板，不污染用户正在用的那块。
if args.contains("--copytest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "✓ \(name)" : "✗ \(name)\(detail.isEmpty ? "" : "  ← \(detail)")")
            if !ok { failures += 1 }
        }
        let pb = NSPasteboard(name: NSPasteboard.Name("stickyside-copytest"))

        // 纯文字便签
        var n1 = Note(wallID: UUID())
        n1.text = "一键复制测试文字"
        let r1 = NoteCopy.copy(n1, to: pb)
        check("纯文字：结果为 textOnly", r1 == .textOnly)
        check("纯文字：剪贴板里是原文", pb.string(forType: .string) == "一键复制测试文字")

        // 图文便签：造一张小图存进 ImageStore，再挂到便签上
        let img = NSImage(size: NSSize(width: 8, height: 8))
        img.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        img.unlockFocus()
        if let saved = ImageStore.save(img) {
            var n2 = Note(wallID: UUID())
            n2.text = "图文便签"
            n2.image = saved
            let r2 = NoteCopy.copy(n2, to: pb)
            check("图文：结果为 textAndImage", r2 == .textAndImage)
            check("图文：纯文本表示在", pb.string(forType: .string) == "图文便签")
            check("图文：PNG 表示在", (pb.data(forType: .png)?.count ?? 0) > 0)
            check("图文：RTFD 表示在", (pb.data(forType: .rtfd)?.count ?? 0) > 0)
            ImageStore.delete(saved)
        } else {
            check("图文：测试图片存入 ImageStore", false)
        }

        // 纯图片便签（旧「复制文字」对它无能为力）
        if let saved = ImageStore.save(img) {
            var n3 = Note(wallID: UUID())
            n3.image = saved
            let r3 = NoteCopy.copy(n3, to: pb)
            check("纯图片：结果为 imageOnly", r3 == .imageOnly)
            check("纯图片：PNG 表示在", (pb.data(forType: .png)?.count ?? 0) > 0)
            ImageStore.delete(saved)
        } else {
            check("纯图片：测试图片存入 ImageStore", false)
        }

        // 锁定便签：拒绝复制，且不许动剪贴板原有内容
        pb.clearContents()
        pb.setString("哨兵", forType: .string)
        var n4 = Note(wallID: UUID())
        n4.text = "密文占位"
        n4.isLocked = true
        let r4 = NoteCopy.copy(n4, to: pb)
        check("锁定：结果为 nothing", r4 == .nothing)
        check("锁定：剪贴板未被改动", pb.string(forType: .string) == "哨兵")

        print(failures == 0 ? "copytest 全部通过" : "copytest \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 手型光标：SwiftUI 按钮默认是箭头，统一给可点击区域注册 pointingHand cursor rect。
// 断言覆盖「注册生效 / 点击穿透 / 输入框仍是 I 形 / 各窗口都有覆盖」。
if args.contains("--hovertest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        ScrollChrome.startWatching()

        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }
        func collect(_ v: NSView?, into out: inout [HandCursorView]) {
            guard let v else { return }
            if let h = v as? HandCursorView { out.append(h) }
            for s in v.subviews { collect(s, into: &out) }
        }
        func screenHeight() -> CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
        /// CG 全局坐标原点在主屏左上，NSEvent / NSWindow 在左下，必须翻转 Y
        func warp(_ p: NSPoint) {
            CGWarpMouseCursorPosition(CGPoint(x: p.x, y: screenHeight() - p.y))
        }
        func handNow() -> Bool { NSCursor.current === NSCursor.pointingHand }

        let originalPointer = NSEvent.mouseLocation

        let store = AppStore.demo()
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                           styleMask: [.titled, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.contentView = NSHostingView(rootView:
            WallView().environmentObject(store).frame(width: 1100, height: 760))
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        var steps: [(String, NSPoint, Bool)] = []
        var index = 0

        func finish() {
            warp(originalPointer)
            print(failures == 0 ? "hovertest 全部通过" : "hovertest \(failures) 项失败")
            exit(failures == 0 ? 0 : 1)
        }

        func runNext() {
            guard index < steps.count else { finish(); return }
            let (name, p, expectHand) = steps[index]
            index += 1
            warp(p)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let isHand = handNow()
                check("\(name) → \(expectHand ? "手型" : "非手型")", isHand == expectHand)
                if isHand != expectHand {
                    print("  诊断 该帧：\(HandCursorRegistry.shared.lastTickDebug)")
                    print("  " + HandCursorRegistry.shared.debugDescribe(NSEvent.mouseLocation))
                }
                runNext()
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            check("测试进程为前台 App", NSApp.isActive)
            check("主窗口拿到 key", win.isKeyWindow)

            var hands: [HandCursorView] = []
            collect(win.contentView, into: &hands)
            check("主窗口不安装自订手型区域", hands.isEmpty)

            if let tv = findView(NSTextView.self, in: win.contentView) {
                let sr = win.convertToScreen(tv.convert(tv.bounds, to: nil))
                steps.append(("悬停输入框保持 I 形", NSPoint(x: sr.midX, y: sr.midY), false))
            } else {
                check("找到主界面输入框", false)
            }

            let contentFrame = win.contentLayoutRect
            let blank = win.convertPoint(toScreen: NSPoint(x: contentFrame.minX + 6,
                                                           y: contentFrame.minY + 6))
            steps.append(("悬停窗口边缘", blank, false))

            runNext()
        }

        NSApp.run()
    }
}

// 便签墙列数：默认 3 列（两列时卡片被拉到 ~450pt，太宽），
// 窄窗口逐级降级、拉到超宽才允许第 4 列
if args.contains("--gridtest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }

        // ① 各档窗口宽度（内容区 = 窗口宽 - 左右各 26pt 内边距）
        let cases: [(String, CGFloat, Int)] = [
            ("极窄 400", 400 - 52, 1),
            ("最小窗口 720", 720 - 52, 2),
            ("当前窗口 960", 960 - 52, 3),
            ("默认窗口 1180", 1180 - 52, 3),
            ("宽窗口 1300", 1300 - 52, 3),
            ("超宽 1400", 1400 - 52, 4),
        ]
        for (name, w, want) in cases {
            let got = MasonryLayout.columnCount(width: w)
            check("\(name)pt → \(want) 列（实得 \(got)）", got == want)
        }
        check("宽度 .infinity 不崩溃且兜底 1 列",
              MasonryLayout.columnCount(width: .infinity) == 1)
        check("宽度 0 兜底 1 列", MasonryLayout.columnCount(width: 0) == 1)

        // ② 真正走一遍 SwiftUI Layout 的 placeSubviews，验证落点而不只是数学函数
        let recorder = LayoutFrameRecorder()
        let probeWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700),
                                styleMask: [.titled], backing: .buffered, defer: false)
        probeWin.makeKeyAndOrderFront(nil)
        func layout(width w: CGFloat) -> [CGRect] {
            recorder.frames = []
            var probe = MasonryLayout()
            probe.onLayout = { rects in recorder.frames = rects }
            let host = NSHostingView(rootView:
                probe {
                    ForEach(0..<7, id: \.self) { i in
                        Color.clear.frame(height: 100 + CGFloat(i % 3) * 24)
                    }
                }
                .frame(width: w, height: 700))
            host.frame = NSRect(x: 0, y: 0, width: w, height: 700)
            probeWin.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            return recorder.frames
        }
        func verify(_ name: String, _ w: CGFloat, _ want: Int) {
            let frames = layout(width: w)
            let xs = Array(Set(frames.map { $0.minX.rounded() })).sorted()
            let cw = (w - CGFloat(want - 1) * 16) / CGFloat(want)
            check("\(name)：7 张卡片全部落位", frames.count == 7)
            check("\(name)：实际 \(xs.count) 列（期望 \(want)）", xs.count == want)
            check("\(name)：列宽均为 \(Int(cw))pt",
                  !frames.isEmpty && frames.allSatisfy { abs($0.width - cw) < 0.6 })
            if xs.count > 1 {
                check("\(name)：列间距 = 16pt",
                      abs((xs[1] - xs[0]) - (cw + 16)) < 0.6)
            }
            var noOverlap = true
            for x in xs {
                let col = frames.filter { abs($0.minX.rounded() - x) < 0.6 }
                    .sorted { $0.minY < $1.minY }
                for i in 1..<col.count where col[i].minY < col[i - 1].maxY - 0.6 {
                    noOverlap = false
                }
            }
            check("\(name)：同列卡片不重叠", noOverlap)
        }
        verify("当前窗口 960", 960 - 52, 3)
        verify("默认窗口 1180", 1180 - 52, 3)
        verify("最小窗口 720", 720 - 52, 2)
        verify("超宽 1400", 1400 - 52, 4)
        probeWin.close()

        // ③ 真实主窗口截图，供人工 review 卡片尺寸与整体密度
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: "shots", isDirectory: true), withIntermediateDirectories: true)
        let store = AppStore.demo()
        // 用户数据里有「横幅文字图」这种便签：列变窄后最容易被 fill 裁掉两端，
        // 造一张带左右标记的图专门核对
        let banner = NSImage(size: NSSize(width: 600, height: 220))
        banner.lockFocus()
        NSColor(calibratedWhite: 0.97, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 600, height: 220).fill()
        NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
        NSRect(x: 30, y: 92, width: 88, height: 88).fill()
        NSRect(x: 150, y: 88, width: 400, height: 76).fill()
        NSRect(x: 566, y: 100, width: 22, height: 60).fill()   // 右端标记
        banner.unlockFocus()
        let bannerImage = ImageStore.save(banner)
        if let bannerImage {
            check("图片便签加入演示数据",
                  store.add(text: "图片宽度回归", paper: .cream, tag: "资料",
                            image: bannerImage) != nil)
        }
        func wallShot(_ width: CGFloat, _ name: String, dark: Bool = false) {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 820),
                             styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            if dark { w.appearance = NSAppearance(named: .darkAqua) }
            w.contentView = NSHostingView(rootView:
                WallView().environmentObject(store)
                    .frame(width: width, height: 820))
            w.center()
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-l", "\(w.windowNumber)", "shots/\(name).png"]
            try? p.run()
            p.waitUntilExit()
            w.close()
        }
        wallShot(960, "grid-960")
        wallShot(1180, "grid-1180")
        wallShot(960, "grid-960-dark", dark: true)
        if let bannerImage {
            ThumbCache.shared.evict(bannerImage)
            ImageStore.delete(bannerImage)
        }
        check("三档真实主窗口截图已生成",
              ["grid-960", "grid-1180", "grid-960-dark"].allSatisfy {
                  FileManager.default.fileExists(atPath: "shots/\($0).png")
              })

        print(failures == 0 ? "gridtest 全部通过" : "gridtest \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

if args.contains("--walltest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        ScrollChrome.startWatching()
        let store = AppStore.demo()
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                           styleMask: [.titled, .closable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.title = "随手贴"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        let dark = args.contains("dark")
        if dark { win.appearance = NSAppearance(named: .darkAqua) }
        win.contentView = NSHostingView(rootView:
            WallView().environmentObject(store)
                .frame(width: 1100, height: 760))
        // 命令行二进制没有 App 激活流程，窗口永远拿不到 key 身份；
        // 这里故意不挂 AppContext.wallWindow：两边都是 nil 时 ⌘↩ 的窗口守卫才放行，
        // 这样仍能端到端验证「键入 → binding → store → 清空」这条链路。
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(1.4))

        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: "shots", isDirectory: true), withIntermediateDirectories: true)
        func shot(_ name: String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-l", "\(win.windowNumber)", "shots/\(name).png"]
            try? p.run()
            p.waitUntilExit()
        }
        shot(dark ? "wall-placeholder-dark" : "wall-placeholder")

        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }
        let tv = findView(NSTextView.self, in: win.contentView)
        let holder = findView(EditorPlaceholderView.self, in: win.contentView)
        check("真实主界面挂载了自托管文本框", tv != nil)
        check("真实主界面挂载了原生占位", holder != nil)
        if let tv, let holder {
            check("真实主界面空输入：占位可见", !holder.hasContent)
            tv.setMarkedText("ni'hao", selectedRange: NSRange(location: 6, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            check("真实主界面组合输入：拼音没被删", tv.string == "ni'hao")
            check("真实主界面组合输入：占位已收起", holder.hasContent)
            shot(dark ? "wall-ime-dark" : "wall-ime")

            // 端到端：清空组合文本 → 真的键入 → ⌘↩ → 便签落盘 → 草稿清空
            tv.string = ""
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let before = store.notes.filter { $0.deletedAt == nil }.count
            tv.insertText("输入法回归测试", replacementRange: NSRange(location: 0, length: 0))
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                         modifierFlags: [.command],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: win.windowNumber, context: nil,
                                         characters: "\r", charactersIgnoringModifiers: "\r",
                                         isARepeat: false, keyCode: 36) {
                // 直接走 sendEvent：postEvent 只是排队，RunLoop.main.run 不保证抽走它
                NSApp.sendEvent(ev)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let after = store.notes.filter { $0.deletedAt == nil }.count
            check("★ ⌘↩ 把键入内容真的存成了一张便签", after == before + 1)
            check("★ 保存后输入框被清空", tv.string.isEmpty)
            check("★ 保存后占位重新出现", !holder.hasContent)
        }
        print(failures == 0 ? "walltest 全部通过" : "walltest \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 原生占位与 SwiftUI Text 的像素对齐 / 可见性：
// 没有 TextEditor 时占位恒定可见，把它（红）和 SwiftUI Text（半透明蓝）
// 放在同一位置叠一起，对齐就是紫色，错位就会看到红色毛边。
if args.contains("--placeholdertest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 130),
                           styleMask: [.titled], backing: .buffered, defer: false)
        win.contentView = NSHostingView(rootView:
            ZStack(alignment: .topLeading) {
                EditorPlaceholder(text: "记下点什么…", color: .red, fontSize: 16)
                    .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60,
                           alignment: .topLeading)
                Text("记下点什么…")
                    .font(.ui(16))
                    .foregroundStyle(Color.blue.opacity(0.55))
                    .offset(x: EditorMetrics.textOrigin.width, y: EditorMetrics.textOrigin.height)
            }
            .padding(20)
            .frame(width: 460, height: 130, alignment: .topLeading)
            .background(Color.white)
        )
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))

        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: "shots", isDirectory: true), withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-l", "\(win.windowNumber)", "shots/placeholder-align.png"]
        try? p.run()
        p.waitUntilExit()
        print("placeholder-align.png written; origin=\(EditorMetrics.textOrigin)")
        exit(0)
    }
}

// 图片链路：剪贴板 → 落盘 → 纯图片便签 → 卡片/详情页读回 → 删除时清理
if args.contains("--imagetest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("stickyside-imagetest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Paths.overrideRoot = root
        func cleanup() {
            Paths.overrideRoot = nil
            try? FileManager.default.removeItem(at: root)
        }

        // 造一张 320×200 的纯色图
        let img = NSImage(size: NSSize(width: 320, height: 200))
        img.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: 320, height: 200).fill()
        NSColor.white.setFill()
        NSRect(x: 40, y: 40, width: 120, height: 120).fill()
        img.unlockFocus()

        // ① 剪贴板识别
        let pb = NSPasteboard(name: NSPasteboard.Name("stickyside-imagetest"))
        pb.clearContents()
        _ = pb.writeObjects([img])
        check("剪贴板里放图 → 能识别", ImageStore.pasteboardHasImage(pb))
        check("剪贴板里放图 → 能取出", ImageStore.imageFromPasteboard(pb) != nil)

        pb.clearContents()
        pb.setString("只是一段文字", forType: .string)
        check("剪贴板里只有文字 → 不误判为图片", !ImageStore.pasteboardHasImage(pb))

        // 访达里「复制一个 png 文件」：剪贴板里是 fileURL，不是位图。
        // 这是用户最容易走的一条路，漏判就会把路径当文本插进输入框。
        let tmpPNG = root.appendingPathComponent("clip-source.png")
        if let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: tmpPNG)
        }
        pb.clearContents()
        _ = pb.writeObjects([tmpPNG as NSURL])
        check("复制图片文件 → 能识别为图片", ImageStore.pasteboardHasImage(pb))
        check("复制图片文件 → 能取出图片", ImageStore.imageFromPasteboard(pb) != nil)

        // 复制一个非图片文件，不能被误判
        let tmpTXT = root.appendingPathComponent("note.txt")
        try? "hello".data(using: .utf8)?.write(to: tmpTXT)
        pb.clearContents()
        _ = pb.writeObjects([tmpTXT as NSURL])
        check("复制普通文件 → 不误判为图片", !ImageStore.pasteboardHasImage(pb))

        // ⌘V 的接管判断（handler 用的就是这一个函数）
        check("⌘V 接管：普通文件 → 不接管", ComposerPaste.image(pb) == nil)   // 此刻剪贴板是 txt
        pb.clearContents()
        _ = pb.writeObjects([tmpPNG as NSURL])
        check("⌘V 接管：图片文件 → 接管", ComposerPaste.image(pb) != nil)
        pb.clearContents()
        _ = pb.writeObjects([img])
        check("⌘V 接管：位图 → 接管", ComposerPaste.image(pb) != nil)
        pb.clearContents()
        pb.setString("只是文字", forType: .string)
        check("⌘V 接管：纯文本 → 不接管（让 TextEditor 正常粘字）", ComposerPaste.image(pb) == nil)

        // ② 落盘
        guard let saved = ImageStore.save(img) else {
            check("图片落盘", false)
            cleanup(); exit(1)
        }
        check("主图文件已写入",
              FileManager.default.fileExists(atPath: ImageStore.url(saved.fileName, thumb: false).path))
        check("缩略图已写入",
              FileManager.default.fileExists(atPath: ImageStore.url(saved.thumbName, thumb: true).path))
        check("记住像素尺寸", saved.pixelWidth > 0 && saved.pixelHeight > 0)

        // ③ 纯图片便签（用户最常干的事：只粘一张图不写字）
        let store = AppStore.demo()
        let before = store.notes.count
        let note = store.add(text: "", paper: .cream, tag: "灵感", image: saved)
        check("空文字 + 图片也能建便签", note != nil && store.notes.count == before + 1)
        check("便签带上了图片引用", note?.image?.fileName == saved.fileName)
        if let ni = note?.image {
            check("卡片缩略图能读回", ThumbCache.shared.image(ni) != nil)
            check("详情页大图能读回", ThumbCache.shared.full(ni) != nil)
        }

        // ④ 彻底删除要连图片文件一起清
        if let id = note?.id {
            store.delete(id)
            store.deleteForever(id)
            check("彻底删除后主图文件已清理",
                  !FileManager.default.fileExists(atPath: ImageStore.url(saved.fileName, thumb: false).path))
        }

        cleanup()
        print(failures == 0 ? "全部通过" : "\(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

// 占位文案与光标对齐：把「光标顶部 / 占位文字顶部」量出来，别靠肉眼调 padding
if args.contains("--cursortest") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)

        // 面板不是 key 时画不出插入点，所以改用「文字对文字」：
        // TextEditor 里的字染红、占位染蓝，同内容叠在一起。对齐就重合，
        // 错位就会看到红色和蓝色分成上下两层，量一下差值就是 padding 该调多少。
        final class TBuf: ObservableObject { @Published var s = "记下点什么…" }
        let buf = TBuf()
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
                           styleMask: [.titled], backing: .buffered, defer: false)
        win.title = "cursor"
        win.contentView = NSHostingView(rootView:
            ZStack(alignment: .topLeading) {
                Text("记下点什么…")
                    .font(.ui(16))
                    .foregroundStyle(Color.blue)
                    .offset(x: EditorMetrics.textOrigin.width, y: EditorMetrics.textOrigin.height)
                PlainTextEditor(text: buf.bind(\.s), fontSize: 16, ink: .red)
                    .frame(height: 76)
            }
            .padding(16)
            .frame(width: 420, height: 120, alignment: .topLeading)
            .background(Color.white)
        )
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))

        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: "shots", isDirectory: true), withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-l", "\(win.windowNumber)", "shots/cursor.png"]
        try? p.run()
        p.waitUntilExit()
        print("cursortest origin=\(EditorMetrics.textOrigin)")
        exit(0)
    }
}

// 自检：锁定 / 加密（全套在临时目录里跑，绝不碰真实存档）
if args.contains("--locktest") { SelfTests.runLockTest() }

// 自检：纯逻辑（清单解析、时间显示、存档往返）
if args.contains("--selftest") { SelfTests.runSelfTest() }

// 端到端：菜单栏「设置…」→ 通知 → 墙窗口弹设置 sheet。
// 不模拟点击（那要辅助功能授权），而是调菜单项自己绑的那个方法，
// 走完「立旗子 → bringWallToFront → post → onReceive」整条链路。
if args.contains("--settingsfrommenu") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)

        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }
        func settle(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

        let store = AppStore.demo()
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                           styleMask: [.titled, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.title = "随手贴"
        win.titlebarAppearsTransparent = true
        win.contentView = NSHostingView(rootView:
            WallView().environmentObject(store).frame(width: 1000, height: 720))
        AppContext.shared.wallWindow = win
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settle(1.5)
        check("墙窗口已上屏", win.isVisible)
        check("点菜单项前没有设置 sheet", win.attachedSheet == nil)

        // 这就是菜单里「设置…」绑的方法，一分不差
        AppDelegate().openPreferences()
        settle(1.2)
        check("点「设置…」后设置 sheet 挂上了", win.attachedSheet != nil)

        let wallBytes = WallInteractionChecks.shot(win, "/tmp/sfm-wall.png")
        check("墙窗口截图非空（\(wallBytes / 1024) KB）", wallBytes > 10_000)
        if let sheet = win.attachedSheet {
            func settingsScrollView(in view: NSView) -> NSScrollView? {
                if let scrollView = view as? NSScrollView, scrollView.hasVerticalScroller {
                    return scrollView
                }
                return view.subviews.lazy.compactMap { settingsScrollView(in: $0) }.first
            }
            if let contentView = sheet.contentView, let scrollView = settingsScrollView(in: contentView) {
                let viewport = contentView.convert(scrollView.contentView.bounds, from: scrollView.contentView)
                let leading = viewport.minX - contentView.bounds.minX
                let trailing = contentView.bounds.maxX - viewport.maxX
                check("设置滚动区域占满窗口宽度（左 \(leading) pt，右 \(trailing) pt）",
                      abs(leading) < 0.5 && abs(trailing) < 0.5)
                let clip = scrollView.contentView
                let start = clip.bounds.origin
                clip.scroll(to: NSPoint(x: start.x, y: start.y + 100))
                check("设置正文可以向下滚动", clip.bounds.origin.y > start.y)
                clip.scroll(to: start)
                scrollView.reflectScrolledClipView(clip)
                settle(0.2)
            } else {
                check("设置 sheet 有可见滚动指示器的滚动区域", false)
            }
            let sheetBytes = WallInteractionChecks.shot(sheet, "/tmp/sfm-sheet.png")
            print("  诊断 设置 sheet 窗口 #\(sheet.windowNumber)，截图 \(sheetBytes / 1024) KB")
            check("设置 sheet 截图非空（\(sheetBytes / 1024) KB）", sheetBytes > 10_000)
        } else {
            check("存在设置 sheet 窗口", false)
        }

        AppContext.shared.pendingOpenSettings = false
        print(failures == 0 ? "settingsfrommenu 全部通过" : "settingsfrommenu \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}

StickySideApp.main()
