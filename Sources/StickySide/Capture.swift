import SwiftUI
import AppKit

// MARK: - 状态

@MainActor
final class CaptureModel: ObservableObject {
    @Published var text: String = ""
    @Published var paper: Paper = .yellow
    @Published var tag: String = "灵感"
    @Published var image: NSImage? = nil
    @Published var pinned: Bool = false
    static let pasteHint = "⌘V 粘贴截图"
    @Published var hint: String = ""
    @Published var clipboardHasImage: Bool = false
    /// 存到哪面墙。给默认值而不是留空：面板里必须能看见「存到哪儿」，否则用户会以为进了「全部」。
    @Published var wallID: UUID? = nil
    @Published var temporary = false
    @Published var highlightedWall: UUID?
    var choosingWall: Bool {
        get { highlightedWall != nil }
        set { highlightedWall = newValue ? (wallID ?? walls.first?.id) : nil }
    }
    @Published var walls: [Wall] = []

    func reset() {
        temporary = false
        choosingWall = false
        text = ""
        image = nil
        hint = ""
        tag = "灵感"
    }

    var wallName: String {
        walls.first { $0.id == wallID }?.name ?? "选择墙"
    }
}

// MARK: - 面板

final class CapturePanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 566, height: 240),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        // 阴影必须关掉：透明内容 + 无边框窗口时，系统按窗口矩形画方形阴影，
        // 四个直角会压在圆角卡片外面（看起来像角缺失）。阴影由 SwiftUI 自绘。
        hasShadow = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onKeyDown?(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                    timestamp: 0, windowNumber: 0, context: nil,
                                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                    isARepeat: false, keyCode: 53)!)
    }
}

// MARK: - 控制器

@MainActor
final class CaptureController {
    static let shared = CaptureController()

    private var panel: CapturePanel?
    private var monitor: Any?
    let model = CaptureModel()
    private weak var store: AppStore?
    /// 保存幂等：0.32s 收起延迟里再按 ⌘↩ 不会存出第二张（P0-4）。
    /// 钉住模式下每次保存后清掉，同一会话里才能继续存下一张。
    private var didSave = false

    func attach(store: AppStore) {
        self.store = store
    }

    func show() {
        guard let store else { return }
        didSave = false
        // 墙列表每次唤起都刷新：面板可能开着的时候在别处新建了墙
        model.choosingWall = false
        model.walls = store.walls.sorted { $0.sortOrder < $1.sortOrder }
        model.wallID = store.selectedWallID ?? model.walls.first?.id
        model.paper = .yellow
        model.clipboardHasImage = ImageStore.pasteboardHasImage()
        model.hint = model.clipboardHasImage ? CaptureModel.pasteHint : ""

        if panel == nil { buildPanel() }
        guard let panel else { return }

        // 捕获面板是独立 NSPanel，不在主窗口的 preferredColorScheme 树里，
        // 外观得单独下发，否则主窗口切成浅色、这个浮窗还是深色。
        panel.appearance = store.appearance.nsAppearance

        resize()
        restorePosition()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        focusText()
        installMonitor()
    }

    /// 收起面板。resetDraft = false 时草稿留在 model 里，下次 ⌥Space 还在——
    /// Esc 是「取消」，不是「丢弃」（P0-4，D2 默认）。
    func hide(resetDraft: Bool = true) {
        // 关掉之前记下位置：下次唤起还在原处，不用每次重新找
        if let panel, panel.isVisible, let store {
            store.captureFrame = panel.frame
        }
        panel?.orderOut(nil)
        removeMonitor()
        if resetDraft { model.reset() }
    }

    private func buildPanel() {
        let p = CapturePanel()
        let view = CaptureView(model: model,
                               onSave: { [weak self] in self?.save() },
                               onClose: { [weak self] in self?.close() },
                               onPaste: { [weak self] in self?.pasteImage() },
                               onImageChange: { [weak self] in self?.adoptDroppedImage() })
        let host = NSHostingView(rootView: view)
        host.autoresizingMask = [.width, .height]
        p.contentView = host
        p.onKeyDown = { [weak self] event in
            guard let self else { return false }
            return self.handleKey(event)
        }
        panel = p
    }

