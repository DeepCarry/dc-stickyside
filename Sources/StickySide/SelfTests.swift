import AppKit
import SwiftUI
import Carbon.HIToolbox

/// 自检套件（0.3.22 从 main.swift 抽出；0.3.23 补 5 条新断言 7–11）：main.swift 是顶层代码文件，单文件超 GitHub API
/// 128KB 上限走不了推送；抽成普通文件后 main.swift 只留两行分发，重新低于上限。
/// 块体逐字搬入，只去一层缩进；断言、exit() 行为一律不动。
/// 以后新增断言一律写进这里，不再往 main.swift 里加。
enum SelfTests {
    /// --locktest 块全文（原 main.swift），逐字搬入。
    static func runLockTest() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            var failures = 0
            func check(_ name: String, _ ok: Bool) {
                print(ok ? "✓ \(name)" : "✗ \(name)")
                if !ok { failures += 1 }
            }

            // 所有落盘都改到临时目录：密钥、存档、图片
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("stickyside-locktest-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            Paths.overrideRoot = root
            func cleanup() {
                // 先放空 0.5s：防抖保存（350ms）可能还挂着——必须在 overrideRoot
                // 仍指着临时目录时让它落完盘，否则它会在 restore 之后写到真实存档。
                // （Task 7：与 main.swift --desktoptest 的 I1 修复同形，纵深防御。
                //  本块本是潜伏问题而非 live 漏洞——cleanup() 后紧跟 exit()，
                //  进程在 350ms 防抖到期前就已结束，挂起的保存来不及执行。）
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                Paths.overrideRoot = nil
                try? FileManager.default.removeItem(at: root)
            }

            // MARK: 密钥
            let v1 = Vault(persistent: true)
            check("主密钥已生成（指纹 \(v1.keyID)）", v1.keyID.count == 12)

            let attrs = try? FileManager.default.attributesOfItem(atPath: Vault.keyURL.path)
            let mode = (attrs?[.posixPermissions] as? NSNumber)?.intValue ?? 0
            check("密钥文件权限 0600", mode & 0o777 == 0o600)

            let excluded = (try? Vault.keyURL.resourceValues(forKeys: [.isExcludedFromBackupKey]))?
                .isExcludedFromBackup ?? false
            check("密钥文件排除出备份", excluded)

            let v2 = Vault(persistent: true)
            check("重新启动读到同一把密钥", v2.keyID == v1.keyID)

            // MARK: 密文往返
            let secret = "客户报价底线 18 万"
            let sealed = try! v1.seal(LockedPayload(text: secret), aad: "note-a")
            check("密文里不含明文", !sealed.contains("18 万") && !sealed.contains(secret))
            let plain = try! v1.open(sealed, as: LockedPayload.self, aad: "note-a")
            check("解密还原原文", plain.text == secret)

            var tampered = Array(sealed)
            tampered[tampered.count - 2] = tampered[tampered.count - 2] == "A" ? "B" : "A"
            check("密文被改一个字符就解不开", (try? v1.open(String(tampered), as: LockedPayload.self, aad: "note-a")) == nil)
            check("换一张便签的 id 解不开（AAD 绑定）",
                  (try? v1.open(sealed, as: LockedPayload.self, aad: "note-b")) == nil)

            // MARK: 锁 / 解锁
            let store = AppStore()
            store.authenticator = TestAuthenticator(allow: false)
            let note = store.add(text: secret, paper: .blue, tag: "资料")!
            check("普通便签在磁盘上是明文", (try? String(contentsOf: Paths.storeFile, encoding: .utf8))?.contains(secret) == true)

            let editBefore = store.notes.first { $0.id == note.id }!.updatedAt
            check("锁定成功", store.lock(note.id))
            var n = store.notes.first { $0.id == note.id }!
            check("锁定后正文清空", n.text.isEmpty)
            check("锁定后留下密文", n.lockPayload != nil)
            check("锁定后标记 lockedAt", n.lockedAt != nil)
            check("锁定不算编辑（最近编辑时间不动）", n.updatedAt == editBefore)

            let disk = (try? String(contentsOf: Paths.storeFile, encoding: .utf8)) ?? ""
            check("存档里没有明文", !disk.contains(secret))
            check("存档里有 lockPayload", disk.contains("lockPayload"))
            let keyB64 = (try? Data(contentsOf: Vault.keyURL))?.base64EncodedString() ?? ""
            check("存档里没有主密钥", !keyB64.isEmpty && !disk.contains(keyB64))
            check("锁定便签不进入关键词搜索", { store.searchText = "18 万"; return store.visibleNotes.isEmpty }())

            var denied: Bool? = nil
            store.unlock(note.id) { denied = $0 }
            check("拒绝验证时解锁失败", denied == false)
            check("拒绝验证后仍是密文", store.notes.first { $0.id == note.id }?.isLocked == true)

            store.authenticator = TestAuthenticator(allow: true)
            var opened: Bool? = nil
            store.unlock(note.id) { opened = $0 }
            n = store.notes.first { $0.id == note.id }!
            check("通过验证后解锁成功", opened == true)
            check("解锁后原文还原", n.text == secret && !n.isLocked)
            check("解锁后清掉密文", n.lockPayload == nil)
            check("解锁后重新进入搜索", { store.searchText = "18 万"; return store.visibleNotes.count == 1 }())

            store.relockSessionNotes()
            n = store.notes.first { $0.id == note.id }!
            check("退出时自动重新锁上", n.isLocked && n.text.isEmpty)
            let disk2 = (try? String(contentsOf: Paths.storeFile, encoding: .utf8)) ?? ""
            check("重新锁定后存档又只剩密文", !disk2.contains(secret))

            // MARK: 图片
            func makeImage(_ w: Int, _ h: Int) -> NSImage {
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                           isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSColor.systemPink.setFill()
                NSRect(x: 0, y: 0, width: w, height: h).fill()
                NSGraphicsContext.restoreGraphicsState()
                let img = NSImage(size: NSSize(width: w, height: h))
                img.addRepresentation(rep)
                return img
            }

            store.searchText = ""
            let shot = ImageStore.save(makeImage(320, 200))!
            let photo = store.add(text: "", paper: .mint, tag: "资料", image: shot)!
            check("带图便签锁定成功", store.lock(photo.id))
            check("图片被标记为密文", store.notes.first { $0.id == photo.id }?.image?.isEncrypted == true)
            check("图片文件已无法当作图片打开",
                  NSImage(contentsOf: ImageStore.url(shot.fileName, thumb: false)) == nil)
            check("缩略图也一起加密",
                  NSImage(contentsOf: ImageStore.url(shot.thumbName, thumb: true)) == nil)

            var photoOpen: Bool? = nil
            store.unlock(photo.id) { photoOpen = $0 }
            let restored = NSImage(contentsOf: ImageStore.url(shot.fileName, thumb: false))
            check("解锁后图片恢复可读", photoOpen == true && restored != nil)
            check("图片像素尺寸不变", restored.map { Int($0.size.width) == 320 } == true)

            // MARK: 旧存档迁移（以前只有遮罩，正文明文）
            let legacy = Note(wallID: store.walls[0].id, text: "旧版假锁的明文", paper: .pink, tag: "资料", isLocked: true)
            let archive = Archive(notes: [legacy], walls: store.walls, didSeed: true, keyID: v1.keyID)
            try? JSONEncoder.archive.encode(archive).write(to: Paths.storeFile, options: .atomic)
            check("迁移前存档里是明文", ((try? String(contentsOf: Paths.storeFile, encoding: .utf8)) ?? "").contains("旧版假锁的明文"))

            let migrated = AppStore()
            migrated.authenticator = TestAuthenticator(allow: true)
            let ln = migrated.notes.first { $0.id == legacy.id }!
            check("旧「假锁」被补成真加密", ln.isLocked && ln.text.isEmpty && ln.lockPayload != nil)
            check("迁移后存档里没有明文", !((try? String(contentsOf: Paths.storeFile, encoding: .utf8)) ?? "").contains("旧版假锁的明文"))
            var legacyOpen: Bool? = nil
            migrated.unlock(legacy.id) { legacyOpen = $0 }
            check("迁移后的便签仍能解锁", legacyOpen == true && migrated.notes.first { $0.id == legacy.id }?.text == "旧版假锁的明文")

            // MARK: 密钥换了要报警，而不是静默打不开
            let stale = Archive(notes: [legacy], walls: store.walls, didSeed: true, keyID: "000000000000")
            try? JSONEncoder.archive.encode(stale).write(to: Paths.storeFile, options: .atomic)
            check("密钥指纹不一致时报警", AppStore().keyStale)

            print("解锁凭证：\(BiometricGate.availability.title)")
            print(failures == 0 ? "全部通过" : "\(failures) 项失败")
            cleanup()
            exit(failures == 0 ? 0 : 1)
        }
    }

    /// --selftest 块全文（原 main.swift，含 0.3.21 的 6 条断言与 0.3.23 的 5 条新断言），逐字搬入。
    static func runSelfTest() {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "✓ \(name)" : "✗ \(name)")
            if !ok { failures += 1 }
        }

        let src = "周五前要处理的三件事\n- [x] 给设计稿加标注\n- [ ] 改完原型里的三段文案"
        let items = Checklist.parse(src)
        check("清单识别出 2 项", items.count == 2)
        check("第一项已完成", items.first?.done == true)
        check("第二项未完成", items.last?.done == false)
        check("勾选文本正确", items.first?.text == "给设计稿加标注")

        let toggled = Checklist.toggle(src, itemID: 1)
        check("勾选后写回正文", toggled.contains("- [x] 改完原型里的三段文案"))
        let untoggled = Checklist.toggle(toggled, itemID: 0)
        check("取消勾选写回", untoggled.contains("- [ ] 给设计稿加标注"))

        check("输入 - 自动补成勾选框", Checklist.autoComplete("- ") == "- [ ] ")
        check("普通文本不被改写", Checklist.autoComplete("abc") == "abc")

        let now = Date()
        check("今天显示时分", TimeLabel.card(now, now: now).hasPrefix("今天"))
        check("3 天前显示天数", TimeLabel.card(now.addingTimeInterval(-3 * 86400), now: now) == "3 天前")

        let n = Note(wallID: UUID(), text: src, paper: .mint, tag: "待办")
        let enc = try! JSONEncoder.archive.encode(n)
        let dec = try! JSONDecoder.archive.decode(Note.self, from: enc)
        check("存档往返字段一致", dec.id == n.id && dec.text == n.text && dec.paper == n.paper)
        check("创建时间保真", abs(dec.createdAt.timeIntervalSince(n.createdAt)) < 1)

        // 主题：两套色值必须真的不同，层次差要肉眼可见，正文对比度要够。
        // 这些是「深色不能一团黑」的量化版本，靠肉眼每次看截图太不可靠。
        func srgb(_ c: Color, dark: Bool) -> (r: Double, g: Double, b: Double) {
            let app = NSAppearance(named: dark ? .darkAqua : .aqua)!
            var out = (0.0, 0.0, 0.0)
            app.performAsCurrentDrawingAppearance {
                let ns = NSColor(c).usingColorSpace(.sRGB) ?? .black
                out = (Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
            }
            return out
        }
        func luma(_ c: (r: Double, g: Double, b: Double)) -> Double {
            0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        }
        // 对比度必须按 WCAG 的线性化相对亮度算，直接拿 gamma 空间的通道值算会低估
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func relLuma(_ c: (r: Double, g: Double, b: Double)) -> Double {
            0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
        }
        func contrast(_ a: (r: Double, g: Double, b: Double),
                      _ b: (r: Double, g: Double, b: Double)) -> Double {
            let la = relLuma(a), lb = relLuma(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }

        let bgD = srgb(T.bg, dark: true), bgL = srgb(T.bg, dark: false)
        let panelD = srgb(T.panel, dark: true), panelL = srgb(T.panel, dark: false)
        let textD = srgb(T.text, dark: true), textL = srgb(T.text, dark: false)

        check("浅色与深色画布不是同一个色", abs(luma(bgL) - luma(bgD)) > 0.5)
        check("深色画布不是纯黑（L > 0.10）", luma(bgD) > 0.10)
        check("深色顶栏比画布亮（至少 0.03）", luma(panelD) - luma(bgD) >= 0.03)
        check("浅色顶栏比画布暗（米灰顶栏 / 白画布）", luma(bgL) - luma(panelL) > 0.02)
        check("深色正文对比度 ≥ 7", contrast(textD, bgD) >= 7)
        check("浅色正文对比度 ≥ 7", contrast(textL, bgL) >= 7)
        check("深色正文比画布亮", luma(textD) > luma(bgD))
        check("浅色正文比画布暗", luma(textL) < luma(bgL))
        // 使用实际透明度合成。只比较 RGB 会误把接近透明的黑/白字判为高对比。
        typealias RGB = (r: Double, g: Double, b: Double)
        func composite(_ c: Color, over base: RGB, dark: Bool) -> RGB {
            let fg = srgb(c, dark: dark)
            var alpha = 0.0
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                alpha = Double(NSColor(c).alphaComponent)
            }
            return (fg.r * alpha + base.r * (1 - alpha), fg.g * alpha + base.g * (1 - alpha),
                    fg.b * alpha + base.b * (1 - alpha))
        }
        for dark in [false, true] {
            let mode = dark ? "深色" : "浅色"
            let bg = dark ? bgD : bgL
            let card = composite(T.panelCard, over: dark ? panelD : panelL, dark: dark)
            let surfaces = [bg, card, srgb(T.float, dark: dark), srgb(T.sidebar, dark: dark)]
            for (role, color) in [("次要文字", T.textDim), ("说明", T.textFaint), ("强调文字", T.accent)] {
                let minimum = surfaces.map { contrast(composite(color, over: $0, dark: dark), $0) }.min()!
                check("\(mode)\(role)最低对比度 ≥ 4.5（\(String(format: "%.2f", minimum))）", minimum >= 4.5)
            }
        }
        for paper in Paper.allCases {
            let bg = srgb(paper.paper, dark: false)
            let ink = composite(paper.inkSoft, over: bg, dark: false)
            let highlighted = composite(Color.white.opacity(0.1), over: ink, dark: false)
            let paperBG = composite(Color.white.opacity(0.1), over: bg, dark: false)
            let ratio = contrast(highlighted, paperBG)
            check("\(paper.title)纸高光下提示文字对比度 ≥ 4.5（\(String(format: "%.2f", ratio))）", ratio >= 4.5)
        }

        // 外观必须能存住，且不能把老存档读坏
        var themeArchive = Archive()
        themeArchive.appearance = .light
        if let data = try? JSONEncoder.archive.encode(themeArchive),
           let back = try? JSONDecoder.archive.decode(Archive.self, from: data) {
            check("外观写进存档", back.appearance == .light)
        } else {
            check("外观写进存档", false)
        }
        let legacyJSON = """
        {"version":2,"notes":[],"walls":[],"sortMode":"newest","contentFilter":"all",\
        "didSeed":true,"lockEnabled":false,"checkCountVisible":true}
        """.data(using: .utf8)!
        check("没有 appearance 字段的老存档能解码",
              (try? JSONDecoder.archive.decode(Archive.self, from: legacyJSON)) != nil)
        check("老存档默认跟随系统",
              (try? JSONDecoder.archive.decode(Archive.self, from: legacyJSON))?.appearance == nil)

        // 快捷键自定义：显示格式、硬性规则、冲突引导、存档往返
        check("显示：⌥ Space", HotkeyCombo.altSpace.display == "⌥ Space")
        // Apple 的修饰键顺序是 ⌃ ⌥ ⇧ ⌘（⇧ 在 ⌘ 前，系统菜单里也是 ⇧⌘N 这样排），
        // 旧版硬编码的「⌘ ⇧ Space」其实不合规范
        check("显示：⇧ ⌘ Space", HotkeyCombo.cmdShiftSpace.display == "⇧ ⌘ Space")
        check("显示：修饰键顺序 ⌃ ⌥ ⇧ ⌘",
              HotkeyCombo(keyCode: UInt32(kVK_ANSI_K),
                          carbonModifiers: UInt32(cmdKey | shiftKey | optionKey | controlKey)).display
                  == "⌃ ⌥ ⇧ ⌘ K")
        check("显示：功能键", HotkeyCombo(keyCode: UInt32(kVK_F5), carbonModifiers: 0).display == "F5")

        check("规则：裸字母被拦截",
              HotkeyRules.problem(HotkeyCombo(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: 0)) != nil)
        check("规则：只有 ⇧ 也被拦截",
              HotkeyRules.problem(HotkeyCombo(keyCode: UInt32(kVK_ANSI_K),
                                              carbonModifiers: UInt32(shiftKey))) != nil)
        check("规则：⌘ + 字母可用",
              HotkeyRules.problem(HotkeyCombo(keyCode: UInt32(kVK_ANSI_K),
                                              carbonModifiers: UInt32(cmdKey))) == nil)
        check("规则：裸功能键可用",
              HotkeyRules.problem(HotkeyCombo(keyCode: UInt32(kVK_F5), carbonModifiers: 0)) == nil)

        check("引导：⌥ Space 提示启动器占用",
              HotkeyRules.advisory(HotkeyCombo.altSpace)?.contains("Raycast") == true)
        check("引导：⌘ Space 提示聚焦搜索",
              HotkeyRules.advisory(HotkeyCombo(keyCode: UInt32(kVK_Space),
                                               carbonModifiers: UInt32(cmdKey)))?.contains("Spotlight") == true)
        check("引导：⌘ ⇧ 4 提示截屏",
              HotkeyRules.advisory(HotkeyCombo(keyCode: UInt32(kVK_ANSI_4),
                                               carbonModifiers: UInt32(cmdKey | shiftKey)))?.contains("截屏") == true)
        check("引导：⌘ + 单字母提示会抢 App 快捷键",
              HotkeyRules.advisory(HotkeyCombo(keyCode: UInt32(kVK_ANSI_K),
                                               carbonModifiers: UInt32(cmdKey)))?.contains("⌘C") == true)
        check("引导：普通组合不打扰",
              HotkeyRules.advisory(HotkeyCombo(keyCode: UInt32(kVK_ANSI_K),
                                               carbonModifiers: UInt32(cmdKey | optionKey))) == nil)

        var clash = HotkeyConfig.standard
        clash.newNote = clash.openWall
        check("同组两个位撞车会被发现", clash.clashes(clash.newNote, in: .newNote))
        check("不同的组合不算撞车",
              !HotkeyConfig.standard.clashes(
                HotkeyCombo(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey)),
                in: .openWall))

        var hotkeyArchive = Archive()
        hotkeyArchive.hotkeys = HotkeyConfig(
            newNote: HotkeyCombo(keyCode: UInt32(kVK_ANSI_K), carbonModifiers: UInt32(cmdKey)),
            openWall: HotkeyCombo(keyCode: UInt32(kVK_ANSI_J), carbonModifiers: UInt32(cmdKey)))
        if let data = try? JSONEncoder.archive.encode(hotkeyArchive),
           let back = try? JSONDecoder.archive.decode(Archive.self, from: data) {
            check("自定义快捷键写进存档", back.hotkeys == hotkeyArchive.hotkeys)
        } else {
            check("自定义快捷键写进存档", false)
        }
        check("老存档没有快捷键字段也能解码",
              (try? JSONDecoder.archive.decode(Archive.self, from: legacyJSON))?.hotkeys == nil)

        // 搜索语法、锁定便签的索引规则、回收站 30 天清理
        MainActor.assumeIsolated {
            let q1 = SearchQuery.parse("#待办 有图")
            check("搜索语法 #标签", q1.tag == "待办" && q1.keyword.isEmpty)
            check("搜索语法 有图", q1.hasImage)
            let q2 = SearchQuery.parse("墙:工作 报价")
            check("搜索语法 墙:", q2.wallName == "工作" && q2.keyword == "报价")
            check("搜索语法 锁:", SearchQuery.parse("锁:").lockedOnly)

            let home = Wall(name: "我的便签")
            let work = Wall(name: "工作")
            let img = NoteImage(fileName: "a.jpg", thumbName: "a_t.jpg",
                                pixelWidth: 10, pixelHeight: 10, byteSize: 100)
            let plain = Note(wallID: home.id, text: "报价单已经发出", tag: "资料")
            let locked = Note(wallID: work.id, text: "客户报价底线 18 万", tag: "资料", isLocked: true)
            let photo = Note(wallID: work.id, text: "买牛奶", tag: "生活", image: img)
            var oldTrash = Note(wallID: home.id, text: "旧便签", tag: "")
            oldTrash.deletedAt = Date().addingTimeInterval(-40 * 86400)
            var freshTrash = Note(wallID: home.id, text: "刚删的", tag: "")
            freshTrash.deletedAt = Date().addingTimeInterval(-2 * 86400)

            let s = AppStore(inMemory: true)
            s.loadDemo(notes: [plain, locked, photo, oldTrash, freshTrash], walls: [home, work])

            s.searchText = "报价"
            check("锁定便签正文不参与搜索",
                  s.visibleNotes.map(\.id) == [plain.id])
            s.searchText = "资料"
            check("命中标签时锁定便签仍出现",
                  s.visibleNotes.count == 2 && s.visibleNotes.contains { $0.id == locked.id })
            s.searchText = "#资料 墙:工作"
            check("标签 + 墙名组合过滤",
                  s.visibleNotes.map(\.id) == [locked.id])
            s.searchText = "有图"
            check("有图 语法只留带图便签", s.visibleNotes.map(\.id) == [photo.id])

            let timerStore = AppStore(inMemory: true)
            timerStore.loadDemo(notes: [plain], walls: [home])
            let timed = timerStore.add(text: "临时", paper: .yellow, tag: "", temporary: true)!
            let due = timed.createdAt.addingTimeInterval(86400)
            let encoded = try? JSONEncoder().encode(timed)
            check("临时期限存档", encoded.flatMap { try? JSONDecoder().decode(Note.self, from: $0) }?.expiresAt == due)
            timerStore.expireNotes(now: due.addingTimeInterval(-1))
            check("提前一秒仍在墙上", timerStore.trashedNotes.isEmpty)
            timerStore.expireNotes(now: due)
            var stale = timed
            stale.text = "旧编辑"
            timerStore.update(stale)
            timerStore.expireNotes(now: due.addingTimeInterval(100))
            check("到期一次，旧编辑不复活，普通便签保留", timerStore.trashedNotes.count == 1 && timerStore.trashedNotes.first?.deletedAt == due)
            timerStore.restore(timed.id)
            timerStore.expireNotes(now: due.addingTimeInterval(200))
            check("恢复为普通便签", timerStore.trashedNotes.isEmpty && timerStore.notes.first { $0.id == timed.id }?.expiresAt == nil)
            let removed = s.purgeExpiredTrash()
            check("回收站 30 天自动清理", removed == 1 && !s.notes.contains { $0.id == oldTrash.id })
            check("未到期的回收站便签保留", s.notes.contains { $0.id == freshTrash.id })
        }

        // MARK: 筛选 / 手动排序 / 撤销 / 墙管理（PRD §2.5 §2.6 §2.9）
        MainActor.assumeIsolated {
            let w1 = Wall(name: "甲", sortOrder: 0)
            let w2 = Wall(name: "乙", sortOrder: 10)
            let now2 = Date()
            var nYellow = Note(wallID: w1.id, text: "今天的事项\n- [ ] 还没做完", paper: .yellow,
                               tag: "待办", createdAt: now2)
            nYellow.sortOrder = 200
            var nPink = Note(wallID: w1.id, text: "粉色便签", paper: .pink, tag: "灵感",
                             createdAt: now2.addingTimeInterval(-10 * 86400))
            nPink.sortOrder = 100
            var nBlue = Note(wallID: w2.id, text: "- [x] 全部做完", paper: .blue, tag: "待办",
                             createdAt: now2.addingTimeInterval(-40 * 86400))
            nBlue.sortOrder = 100
            var nLocked = Note(wallID: w1.id, text: "", paper: .purple, tag: "", createdAt: now2)
            nLocked.isLocked = true
            nLocked.sortOrder = 300

            let t = AppStore(inMemory: true)
            t.loadDemo(notes: [nYellow, nPink, nBlue, nLocked], walls: [w1, w2])

            // 颜色
            t.paperFilter.papers = [.yellow]
            check("颜色筛选只留黄纸", t.visibleNotes.map(\.id) == [nYellow.id])
            t.paperFilter.papers = [.yellow, .pink]
            check("颜色筛选可多选", Set(t.visibleNotes.map(\.id)) == Set([nYellow.id, nPink.id]))
            t.clearFilters()
            check("清除筛选后恢复全部", t.visibleNotes.count == 4)

            // 时间
            t.timeFilter = .today
            check("今天：只留今天贴的", Set(t.visibleNotes.map(\.id)) == Set([nYellow.id, nLocked.id]))
            t.timeFilter = .week
            check("最近 7 天不含 10 天前的", !t.visibleNotes.contains { $0.id == nPink.id })
            t.timeFilter = .month
            check("最近 30 天不含 40 天前的", !t.visibleNotes.contains { $0.id == nBlue.id })
            t.timeFilter = .any

            // 状态
            t.statusFilter = .todo
            check("未完成：只留清单没勾完的", t.visibleNotes.map(\.id) == [nYellow.id])
            t.statusFilter = .locked
            check("仅锁定", t.visibleNotes.map(\.id) == [nLocked.id])
            t.statusFilter = .unlocked
            check("隐藏锁定", !t.visibleNotes.contains { $0.id == nLocked.id })
            t.statusFilter = .all

            // 叠加
            t.paperFilter.papers = [.yellow]
            t.statusFilter = .todo
            check("颜色与状态可叠加", t.visibleNotes.map(\.id) == [nYellow.id])
            t.clearFilters()

            // 手动排序
            t.sortMode = .newest
            let beforeOrder = Dictionary(uniqueKeysWithValues:
                t.notes.filter { $0.wallID == w1.id }.map { ($0.id, $0.sortOrder) })
            t.reorder(nYellow.id, droppingOn: .note(nPink.id, after: true))
            check("拖动后自动切到手动排序", t.sortMode == .manual)
            let manualOrder = t.notes.filter { $0.wallID == w1.id }
                .sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
            check("拖到目标后面就排在它后面",
                  manualOrder == [nPink.id, nYellow.id, nLocked.id])
            check("顺序号重新编号且留出间隔",
                  t.notes.filter { $0.wallID == w1.id }.allSatisfy { $0.sortOrder % 100 == 0 })
            _ = t.undo()
            let undone = Dictionary(uniqueKeysWithValues:
                t.notes.filter { $0.wallID == w1.id }.map { ($0.id, $0.sortOrder) })
            check("撤销顺序调整恢复原有编号", undone == beforeOrder)
            check("撤销也恢复原来的排序模式", t.sortMode == .newest)

            // 落点判断：上半插前、下半插后
            let probeID = UUID()
            check("落在卡片上半 → 插到前面",
                  NoteDrop.target(for: probeID, locationY: 10, height: 200) == .note(probeID, after: false))
            check("落在卡片下半 → 插到后面",
                  NoteDrop.target(for: probeID, locationY: 190, height: 200) == .note(probeID, after: true))

            // 删除 / 撤销 / 重做
            t.delete(nPink.id)
            check("删除进回收站", t.trashedNotes.contains { $0.id == nPink.id })
            _ = t.undo()
            check("撤销删除：便签回来了", !t.trashedNotes.contains { $0.id == nPink.id })
            _ = t.redo()
            check("重做删除", t.trashedNotes.contains { $0.id == nPink.id })
            _ = t.undo()

            // 换墙 + 撤销
            t.move(nYellow.id, to: w2.id)
            check("移到别的墙", t.notes.first { $0.id == nYellow.id }?.wallID == w2.id)
            check("移墙后落在目标墙末尾",
                  (t.notes.first { $0.id == nYellow.id }?.sortOrder ?? 0) >
                  (t.notes.first { $0.id == nBlue.id }?.sortOrder ?? 0))
            _ = t.undo()
            check("撤销移墙", t.notes.first { $0.id == nYellow.id }?.wallID == w1.id)

            // 墙管理
            t.moveWall(w1.id, by: 1)
            check("墙右移", t.walls.sorted { $0.sortOrder < $1.sortOrder }.map(\.name) == ["乙", "甲"])
            t.tintWall(w2.id, .mint)
            check("墙换色", t.walls.first { $0.id == w2.id }?.color == .mint)
            t.renameWall(w1.id, to: "  工作台  ")
            check("墙重命名去掉首尾空格", t.walls.first { $0.id == w1.id }?.name == "工作台")
            t.renameWall(w1.id, to: "   ")
            check("空白名字不覆盖原名", t.walls.first { $0.id == w1.id }?.name == "工作台")

            t.deleteWall(w2.id)
            check("删墙后墙内便签被移走", t.notes.filter { $0.wallID == w2.id }.isEmpty)
            check("删墙后只剩一面墙", t.walls.count == 1)
            _ = t.undo()
            check("撤销删墙：墙回来了", t.walls.contains { $0.id == w2.id })
            check("撤销删墙：便签回到原墙",
                  t.notes.contains { $0.id == nBlue.id && $0.wallID == w2.id })

            // 清空回收站是不可逆操作：历史要一并清掉，不能留个假的撤销入口
            t.delete(nBlue.id)
            t.emptyTrash()
            check("清空回收站后没有可撤销的操作", t.undoLabel == nil)

            // 解锁有效期
            check("解锁有效期时长定义正确",
                  UnlockPolicy.minutes5.seconds == 300
                  && UnlockPolicy.session.seconds == nil
                  && UnlockPolicy.everyTime.seconds == 0)

            let ls = AppStore(inMemory: true)
            ls.authenticator = TestAuthenticator(allow: true)
            ls.loadDemo(notes: [Note(wallID: w1.id, text: "秘密内容", paper: .blue, tag: "")], walls: [w1])
            let secretID = ls.notes[0].id
            _ = ls.lock(secretID)
            var opened = false
            ls.unlock(secretID) { opened = $0 }
            check("解锁成功（有效期测试的前置）", opened && !ls.notes[0].isLocked)
            ls.unlockPolicy = .everyTime
            ls.relockAfterViewing(secretID)
            check("「每次都要验证」：离开详情页就上锁", ls.notes[0].isLocked)

            // 0.3.21：锁定语义修复 + 取消锁定
            // 1. 从没锁过的便签：看完关掉也不上锁（P0 回归锚）
            let neverLocked = AppStore(inMemory: true)
            neverLocked.authenticator = TestAuthenticator(allow: true)
            neverLocked.loadDemo(notes: [Note(wallID: w1.id, text: "普通便签", paper: .yellow, tag: "")], walls: [w1])
            let neverLockedID = neverLocked.notes[0].id
            neverLocked.unlockPolicy = .everyTime
            neverLocked.relockAfterViewing(neverLockedID)
            check("没锁过的便签：看完关掉不上锁、原文 intact",
                  !neverLocked.notes[0].isLocked && neverLocked.notes[0].text == "普通便签")

            // 2. 锁便签 → 解锁 → 关详情 → 重新锁上、明文清空（保险箱模型保留）
            let ls2 = AppStore(inMemory: true)
            ls2.authenticator = TestAuthenticator(allow: true)
            ls2.loadDemo(notes: [Note(wallID: w1.id, text: "秘密内容", paper: .blue, tag: "")], walls: [w1])
            let secret2 = ls2.notes[0].id
            _ = ls2.lock(secret2)
            var opened2 = false
            ls2.unlock(secret2) { opened2 = $0 }
            ls2.unlockPolicy = .everyTime
            ls2.relockAfterViewing(secret2)
            check("锁便签：解锁后关详情重新锁上、明文清空",
                  opened2 && ls2.notes[0].isLocked && ls2.notes[0].text.isEmpty)

            // 3. 锁便签 → removeLock → 永久解锁：关详情、退出都不再锁
            let rl = AppStore(inMemory: true)
            rl.authenticator = TestAuthenticator(allow: true)
            rl.loadDemo(notes: [Note(wallID: w1.id, text: "秘密内容", paper: .blue, tag: "")], walls: [w1])
            let rlID = rl.notes[0].id
            _ = rl.lock(rlID)
            var removed3 = false
            rl.removeLock(rlID) { removed3 = $0 }
            rl.unlockPolicy = .everyTime
            rl.relockAfterViewing(rlID)
            rl.relockSessionNotes()
            check("取消锁定（仍锁着）：解开后关详情、退出都不再锁",
                  removed3 && !rl.notes[0].isLocked && rl.notes[0].text == "秘密内容")

            // 4. 锁便签 → 临时解锁 → removeLock（不再验身份）→ 永久解锁
            let rt = AppStore(inMemory: true)
            rt.authenticator = TestAuthenticator(allow: true)
            rt.loadDemo(notes: [Note(wallID: w1.id, text: "秘密内容", paper: .blue, tag: "")], walls: [w1])
            let rtID = rt.notes[0].id
            _ = rt.lock(rtID)
            var opened4 = false
            rt.unlock(rtID) { opened4 = $0 }
            var removed4 = false
            rt.removeLock(rtID) { removed4 = $0 }
            rt.unlockPolicy = .everyTime
            rt.relockAfterViewing(rtID)
            check("取消锁定（已临时解锁）：不验身份、解开后关详情不再锁",
                  opened4 && removed4 && !rt.notes[0].isLocked && rt.notes[0].text == "秘密内容")

            // 5. 从没锁过的便签：removeLock 返回 false、什么都不做
            var removed5 = true
            neverLocked.removeLock(neverLockedID) { removed5 = $0 }
            check("从没锁过：removeLock 返回 false、仍未锁定",
                  !removed5 && !neverLocked.notes[0].isLocked && neverLocked.notes[0].text == "普通便签")

            // 6. 仍锁着 + 验证拒绝：removeLock 返回 false、仍是锁着的、密文在
            let deniedStore = AppStore(inMemory: true)
            deniedStore.authenticator = TestAuthenticator(allow: false)
            deniedStore.loadDemo(notes: [Note(wallID: w1.id, text: "秘密内容", paper: .blue, tag: "")], walls: [w1])
            let deniedID = deniedStore.notes[0].id
            _ = deniedStore.lock(deniedID)
            var removed6 = true
            deniedStore.removeLock(deniedID) { removed6 = $0 }
            check("验证拒绝：removeLock 返回 false、仍锁着、密文在",
                  !removed6 && deniedStore.notes[0].isLocked && deniedStore.notes[0].lockPayload != nil)
        // 0.3.23：锁入口可见性（C12）+ 撤销模型
        // 7. 锁着的便签：入口可见，且验证可用（TestAuthenticator 下）
        let vis = AppStore(inMemory: true)
        vis.authenticator = TestAuthenticator(allow: true)
        vis.loadDemo(notes: [Note(wallID: w1.id, text: "秘密内容", paper: .blue, tag: "")], walls: [w1])
        let visID = vis.notes[0].id
        _ = vis.lock(visID)
        check("锁着的便签：取消锁定入口可见、验证可用",
              vis.showsRemoveLockEntry(vis.notes[0]) && vis.authUnavailableReason == nil)

        // 8. 从没锁过的便签：入口不出现
        check("从没锁过：取消锁定入口不出现",
              !neverLocked.showsRemoveLockEntry(neverLocked.notes[0]))

        // 9. 临时解锁态：入口可见；取消锁定后入口随状态消失
        let rt2 = AppStore(inMemory: true)
        rt2.authenticator = TestAuthenticator(allow: true)
        rt2.loadDemo(notes: [Note(wallID: w1.id, text: "秘密内容", paper: .blue, tag: "")], walls: [w1])
        let rt2ID = rt2.notes[0].id
        _ = rt2.lock(rt2ID)
        var opened9 = false
        rt2.unlock(rt2ID) { opened9 = $0 }
        let entryWhileTemp = rt2.showsRemoveLockEntry(rt2.notes[0])
        var removed9 = false
        rt2.removeLock(rt2ID) { removed9 = $0 }
        check("临时解锁态：入口可见；取消锁定后入口消失",
              opened9 && entryWhileTemp && removed9
              && !rt2.isTemporarilyUnlocked(rt2ID) && !rt2.showsRemoveLockEntry(rt2.notes[0]))

        // 10. 验证不可用：原因非空，但入口仍可见；removeLock 返回 false、仍锁着。
        // 先用可用的验证锁上，再换成不可用的验证——lock() 本身也要过 available 门。
        let noAuth = AppStore(inMemory: true)
        noAuth.authenticator = TestAuthenticator(allow: true)
        noAuth.loadDemo(notes: [Note(wallID: w1.id, text: "秘密内容", paper: .blue, tag: "")], walls: [w1])
        let noAuthID = noAuth.notes[0].id
        _ = noAuth.lock(noAuthID)
        var denyAuth = TestAuthenticator(allow: false)
        denyAuth.kind = .none
        noAuth.authenticator = denyAuth
        var removed10 = true
        noAuth.removeLock(noAuthID) { removed10 = $0 }
        check("验证不可用：有原因、入口仍可见、取消锁定失败仍锁着",
              noAuth.authUnavailableReason != nil
              && noAuth.showsRemoveLockEntry(noAuth.notes[0])
              && !removed10 && noAuth.notes[0].isLocked && noAuth.notes[0].lockPayload != nil)

        // 11. 撤销模型：removeLock 后 lock() 重新锁上、明文清空（模拟 Toast「重新锁定」）。
        // rl 是断言 3 的 store，已永久解锁；断言 3 之后没有谁再锁过它。
        var relocked11 = false
        if !rl.notes[0].isLocked {
            relocked11 = rl.lock(rlID)
        }
        check("撤销：取消锁定后重新锁定，明文清空",
              relocked11 && rl.notes[0].isLocked && rl.notes[0].text.isEmpty)

            // 屏幕边缘条：最近编辑顺序与安全排除
            let es = AppStore(inMemory: true)
            es.authenticator = TestAuthenticator(allow: true)
            let ew = Wall(name: "边缘", sortOrder: 0, isDefault: true)
            var e1 = Note(wallID: ew.id, text: "第一张\n第二行", paper: .yellow, tag: "想法")
            var e2 = Note(wallID: ew.id, text: "第二张", paper: .blue, tag: "资料")
            var e3 = Note(wallID: ew.id, text: "第三张", paper: .mint, tag: "待办")
            e1.updatedAt = Date().addingTimeInterval(-300)
            e2.updatedAt = Date().addingTimeInterval(-200)
            e3.updatedAt = Date().addingTimeInterval(-100)
            es.loadDemo(notes: [e1, e2, e3], walls: [ew])
            check("边缘条按 updatedAt 倒序",
                  es.edgeNotes.map(\.id) == [e3.id, e2.id, e1.id])
            es.edgeCount = 2
            check("边缘条受条数限制", es.edgeNotes.count == 2)
            es.edgeCount = 8

            let lockedID = e2.id
            _ = es.lock(e2.id)
            check("锁定的便签不进边缘条", !es.edgeNotes.contains { $0.id == lockedID })
            es.delete(e3.id)
            check("回收站里的便签不进边缘条", es.edgeNotes.map(\.id) == [e1.id])

            // 几何：贴边侧必须与屏幕边缘齐平，overshoot 在屏幕外
            let vf = CGRect(x: 0, y: 25, width: 1440, height: 830)
            let right = EdgeDeckGeom.frame(side: .right, visible: vf, visibleSize: CGSize(width: 330, height: 420))
            check("右侧贴边：可视右缘正好落在屏幕边缘",
                  abs((right.maxX - EdgeDeckGeom.overshoot) - vf.maxX) < 0.01)
            let left = EdgeDeckGeom.frame(side: .left, visible: vf, visibleSize: CGSize(width: 330, height: 420))
            check("左侧贴边：窗口左缘在屏幕外 overshoot", abs(left.minX - (vf.minX - EdgeDeckGeom.overshoot)) < 0.01)
            check("纵向不超出屏幕", right.minY >= vf.minY + 8 && right.maxY <= vf.maxY - 8)

            // 衬边：窗口要比内容宽/高出一条，自绘阴影才有地方衰减（否则被窗边硬切成「半透明边框」）
            let pullPad = EdgeDeckGeom.bleed(for: .pull(UUID()))
            let pullFrame = EdgeDeckGeom.frame(side: .right, visible: vf,
                                               visibleSize: CGSize(width: 362, height: 420),
                                               bleed: pullPad)
            check("抽出：窗口向左多长出一条衬边",
                  abs(pullFrame.width - (362 + pullPad + EdgeDeckGeom.overshoot)) < 0.01)
            check("抽出：上下各留一条衬边（顶部/底部阴影不切边）",
                  abs(pullFrame.height - (420 + pullPad * 2)) < 0.01)
            check("抽出：衬边不侵占贴边侧（内容仍在屏幕边缘）",
                  abs(EdgeDeckGeom.contentEdge(side: .right, frame: pullFrame, bleed: pullPad) - vf.maxX) < 0.01)
            check("衬边按 2×半径 + 偏移 预留（面板 / 纸签）",
                  pullPad >= EdgeDeckGeom.noteShadowRadius * 2 + EdgeDeckGeom.noteShadowDX
                  && EdgeDeckGeom.bleed(for: .fan) >= EdgeDeckGeom.tabShadowRadius * 2 + EdgeDeckGeom.tabShadowDX)
            check("细条不留无用的衬边", EdgeDeckGeom.bleed(for: .rest) == 0)
            check("左侧：衬边与 overshoot 各在正确的一侧",
                  abs(EdgeDeckGeom.contentEdge(side: .left,
                                              frame: EdgeDeckGeom.frame(side: .left, visible: vf,
                                                                        visibleSize: CGSize(width: 362, height: 420),
                                                                        bleed: pullPad),
                                              bleed: pullPad) - vf.minX) < 0.01)

            check("矮屏自动减签",
                  EdgeDeckGeom.tabCapacity(visibleHeight: 300, requested: 6)
                  < EdgeDeckGeom.tabCapacity(visibleHeight: 900, requested: 6))
            check("签列给按钮区让位（张数不多于纯签列）",
                  EdgeDeckGeom.stackCapacity(visibleHeight: 900, requested: 8)
                  <= EdgeDeckGeom.tabCapacity(visibleHeight: 900, requested: 8))
            check("签叠高度与张数一致",
                  EdgeDeckGeom.stackHeight(count: 3) == EdgeDeckGeom.tabHeight + 2 * EdgeDeckGeom.tabStep)
            check("抽出面板高度有上下限",
                  EdgeDeckGeom.noteHeight(text: "一行") == EdgeDeckGeom.noteMinHeight
                  && EdgeDeckGeom.noteHeight(text: Array(repeating: "行", count: 40).joined(separator: "\n"))
                     == EdgeDeckGeom.noteMaxHeight)
            check("边缘标题取第一行", e1.edgeTitle == "第一张")
            var taskTitle = e1
            taskTitle.text = "- [ ] \n- [x] 完成草图\n- [ ] 复查"
            check("边缘标题去掉清单标记并跳过空任务", taskTitle.edgeTitle == "完成草图")
            taskTitle.text = "- [ ] 周五前要处理的三件事"
            check("未完成任务的边缘标题可读", taskTitle.edgeTitle == "周五前要处理的三件事")

            // 「待办」标签的语义：普通文字要变成可勾选清单，否则标签只是个装饰
            check("待办：每行自动补 - [ ]",
                  Checklist.asTodoList("买牛奶\n交房租") == "- [ ] 买牛奶\n- [ ] 交房租")
            check("待办：已是清单行不重复加前缀",
                  Checklist.asTodoList("- [x] 已完成\n新的一条") == "- [x] 已完成\n- [ ] 新的一条")
            check("待办：空行原样保留",
                  Checklist.asTodoList("第一条\n\n第二条") == "- [ ] 第一条\n\n- [ ] 第二条")
            check("待办：转换结果能被解析成 2 项",
                  Checklist.parse(Checklist.asTodoList("a\nb")).count == 2)

            // 抽出期间冻结顺序：编辑会刷新 updatedAt，实时排序会让手里这张从第 3 跳到第 1
            let frozenModel = EdgeDeckModel()
            let wid = UUID()
            let n1 = Note(wallID: wid, text: "A", paper: .cream, tag: "")
            let n2 = Note(wallID: wid, text: "B", paper: .blue, tag: "")
            let n3 = Note(wallID: wid, text: "C", paper: .mint, tag: "")
            var bumped = n3
            bumped.updatedAt = Date().addingTimeInterval(60)   // 模拟刚编辑完
            let live = [bumped, n1, n2]                        // updatedAt 排序会把 C 顶到第一
            frozenModel.frozenOrder = [n1.id, n2.id, n3.id]
            check("冻结期间顺序不变（不会跳到第一位）",
                  frozenModel.ordered(live).map(\.id) == [n1.id, n2.id, n3.id])
            frozenModel.frozenOrder = nil
            check("收起后恢复按最近编辑排序", frozenModel.ordered(live).first?.id == n3.id)

            // 新字段要能存住，且老存档没有这些字段也必须能解码
            var arch = Archive()
            arch.paperFilter = [.yellow, .blue]
            arch.timeFilter = .week
            arch.statusFilter = .todo
            arch.unlockPolicy = .minutes5
            arch.captureFrame = [10, 20, 566, 236]
            arch.edgeEnabled = false
            arch.edgeSide = .left
            arch.edgeCount = 5
            if let data = try? JSONEncoder.archive.encode(arch),
               let back = try? JSONDecoder.archive.decode(Archive.self, from: data) {
                check("筛选条件写进存档", Set(back.paperFilter ?? []) == [.yellow, .blue])
                check("时间筛选写进存档", back.timeFilter == .week)
                check("状态筛选写进存档", back.statusFilter == .todo)
                check("解锁有效期写进存档", back.unlockPolicy == .minutes5)
                check("捕获面板位置写进存档", back.captureFrame?.count == 4)
                check("边缘设置写进存档",
                      back.edgeEnabled == false && back.edgeSide == .left && back.edgeCount == 5)
            } else {
                check("筛选条件写进存档", false)
            }
            let desktopPin = DesktopPin(noteID: e3.id, frame: [120, 120, 360, 280])
            arch.notes = [e1, e3]
            arch.desktopPins = [desktopPin]
            if let data = try? JSONEncoder.archive.encode(arch),
               var legacyEdge = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                legacyEdge["edgeMode"] = "pinned"
                legacyEdge["edgePinnedIds"] = [e1.id.uuidString]
                if let oldData = try? JSONSerialization.data(withJSONObject: legacyEdge),
                   let upgraded = try? JSONDecoder.archive.decode(Archive.self, from: oldData),
                   let newData = try? JSONEncoder.archive.encode(upgraded),
                   let newArchive = (try? JSONSerialization.jsonObject(with: newData)) as? [String: Any] {
                    check("旧的手动钉边缘设置被忽略，便签和桌面钉住仍能读出",
                          newArchive["edgeMode"] == nil && newArchive["edgePinnedIds"] == nil
                          && upgraded.notes.map(\.id) == [e1.id, e3.id]
                          && upgraded.notes.map(\.text) == [e1.text, e3.text]
                          && upgraded.desktopPins?.first?.noteID == desktopPin.noteID
                          && upgraded.desktopPins?.first?.frame == desktopPin.frame
                          && upgraded.edgeEnabled == false && upgraded.edgeSide == .left && upgraded.edgeCount == 5)
                } else {
                    check("旧的手动钉边缘存档可读写", false)
                }
            } else {
                check("生成旧的手动钉边缘存档", false)
            }
            if let old = try? JSONDecoder.archive.decode(Archive.self, from: legacyJSON) {
                check("老存档缺新字段也能解码",
                      old.paperFilter == nil && old.timeFilter == nil && old.statusFilter == nil)
                check("老存档默认开启边缘条且停右侧",
                      old.edgeEnabled == nil && old.edgeSide == nil)
            } else {
                check("老存档缺新字段也能解码", false)
            }
        }

        print(failures == 0 ? "全部通过" : "\(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}