    private func resize() {
        guard let panel else { return }
        let height: CGFloat = model.image == nil ? 236 : 372
        var frame = panel.frame
        frame.size = NSSize(width: 566, height: height)
        panel.setFrame(frame, display: true)
    }

    /// 上次的位置还能用就沿用；否则回到屏幕中央偏上。
    /// 「能用」= 至少有一块屏幕看得见它，避免拔掉外接屏后窗口落在不存在的坐标上。
    private func restorePosition() {
        guard let panel else { return }
        let size = panel.frame.size
        if let saved = store?.captureFrame {
            let rect = NSRect(origin: saved.origin, size: size)
            let onScreen = NSScreen.screens.contains { screen in
                screen.visibleFrame.insetBy(dx: 40, dy: 40).intersects(rect)
            }
            if onScreen {
                panel.setFrame(NSRect(origin: saved.origin, size: size), display: false)
                return
            }
        }
        positionOnScreen()
    }

    private func positionOnScreen() {
        guard let panel, let screen = NSScreen.main else { return }
        let vf = screen.visibleFrame
        let size = panel.frame.size
        let x = vf.midX - size.width / 2
        // 略高于正中：视线自然落点，且不遮挡正在看的内容
        let y = vf.minY + vf.height * 0.56
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func focusText() {
        guard let panel, let content = panel.contentView else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            ScrollChrome.soften(content)   // 编辑器建好后立刻去掉常驻滚动条
            if let tv = Self.findTextView(in: content) {
                panel.makeFirstResponder(tv)
            }
        }
    }

    private static func findTextView(in view: NSView) -> NSTextView? {
        if let tv = view as? NSTextView { return tv }
        for sub in view.subviews {
            if let found = findTextView(in: sub) { return found }
        }
        return nil
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // Esc：取消，不保存。草稿留在 model 里，下次 ⌥Space 还在（P0-4）。
        if event.keyCode == 53 {
            if model.choosingWall { model.choosingWall = false; return true }
            hide(resetDraft: false)
            return true
        }
        if model.choosingWall {
            guard !model.walls.isEmpty else { return true }
            let index = model.walls.firstIndex { $0.id == model.highlightedWall } ?? 0
            switch event.keyCode {
            case 125, 126:
                let delta = event.keyCode == 125 ? 1 : -1
                model.highlightedWall = model.walls[(index + delta + model.walls.count) % model.walls.count].id
            case 36:
                model.wallID = model.highlightedWall
                model.choosingWall = false
            default: return !event.modifierFlags.contains(.command)
            }
            return true
        }
        // ⌘↩ 保存
        if event.modifierFlags.contains(.command), event.keyCode == 36 {
            save()
            return true
        }
        // ⌘⇧P 钉住
        if event.modifierFlags.contains([.command, .shift]), event.keyCode == 35 {
            model.pinned.toggle()
            return true
        }
        // ⌘V 粘图
        if event.modifierFlags.contains(.command), event.keyCode == 9,
           ImageStore.pasteboardHasImage() {
            pasteImage()
            return true
        }
        // ⌘E：从「随手记一张」升级成「去墙上整理」
        if event.modifierFlags.contains(.command), event.keyCode == 14 {
            expand()
            return true
        }
        return false
    }

    private func pasteImage() {
        guard let img = ImageStore.imageFromPasteboard() else { return }
        model.image = img
        model.hint = "已粘贴 1 张图片"
        resize()
        restorePosition()
    }

    /// 拖进面板的图片：和粘贴走同一条路，只是来源不同
    private func adoptDroppedImage() {
        model.hint = "已加入 1 张图片"
        resize()
        restorePosition()
    }

    private func expand() {
        // 草稿先交出去再收起：hide() 会 reset model，顺序反了草稿就丢了（P0-3）。
        AppContext.shared.pendingTemporary = model.temporary
        AppContext.shared.pendingDraftText = model.text
        AppContext.shared.pendingDraftTag = model.tag
        AppContext.shared.pendingDraftPaper = model.paper
        NotificationCenter.default.post(name: .stickySideOpenDraft, object: nil)
        hide()
        AppDelegate.bringWallToFront()
    }

    func save() {
        // 0.3.7：与英雄纸同一个根因——输入法组字期间 model.text 还是旧值，
        // 只信它，保存按钮会被 .disabled 锁死、⌘↩ 会直接关面板丢草稿。
        // 面板里只有一个 NSTextView，直接读它的实时文本（组字中的拼音也在 string 里）。
        let live = panel?.contentView.flatMap { Self.findTextView(in: $0) }?.string
        guard let store,
              let text = ComposerDraft.resolve(liveText: live, draft: model.text,
                                               hasImage: model.image != nil)
        else { close(); return }
        guard !didSave else { return }
        var noteImage: NoteImage? = nil
        if let img = model.image {
            if let saved = ImageStore.save(img) {
                noteImage = saved
            } else if text.isEmpty {
                // 只有图、图又没存下来：没东西可存，别清空草稿（P1-10）。
                ToastCenter.shared.show("图片保存失败")
                return
            } else {
                ToastCenter.shared.show("图片保存失败，只保存了文字")
            }
        }
        // 待办自动转清单已收进 Store.add（P2-19），这里不再 inline 判断。
        didSave = true
        store.add(text: text, paper: model.paper, tag: model.tag,
                  image: noteImage, wallID: model.wallID, temporary: model.temporary)
        if model.pinned {
            model.reset()
            didSave = false
            model.clipboardHasImage = ImageStore.pasteboardHasImage()
            model.hint = "已保存"
            resize()
            focusText()
        } else {
            // 面板马上就消失，不给一点点反馈会让人怀疑到底存没存上。
            // 停 0.32s 再收：短到不挡事，长到眼睛能捕捉到。
            model.hint = "已保存"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                self?.hide()
            }
        }
    }

    private func close() {
        hide()
    }
}

// MARK: - 界面

struct CaptureView: View {
    @ObservedObject var model: CaptureModel
    var onSave: () -> Void
    var onClose: () -> Void
    var onPaste: () -> Void
    var onImageChange: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            editor
            if let img = model.image { attachment(img) }
            footer
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(model.paper.paper)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(model.paper.ink.opacity(0.12), lineWidth: 1)
                )
                // 阴影必须完全落在下面的 padding 内自然淡出：
                // padding(24) > radius(12) + 位移(5) + 模糊尾部，否则会被窗口边缘硬切，
                // 看起来就是卡片外面多了一圈半透明边框 + 右下角一块深色。
                .shadow(color: Color.dyn(0x000000, 0x000000, lightAlpha: 0.18, darkAlpha: 0.42), radius: 12, y: 5)
        )
        .overlay(
            // 顶部受光：与英雄纸同一套光源。穿透挂在 overlay 内的形状上——
            // 挂在 .overlay(...) 外面会把整张卡的点击都禁掉（0.3.9 教训）。
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.04)],
                                     startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        )
        .allowsHitTesting(!model.choosingWall)
        .accessibilityHidden(model.choosingWall)
        .overlay {
            if model.choosingWall {
                VStack(spacing: 6) {
                    HStack {
                        Text("保存到便签墙").font(.ui(14, .semibold))
                        Spacer()
                        Button("取消") { model.choosingWall = false }.font(.ui(T.auxSize)).buttonStyle(.plain).handCursor()
                    }
                    ViewThatFits(in: .vertical) {
                        wallRows.fixedSize(horizontal: false, vertical: true)
                        ScrollViewReader { proxy in
                            ScrollView { wallRows }
                                .onChange(of: model.highlightedWall, initial: true) { _, id in
                                    if let id { proxy.scrollTo(id, anchor: .center) }
                                }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(16).foregroundStyle(model.paper.ink)
                .background(model.paper.paper, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .padding(24)
        .background(dropSurface)
    }

    /// 拖图进来：和 ⌘V 等价，只是省了一次复制粘贴。
    /// 只接文件 URL 与图片数据，不接文本——文本拖进来会变成一条没有内容的空便签。
    /// 离屏渲染时整块 onDrop 会画成黄色占位，所以截图路径不挂它。
    @ViewBuilder
    private var dropSurface: some View {
        if RenderFlags.snapshot {
            EmptyView()
        } else {
            Color.clear.onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
                guard let provider = providers.first else { return false }
                ImageStore.loadImage(from: provider) { img in
                    guard let img else { return }
                    model.image = img
                    onImageChange()
                }
                return true
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            Text("新便签")
                .font(.ui(T.auxSize, .medium))
                .foregroundStyle(model.paper.ink.opacity(T.paperHintAlpha))
            ForEach(["灵感", "想法", "待办", "资料"], id: \.self) { t in
                Button {
                    model.tag = t
                } label: {
                    Text(t)
                        .font(.ui(T.metaSize))
                        .foregroundStyle(model.tag == t ? model.paper.ink.opacity(0.85) : model.paper.ink.opacity(T.paperHintAlpha))
                        .frame(height: 24)
                        .padding(.horizontal, 8)
                        .background(
                            Capsule().fill(model.tag == t ? model.paper.ink.opacity(0.11) : Color.clear)
                        )
                }
                .buttonStyle(.plain).handCursor()
            }
            Spacer()
            if !model.hint.isEmpty && model.image == nil {
                Text(model.pinned && model.hint == CaptureModel.pasteHint ? "⌘V" : model.hint)
                    .lineLimit(1).help(model.hint)
                    .font(.ui(T.captionSize))
                    .foregroundStyle(model.paper.ink.opacity(T.paperHintAlpha))
            }
            if model.pinned {
                Label("已钉住", systemImage: "pin.fill")
                    .font(.ui(T.captionSize))
                    .fixedSize()
                    .measureWall(.capturePin)
                    .foregroundStyle(model.paper.ink.opacity(0.85))
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.icon(9, .bold))
                    .foregroundStyle(model.paper.ink.opacity(T.paperHintAlpha))
                    .frame(width: 24, height: 24)
                    .measureWall(.captureClose)
                    .background(Circle().fill(model.paper.ink.opacity(0.07)))
            }
            .buttonStyle(.plain).handCursor()
            .accessibilityLabel("关闭快捷添加")
        }
        .padding(.bottom, 12)
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if RenderFlags.snapshot {
                if model.text.isEmpty {
                    Text(model.tag == "待办"
                         ? "每行一条待办，保存后自动变成可勾选项"
                         : "记下点什么…")
                        .font(.ui(16))
                        .foregroundStyle(model.paper.ink.opacity(T.paperHintAlpha))
                        // 与 TextEditor 的文字起点对齐，否则光标压在占位字上
                        .offset(x: EditorMetrics.textOrigin.width, y: EditorMetrics.textOrigin.height)
                }
                Text(model.text)
                    .font(.ui(16))
                    .foregroundStyle(model.paper.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 76, alignment: .topLeading)
            } else {
                EditorPlaceholder(
                    text: model.tag == "待办"
                          ? "每行一条待办，保存后自动变成可勾选项"
                          : "记下点什么…",
                    color: model.paper.ink.opacity(T.paperHintAlpha),
                    fontSize: 16)
                    .frame(maxWidth: .infinity, minHeight: 76, maxHeight: 76,
                           alignment: .topLeading)
                    .allowsHitTesting(false)
                PlainTextEditor(text: $model.text, fontSize: 16, ink: model.paper.ink)
                    .frame(height: 76)
            }
        }
    }

    private func attachment(_ img: NSImage) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 136, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .overlay(alignment: .topTrailing) {
                    Button {
                        model.image = nil
                        model.hint = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(.icon(8, .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                    }
                    .buttonStyle(.plain).handCursor()
                    .accessibilityLabel("移除图片")
                    .padding(4)
                }
            Text("图片会作为这张便签的一部分保存")
                .font(.ui(T.captionSize))
                .foregroundStyle(model.paper.ink.opacity(T.paperHintAlpha))
                .padding(.top, 3)
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
    }

    private var wallRows: some View {
        VStack(spacing: 2) {
            ForEach(model.walls) { wall in
                Button {
                    model.wallID = wall.id
                    model.choosingWall = false
                } label: {
                    HStack {
                        Image(systemName: model.highlightedWall == wall.id ? "checkmark.circle.fill" : "circle")
                        Text(wall.name).font(.ui(T.auxSize)).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                    .background(model.highlightedWall == wall.id ? model.paper.ink.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).handCursor()
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            wallPicker.frame(maxWidth: 110, alignment: .leading)
            paperTrack
            TemporaryButton(enabled: $model.temporary, paper: model.paper)
            Spacer(minLength: 8)
            Text("⌘ ↩")
                .font(.ui(T.captionSize))
                .foregroundStyle(model.paper.ink.opacity(T.paperHintAlpha))
            // 0.3.7：与英雄纸同理——保存按钮永不因派生状态禁用；空态由 save()
            // 自己裁决（关面板，行为不变），组字中的草稿不再被锁在面板里。
            Button(action: onSave) {
                Text("保存")
            }
            .buttonStyle(PillButtonStyle(bg: model.paper.ink.opacity(0.85), fg: model.paper.paper, height: 28, hPad: 16)).handCursor()
        }
        .measureWall(.captureActions)
        .padding(.top, 14)
    }

    /// 存到哪面墙。只有一面墙时退化成纯标签，避免一个点了没反应的菜单。
    @ViewBuilder
    private var wallPicker: some View {
        if RenderFlags.snapshot || model.walls.count <= 1 {
            wallChip
        } else {
            Button { model.choosingWall = true } label: { wallChip }
                .buttonStyle(.plain).handCursor()
                .help("保存到 " + model.wallName + "，点按更改")
        }
    }

    private var wallChip: some View {
        HStack(spacing: 5) {
            if FontScale.current <= 1.1 {
                Image(systemName: "square.stack").font(.icon(9.5, .medium))
            }
            Text(model.wallName)
                .font(.ui(T.metaSize))
                .lineLimit(1)
            if model.walls.count > 1 {
                Image(systemName: "chevron.down")
                    .font(.icon(7, .semibold))
            }
        }
        .foregroundStyle(model.paper.ink.opacity(0.78))
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(model.paper.ink.opacity(0.08))
        )
    }

    private var paperTrack: some View {
        HStack(spacing: 0) {
            ForEach(Paper.allCases) { p in
                Button {
                    model.paper = p
                } label: {
                    PaperSwatch(paper: p, ink: model.paper.ink, selected: model.paper == p,
                                side: 15, cell: 24)
                }
                .buttonStyle(.plain).handCursor()
                .accessibilityLabel("换成\(p.title)纸")
                .help(p.title)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(model.paper.ink.opacity(0.105))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(model.paper.ink.opacity(0.07), lineWidth: 1)
                )
        )
    }
}

struct TemporaryButton: View {
    @Binding var enabled: Bool
    let paper: Paper

    var body: some View {
        Button { enabled.toggle() } label: {
            Label("24h", systemImage: enabled ? "checkmark.circle.fill" : "timer")
                .font(.ui(T.metaSize, .medium)).fixedSize()
                .padding(.horizontal, 8).frame(height: 24)
                .foregroundStyle(enabled ? paper.paper : paper.ink)
                .background(enabled ? paper.ink : paper.ink.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain).handCursor()
        .help("临时便签 · 保存 24 小时后移入回收站，可恢复 30 天")
        .accessibilityLabel("24 小时临时便签")
        .accessibilityValue(enabled ? "开启" : "关闭")
    }
}
