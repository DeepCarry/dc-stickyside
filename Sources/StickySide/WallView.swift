import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 局部 UI 状态

/// 墙相关的一次性对话。合成一个 enum 而不是给每个操作各挂一个 `.alert`：
/// 同一个视图上叠多个 alert，只有最后一个会响应（SwiftUI 的老问题）。
enum WallDialog: Equatable, Identifiable {
    case create
    case rename(Wall)
    case delete(Wall)

    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let w): return "rename-\(w.id)"
        case .delete(let w): return "delete-\(w.id)"
        }
    }
}

/// SwiftUI 的 @State 宏在本机工具链下不可用，视图的局部状态统一放在这里。
final class WallUI: ObservableObject {
    @Published var browsing = false
    @Published var composerCollapsed = false
    var hidesComposer: Bool { browsing || composerCollapsed }

    @MainActor func revealComposer() {
        if browsing, let window = AppContext.shared.wallWindow, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        browsing = false
        composerCollapsed = false
        focusComposerToken += 1
    }
    @Published var temporary = false
    @Published var draft: String = ""
    @Published var paper: Paper = .yellow
    @Published var tag: String = "灵感"
    @Published var editing: Note? = nil
    @Published var showDetail = false
    @Published var showSettings = false
    /// 设置打开时要定位到的分组（桌面便签 CTA 用）；用完即清，不持久化。
    @Published var settingsSection: SettingsSection? = nil
    @Published var showTrash = false

    @Published var wallDialog: WallDialog? = nil
    @Published var wallNameDraft: String = ""

    /// 搜索浮层开/关（⌘K / ⌘F / 工具栏搜索按钮）。
    @Published var showSearch = false
    /// 搜索浮层里的选中行（↑↓ 移动）。
    @Published var searchSelection: Int = 0
    /// 搜索结果是否展开全部（P2-15）：默认只看前 8 条，点“查看全部”后展开到 30 条。
    @Published var searchShowAll = false
    /// 「筛选」气泡开/关。
    @Published var showFilterPopover = false
    /// 墙顶「已钉」弹出列表开/关（Task 4）。
    @Published var showPinnedPopover = false
    /// 「新建便签」/ 虚线空位点一下就 +1，英雄纸的输入区抢回焦点。
    @Published var focusComposerToken: Int = 0
    /// 点「新建便签」时英雄纸描边脉冲 0.9s：焦点已在纸上时也有可见反馈。
    @Published var composerPulsing = false

    /// 输入区待附加的图片。⌘V 或拖拽进来，提交时和正文一起落盘。
    @Published var draftImage: NSImage? = nil
    /// 拖拽悬停高亮：不加提示的话，用户不知道这里能接图
    @Published var draftDropTargeted = false

    var isDeleteDialog: Bool {
        if case .delete = wallDialog { return true }
        return false
    }

    var dialogTitle: String {
        switch wallDialog {
        case .create: return "新建一面墙"
        case .rename(let w): return "重命名「\(w.name)」"
        case .delete(let w): return "删除「\(w.name)」？"
        case .none: return ""
        }
    }

    var dialogConfirm: String {
        switch wallDialog {
        case .create: return "创建"
        case .rename: return "保存"
        case .delete: return "删除"
        case .none: return "确定"
        }
    }
}

/// 「记下来」/ ⌘↩ 共用的正文裁决（0.3.7）：实时文本优先——输入法组字中的拼音
/// 也在 NSTextView.string 里，ui.draft 只作后备（组字期间它还是旧值）。
/// 只在「真的没字也没图」时返回 nil；有图无字时返回 ""，调用方照常存图。
/// 顶层类型：英雄纸与捕获面板共用，`--selftest`（L0）直接断言它。
enum ComposerDraft {
    static func resolve(liveText: String?, draft: String, hasImage: Bool) -> String? {
        let live = (liveText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = live.isEmpty ? draft.trimmingCharacters(in: .whitespacesAndNewlines) : live
        guard !text.isEmpty || hasImage else { return nil }
        return text
    }
}

// MARK: - 主界面（壳）

struct WallView: View {
    @EnvironmentObject private var store: AppStore
    @StateObject private var ui = WallUI()

    var body: some View {
        WallContent(ui: ui, scrolls: true)
            .background(T.bg.ignoresSafeArea())
            .compactFullScreenToolbar(browsing: ui.browsing)
            // 主窗口的外观从这里下发。只设 NSApp.appearance 不够：已经开着的窗口
            // 不会因此重新解析 SwiftUI 里的动态色，实测点了没反应。
            // preferredColorScheme 一变，整棵子树重算，动态色才会真的换一套。
            .preferredColorScheme(store.appearance == .system ? nil : store.appearance.colorScheme)
            .sheet(isPresented: ui.bind(\.showDetail), onDismiss: {
                // 「每次都要验证」：面板一关就重新封上，明文不多留一秒
                if let n = ui.editing { store.relockAfterViewing(n.id) }
                ui.editing = nil
            }) {
                if let note = ui.editing {
                    NoteDetailSheet(note: note, onClose: { ui.showDetail = false })
                        .environmentObject(store)
                }
            }
            .sheet(isPresented: ui.bind(\.showSettings)) {
                SettingsSheet(ui: ui, onClose: { ui.showSettings = false })
                    .environmentObject(store)
            }
            .sheet(isPresented: ui.bind(\.showTrash)) {
                TrashSheet(onClose: { ui.showTrash = false })
                    .environmentObject(store)
            }
            .onAppear {
                KeyMonitor.shared.install()
                // 自检用：启动即弹设置，方便按像素核对 sheet 里的左右留白
                if CommandLine.arguments.contains("--opensettings") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { ui.showSettings = true }
                }
                // 菜单栏「设置…」在墙窗口刚重建时发不出通知（订阅者还没起来），
                // 靠这个旗子兜住；消费完立刻清掉，免得下次开窗口又弹一次。
                if AppContext.shared.pendingOpenSettings {
                    AppContext.shared.pendingOpenSettings = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { ui.showSettings = true }
                }
                // 刘海「在便签墙中打开」同理，靠旗子兜住刚重建的窗口
                if AppContext.shared.pendingDetailNoteID != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { openPendingDetail() }
                }
                // 捕获面板 ⌘E 同理：窗口刚重建时靠旗子兜住草稿
                if AppContext.shared.pendingDraftText != nil {
                    consumePendingDraft()
                }
            }
            // 墙窗口已经开着时的快路：菜单栏点「设置…」直接把 sheet 弹出来
            .onReceive(NotificationCenter.default.publisher(for: .stickySideOpenSettings)) { _ in
                guard AppContext.shared.pendingOpenSettings else { return }
                AppContext.shared.pendingOpenSettings = false
                ui.showSettings = true
            }
            // 墙窗口已经开着时的快路：刘海点「在便签墙中打开」直接弹该便签的详情
            .onReceive(NotificationCenter.default.publisher(for: .stickySideOpenDetail)) { _ in
                openPendingDetail()
            }
            // 墙窗口已经开着时的快路：捕获面板 ⌘E 直接把草稿送进英雄纸
            .onReceive(NotificationCenter.default.publisher(for: .stickySideOpenDraft)) { _ in
                consumePendingDraft()
            }
    }

    /// 消费刘海留下的「打开这条便签详情」旗子。便签已被删 / 查不到就静默放弃；
    /// 刘海列表不含锁定便签，这里不需要走解锁流程。
    private func openPendingDetail() {
        guard let id = AppContext.shared.pendingDetailNoteID else { return }
        AppContext.shared.pendingDetailNoteID = nil
        guard let note = store.notes.first(where: { $0.id == id }), note.deletedAt == nil else { return }
        ui.editing = note
        ui.showDetail = true
    }

    /// 捕获面板 ⌘E 带过来的草稿：写进英雄纸并抢回焦点；消费完立刻清掉。
    private func consumePendingDraft() {
        let ctx = AppContext.shared
        guard let text = ctx.pendingDraftText else { return }
        ui.revealComposer()
        ui.temporary = ctx.pendingTemporary
        ctx.pendingTemporary = false
        ui.draft = text
        if let tag = ctx.pendingDraftTag { ui.tag = tag }
        if let paper = ctx.pendingDraftPaper { ui.paper = paper }
        ctx.pendingDraftText = nil
        ctx.pendingDraftTag = nil
        ctx.pendingDraftPaper = nil
    }
}

// MARK: - 可见内容

/// 顶部区域常驻、只有便签区域滚动；离屏渲染时传 scrolls: false 直接渲染静态内容。
struct WallContent: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject var ui: WallUI
    @ObservedObject private var toast = ToastCenter.shared
    var scrolls: Bool = true
    var previewWidth: CGFloat = 1180

    /// 拖拽过程中的临时状态（谁在被拖、落点在哪）。@StateObject 保证窗口重算不会丢。
    @StateObject private var dragState = DragState()
    /// 英雄纸输入框的实时文本入口（0.3.7）：点「记下来」时直接读它，不只信 ui.draft。
    @StateObject private var composerText = TextViewRef()
    /// 占位显隐由 EditorPlaceholder 在 AppKit 内部判断、正文由 PlainTextEditor 自己托管：
    /// 两者都不在打字期间发布 SwiftUI 状态，输入法组合文本才不会被重算吃掉。
    /// 焦点由 PlainTextEditor(focusOnAppear:) 在挂载时自己抢，不用 @FocusState。

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if !ui.browsing { SidebarView(ui: ui) }
            if scrolls {
                GeometryReader { size in
                    mainArea(compact: size.size.height < 580, narrow: size.size.width < 620, width: size.size.width)
                }
            } else {
                let available = previewWidth - (!ui.browsing && store.sidebarMode != .hidden ? 216 : 0)
                mainArea(compact: false, narrow: available < 620, width: available)
            }
        }
        .coordinateSpace(name: "wallContent")
        .overlay(alignment: .top) {
            if ui.showSearch {
                SearchPalette(ui: ui)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { notification in
            guard notification.object as? NSWindow === AppContext.shared.wallWindow else { return }
            if !ui.browsing { preserveDraft() }
            ui.browsing = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
            if notification.object as? NSWindow === AppContext.shared.wallWindow { ui.browsing = false }
        }
        .overlay(alignment: .bottom) { toastBar }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: toast.message)
        .onAppear {
            bindKeys()
            syncWindowTitle()
            // WindowAccessor 拿到窗口引用可能比 onAppear 晚半拍，补一次。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { syncWindowTitle() }
        }
        .onChange(of: store.selectedWallID) { _ in syncWindowTitle() }
        .onChange(of: store.smartView) { _ in syncWindowTitle() }
        .alert(ui.dialogTitle,
               isPresented: Binding(get: { ui.wallDialog != nil },
                                    set: { if !$0 { ui.wallDialog = nil } })) {
            if !ui.isDeleteDialog, ui.wallDialog != nil {
                TextField("墙的名字", text: ui.bind(\.wallNameDraft))
            }
            if ui.isDeleteDialog {
                Button("删除", role: .destructive) { commitWallDialog() }
            } else {
                Button(ui.dialogConfirm) { commitWallDialog() }
            }
            Button("取消", role: .cancel) { ui.wallDialog = nil }
        } message: {
            if case let .delete(wall) = ui.wallDialog {
                Text(deleteWallMessage(wall))
            }
        }
    }

    // MARK: 主区

    /// 紧凑高度下把最近便签放入滚动区，附图操作期间暂收引导，给编辑器留空间。
    /// 点阵底铺在整个主区、固定不动：卡片滚过它，墙还是那面墙。
    private func mainArea(compact: Bool, narrow: Bool, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            // 区域间距只在此处定义。引导出现与移除共用同一条规则。
            VStack(spacing: T.gap) {
                if ui.browsing {
                    readingBar(width: width)
                } else {
                    titleRow(narrow: narrow)
                    filterRow
                }
                if !ui.hidesComposer {
                    if let step = store.firstUse, !compact || ui.draftImage == nil {
                        FirstUseStrip(step: step) {
                            ui.focusComposerToken += 1
                            pulseComposer()
                        }
                    }
                    VStack(spacing: 0) {
                        composer(editorHeight: compact ? 48 : 96)
                        if !compact { capsulesRow }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, ui.browsing ? 10 : T.gap)
            .padding(.bottom, ui.browsing ? 10 : 12)
            .measureWall(.topArea)
            .overlay(alignment: .bottom) {
                Rectangle().fill(T.line).frame(height: 1)
            }

            if scrolls {
                ScrollView(.vertical, showsIndicators: false) {
                    if compact && !ui.hidesComposer {
                        capsulesRow.padding(.horizontal, 24)
                    }
                    notesArea
                        .padding(.horizontal, 24)
                        .padding(.bottom, 40)
                }
            } else {
                notesArea
                    .padding(.horizontal, 24)
                    .padding(.bottom, 40)
            }
        }
        .background {
            ZStack {
                T.bg
                dotGrid
            }
        }
    }

    /// 主区点阵底：22pt 间距的淡点，给白墙一点「纸」的刻度感。
    /// Canvas 一次画完，不跟滚动走。
    private var dotGrid: some View {
        Canvas { ctx, size in
            let step: CGFloat = 22
            let dotColor = Color.dyn(0x000000, 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.045)
            var y: CGFloat = 11
            while y < size.height {
                var x: CGFloat = 11
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)),
                             with: .color(dotColor))
                    x += step
                }
                y += step
            }
        }
    }

    /// 当前视图名：标题栏（窗口标题）与主区标题行共用这一个来源，两处不会打架。
    private var currentViewName: String {
        if let view = store.smartView { return view.title }
        if let id = store.selectedWallID, let wall = store.walls.first(where: { $0.id == id }) {
            return wall.name
        }
        return "全部便签"
    }

    private var currentViewSubtitle: String {
        if let view = store.smartView { return view.subtitle }
        if let id = store.selectedWallID {
            return "\(store.count(for: id)) 张便签"
        }
        return "记录每一个闪现的想法。"
    }

    /// 窗口标题 = 当前视图名（标题栏居中显示）。产品名只在菜单栏/Dock，不进标题栏。
    private func syncWindowTitle() {
        AppContext.shared.wallWindow?.title = currentViewName
    }

    // MARK: 快捷键

    /// ⌘↩ 添加、⌘⇧↑ / ⌘⇧↓ 切换正倒序、⌘Z 撤销、⌘⇧Z 重做。
    /// 必须在这里注册：KeyMonitor 只是通道，注册了没人接等于快捷键不存在。
    private func bindKeys() {
        KeyMonitor.shared.install()
        KeyMonitor.shared.clear()
        KeyMonitor.shared.add { event in
            let cmd = event.modifierFlags.contains(.command)
            let shift = event.modifierFlags.contains(.shift)

            // ⌘V：剪贴板里是图就自己收下。
            // 不拦截的话 TextEditor 会把文件 URL 当普通文本插进来，
            // 用户看到的是一串 /Users/... 路径——这就是「便签不支持图片」的真相。
            if cmd, event.keyCode == 9, let img = ComposerPaste.image() {
                // 捕获面板开着时，它的 ⌘V 归它自己：主窗口 monitor 先装，
                // 不让路会把面板里的粘贴吞掉（P0-5）。详情页的粘贴不受影响。
                if NSApp.keyWindow is CapturePanel { return false }
                if ui.showDetail, let note = ui.editing {
                    attachImageToNote(note)
                    return true
                }
                if !ui.hidesComposer, !ui.showSearch, !ui.showDetail, !ui.showSettings, !ui.showTrash, ui.wallDialog == nil,
                   NSApp.keyWindow?.firstResponder is NSTextView {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        ui.draftImage = img
                    }
                    return true
                }
                return false
            }

            // 主界面快捷键只在主窗口是 key 时生效。
            // 捕获面板是独立 NSPanel（不是 sheet），它有自己的 local monitor；
            // 主窗口这个 monitor 若抢先吞掉 ⌘↩，面板就永远收不到——用户按了没反应。
            guard NSApp.keyWindow === AppContext.shared.wallWindow else { return false }

            // ⌘B：折叠侧边栏（两态切换，与工具栏按钮同一动作）。
            // 本地监视器先于菜单快捷键收到事件，返回 true 即吞掉，工具栏按钮的 ⌘B 不会重复触发；
            // NSTextView 没有 ⌘B 默认绑定（加粗是格式菜单的命令，不是 NSTextView keyDown 的），不会抢字。
            // 放弹层守卫之前：焦点在输入框里时也能折叠侧栏。
            if cmd, event.keyCode == 11, !ui.browsing {
                store.sidebarMode = store.sidebarMode.next
                return true
            }

            // ⌘K / ⌘F：全局搜索浮层。在输入区里按也照样开——浮层接管焦点，草稿不动。
            // 移到弹层守卫之前：详情/设置/回收站打开时也能切搜索；但新建/重命名/删除墙的
            // 对话框有未保存输入，不可悄悄关，wallDialog 守卫保留。
            guard ui.wallDialog == nil else { return false }
            if cmd && (event.keyCode == 40 || event.keyCode == 3) {
                ui.showSettings = false
                ui.showTrash = false
                ui.showDetail = false   // 详情关闭时走 onDisappear 脏保存，不丢字
                ui.showSearch = true
                return true
            }

            // 有弹层时让位：否则在详情/设置里按 ⌘↩ 会误触发主输入区的「添加」
            guard !ui.showSearch, !ui.showDetail, !ui.showSettings, !ui.showTrash else { return false }

            // ⌘Z / ⌘⇧Z：焦点在 NSTextView 里时还给 AppKit（原生文字撤销）；
            // 否则走自定义结构栈。两条通道互不串扰，栈空时吞掉、不让事件继续冒泡。
            if cmd, event.keyCode == 6 {
                switch (shift ? store.redoRespectingFocus() : store.undoRespectingFocus()) {
                case .passThrough: return false
                case .done(let t):
                    ToastCenter.shared.show(shift ? "已重做\(t)" : "已撤销\(t)", actionTitle: shift ? nil : "重做") { _ = store.redo() }
                    return true
                case .empty: return true
                }
            }

            if cmd, !shift, event.keyCode == 36 {           // ⌘↩
                // 交给同一个提交入口：纯图片便签也能用快捷键存
                commitDraft()
                return true
            }
            if cmd, shift, event.keyCode == 126 {           // ⌘⇧↑ 最早在前
                store.sortMode = .oldest
                ToastCenter.shared.show("已切换为最早在前")
                return true
            }
            if cmd, shift, event.keyCode == 125 {           // ⌘⇧↓ 最新在前
                store.sortMode = .newest
                ToastCenter.shared.show("已切换为最新在前")
                return true
            }
            return false
        }
    }

    // MARK: 标题行与搜索

    /// 收起前从编辑器取当前文字，避免组合输入还没有写回绑定。
    private func preserveDraft() {
        guard !ui.hidesComposer, let editor = composerText.textView else { return }
        let text = editor.string
        editor.unmarkText()
        ui.draft = text
    }

    private func composerToggle(narrow: Bool) -> some View {
        let collapsed = ui.composerCollapsed
        let hasDraft = !ui.draft.isEmpty || ui.draftImage != nil
        let title = collapsed ? (hasDraft ? "继续写" : "新增便签") : "收起输入区"
        return Button {
            if collapsed {
                ui.revealComposer()
            } else {
                preserveDraft()
                ui.composerCollapsed = true
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: collapsed ? "square.and.pencil" : "chevron.up")
                    .font(.icon(14, .medium))
                if collapsed || !narrow { Text(collapsed ? title : "收起输入").font(.ui(T.auxSize, .medium)).lineLimit(1) }
            }
            .padding(.horizontal, collapsed || !narrow ? 10 : 0)
            .frame(minWidth: 30, minHeight: 30)
            .foregroundStyle(collapsed ? T.accent : T.textDim)
            .background(collapsed ? T.accent.opacity(0.12) : T.inset, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .fixedSize().buttonStyle(.plain).handCursor().help(title).accessibilityLabel(title)
        .measureWall(.fold)
    }

    private func browseButton(iconOnly: Bool = false) -> some View {
        Button {
            guard let window = AppContext.shared.wallWindow else { return }
            window.toggleFullScreen(nil)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: ui.browsing ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                if !iconOnly { Text(ui.browsing ? "退出浏览" : "全屏浏览") }
            }
            .font(.ui(T.auxSize, .medium))
            .padding(.horizontal, 6).frame(minWidth: 30, minHeight: 30).contentShape(Rectangle())
        }
        .help(ui.browsing ? "退出浏览" : "全屏浏览")
        .accessibilityLabel(ui.browsing ? "退出浏览" : "全屏浏览")
        .buttonStyle(.plain).handCursor().foregroundStyle(T.textDim)
        .fixedSize().measureWall(.browse)
    }

    /// 全屏只保留一行。放大字体或可用宽度不足时，把四个类型合成一个选择器。
    private func readingBar(width: CGFloat) -> some View {
        let wide = width >= (store.fontScale > 1.1 ? 1180 : 970)
        return HStack(spacing: width < 880 ? 6 : 12) {
            Text(currentViewName).font(.ui(15, .semibold)).foregroundStyle(T.text)
                .lineLimit(1).truncationMode(.middle).help(currentViewName)
                .frame(maxWidth: wide ? 180 : 140, alignment: .leading)
            if wide {
                contentFilterChips.measureWall(.filters)
            } else {
                PaperChoice(name: "便签类型", selection: store.bind(\.contentFilter),
                            options: ContentFilter.allCases.map { ($0, $0.title) })
                    .fixedSize().measureWall(.filters)
            }
            filterPopoverButton
            if store.hasActiveFilters {
                Button { store.clearFilters() } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 24, height: 28)
                }.buttonStyle(.plain).foregroundStyle(T.textDim).help("清除筛选").accessibilityLabel("清除筛选")
            }
            Spacer(minLength: 0)
            viewActions
            Button { ui.showSearch = true } label: {
                Image(systemName: "magnifyingglass").font(.icon(14, .medium))
                    .frame(width: 30, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).handCursor().foregroundStyle(T.textDim)
            .accessibilityLabel("搜索便签").help("搜索便签 (⌘F)").measureWall(.search)
            browseButton(iconOnly: width < 880)
        }
        .frame(minHeight: 32)
        .measureWall(.heading)
    }

    private func titleRow(narrow: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(currentViewName)
                    .font(.ui(21, .bold))
                    .lineLimit(1)
                    .help(currentViewName)
                    .foregroundStyle(T.text)
                if !narrow {
                    Text(currentViewSubtitle)
                        .font(.ui(T.auxSize))
                        .foregroundStyle(T.textDim)
                        .lineLimit(1)
                        .help(currentViewSubtitle)
                }
            }
            Spacer(minLength: 12)
            composerToggle(narrow: narrow)
            browseButton(iconOnly: narrow && ui.composerCollapsed)
            searchButton(narrow: narrow).measureWall(.search)
        }
        .measureWall(.heading)
    }

    /// 看着像输入框、实际是按钮：点它开搜索浮层。不是假控件——它真的能点、真的会开。
    private func searchButton(narrow: Bool) -> some View {
        Button { ui.showSearch = true } label: {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.icon(11))
                    .foregroundStyle(T.textDim)
                if !narrow || !ui.composerCollapsed {
                    Text("搜索便签")
                        .font(.ui(T.auxSize))
                        .foregroundStyle(T.textDim)
                }
                if !narrow {
                    Spacer(minLength: 8)
                    Text("⌘F")
                        .font(.ui(T.captionSize, .medium))
                        .foregroundStyle(T.textDim)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(T.inset))
                }
            }
            .padding(.horizontal, 12)
            .frame(width: narrow ? (ui.composerCollapsed ? 30 : 120) : 210, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(T.inset)
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(T.line, lineWidth: 0.8)
                    )
            )
        }
        .buttonStyle(.plain)
        .handCursor()
        .accessibilityLabel("搜索便签")
        .help("搜索便签 (⌘K / ⌘F)")
    }

    // MARK: 墙

    private var orderedWalls: [Wall] {
        store.walls.sorted { $0.sortOrder < $1.sortOrder }
    }

    private func deleteWallMessage(_ wall: Wall) -> String {
        let count = store.notes.filter { $0.wallID == wall.id && $0.deletedAt == nil }.count
        let fallback = orderedWalls.first(where: { $0.id != wall.id })?.name ?? "其它墙"
        return count > 0
            ? "这面墙里的 \(count) 张便签会移到「\(fallback)」，删除后可以按 ⌘Z 撤销。"
            : "这是一面空墙，删除后可以按 ⌘Z 撤销。"
    }

    private func commitWallDialog() {
        guard let dialog = ui.wallDialog else { return }
        switch dialog {
        case .create:
            let name = ui.wallNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                let wall = store.addWall(name)
                store.selectedWallID = wall.id
            }
        case .rename(let wall):
            store.renameWall(wall.id, to: ui.wallNameDraft)
            syncWindowTitle()
        case .delete(let wall):
            let count = store.notes.filter { $0.wallID == wall.id && $0.deletedAt == nil }.count
            withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                store.deleteWall(wall.id)
            }
            ToastCenter.shared.show(count > 0 ? "已删除「\(wall.name)」，便签已移走" : "已删除「\(wall.name)」",
                                    actionTitle: "撤销") { _ = store.undo() }
        }
        ui.wallDialog = nil
        ui.wallNameDraft = ""
    }

    // MARK: 输入区

    private func composer(editorHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                if RenderFlags.snapshot {
                    if ui.draft.isEmpty {
                        Text(ui.tag == "待办"
                             ? "每行一条待办，保存后自动变成可勾选项"
                             : "写下你的下一个灵感…")
                            .font(.ui(T.bodySize))
                            .foregroundStyle(ui.paper.ink.opacity(T.paperHintAlpha))
                            // 与 TextEditor 的文字起点对齐，否则光标压在占位字上
                            .offset(x: EditorMetrics.textOrigin.width, y: EditorMetrics.textOrigin.height)
                    }
                    Text(ui.draft)
                        .font(.ui(T.bodySize))
                        .foregroundStyle(ui.paper.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: editorHeight, alignment: .topLeading)
                } else {
                    // 占位是常驻子视图：ZStack 的孩子数量恒定，TextEditor 的结构身份
                    // 不会因为「提示显/隐」而变化，输入法组合态也不会被重建。
                    EditorPlaceholder(
                        text: ui.tag == "待办"
                              ? "每行一条待办，保存后自动变成可勾选项"
                              : "写下你的下一个灵感…",
                        color: ui.paper.ink.opacity(T.paperHintAlpha),
                        fontSize: T.bodySize)
                        .frame(maxWidth: .infinity, minHeight: editorHeight, maxHeight: editorHeight,
                               alignment: .topLeading)
                        .allowsHitTesting(false)
                    PlainTextEditor(text: ui.bind(\.draft), fontSize: T.bodySize,
                                    ink: ui.paper.ink, focusOnAppear: true,
                                    focusToken: ui.focusComposerToken, textViewRef: composerText)
                        .frame(height: editorHeight)
                }
            }

            // 附加的图片：贴在正文下面、工具栏上面。
            // 移除按钮做成缩略图右上角的角标——放到行尾会离图太远，
            // 中间一大片空白，反而看不出它删的是哪张图。
            if let img = ui.draftImage {
                HStack(spacing: 12) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: editorHeight < 96 ? 44 : 72, height: editorHeight < 96 ? 44 : 72)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(ui.paper.ink.opacity(0.12), lineWidth: 1)
                        )
                        .overlay(alignment: .topTrailing) {
                            Button {
                                withAnimation(.easeOut(duration: 0.15)) { ui.draftImage = nil }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.icon(7.5, .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 16, height: 16)
                                    .background(Circle().fill(Color.black.opacity(0.5)))
                            }
                            .buttonStyle(.plain).handCursor()
                            .offset(x: 6, y: -6)
                            .help("移除图片")
                        }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("图片已附加")
                            .font(.ui(T.auxSize, .medium))
                            .foregroundStyle(ui.paper.ink.opacity(0.78))
                        Text("会和文字一起添加到墙上")
                            .font(.ui(T.captionSize))
                            .foregroundStyle(ui.paper.ink.opacity(T.paperHintAlpha))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 10)
                .transition(.opacity)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    paperTrack
                    tagChips
                    Spacer(minLength: 0)
                    Text("\(store.hotkeys.newNote.display) 随手记")
                        .font(.ui(T.captionSize))
                        .foregroundStyle(ui.paper.ink.opacity(T.paperHintAlpha))
                        .fixedSize()
                    composerSaveControls
                }
                HStack(spacing: 12) {
                    paperTrack
                    tagChips
                    Spacer(minLength: 0)
                    composerSaveControls
                }
                VStack(alignment: .leading, spacing: 8) {
                    tagChips
                    HStack(spacing: 12) {
                        paperTrack
                        Spacer(minLength: 0)
                        composerSaveControls
                    }
                }
            }
            .padding(.top, 12)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(ui.paper.paper)
                .shadow(color: T.cardShadow, radius: 12, y: 6)
        )
        .overlay(
            // 顶部受光：与卡片同一套光源，英雄纸是墙上最大的一张纸。
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.04)],
                                     startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        )
        // 拖图进来：和 ⌘V 等价。没有这个高亮，用户不知道纸面能接图。
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ui.paper.ink.opacity(ui.draftDropTargeted ? 0.30 : 0),
                              lineWidth: 2)
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(T.accent.opacity(ui.composerPulsing ? 0.55 : 0),
                              lineWidth: 1.5)
                .allowsHitTesting(false)
        )
        .animation(.easeOut(duration: 0.45), value: ui.composerPulsing)
        .onDrop(of: [.fileURL, .image], isTargeted: ui.bind(\.draftDropTargeted)) { providers in
            guard let provider = providers.first else { return false }
            ImageStore.loadImage(from: provider) { img in
                guard let img else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    ui.draftImage = img
                }
            }
            return true
        }
        .measureWall(.composer)
    }

    /// 刚捕捉的胶囊：从任何入口（⌥ Space / 边缘 / 刘海 / 英雄纸）新添的便签，
    /// 先在这排躺一会儿，点开继续写，× 只是从这排拿掉、墙上的便签不动。
    private var capsulesRow: some View {
        let caps = store.recentCaptures.compactMap { id in
            store.notes.first(where: { $0.id == id && $0.deletedAt == nil })
        }
        return Group {
            if !caps.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(caps) { note in
                            capsule(note)
                        }
                        Text("点开最近的便签继续写")
                            .font(.ui(T.auxSize))
                            .foregroundStyle(T.textDim)
                            .padding(.leading, 4)
                    }
                }
                .padding(.top, 12)
            }
        }
    }

    private func capsule(_ note: Note) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(note.paper.paper)
                .frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(T.line, lineWidth: 0.8))
            Text(capsuleTitle(note))
                .font(.ui(T.auxSize))
                .foregroundStyle(T.textDim)
                .lineLimit(1)
                .frame(maxWidth: 180)
            Button { store.dismissRecentCapture(note.id) } label: {
                Image(systemName: "xmark")
                    .font(.icon(8, .bold))
                    .foregroundStyle(T.textFaint)
            }
            .buttonStyle(.plain)
            .handCursor()
            .help("从这排拿掉（便签还在墙上）")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Capsule().fill(T.inset))
        .overlay(Capsule().strokeBorder(T.line, lineWidth: 0.8))
        .contentShape(Capsule())
        .onTapGesture {
            ui.editing = note
            ui.showDetail = true
        }
        .handCursor()
    }

    private func capsuleTitle(_ note: Note) -> String {
        if note.isLocked { return "已锁定的便签" }
        let line = note.text.components(separatedBy: "\n")
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        if !line.isEmpty { return line }
        if note.image != nil { return "图片便签" }
        return "空便签"
    }

    private var composerSaveControls: some View {
        HStack(spacing: 12) {
            TemporaryButton(enabled: $ui.temporary, paper: ui.paper)
            Text("⌘ ↩")
                .font(.ui(T.captionSize))
                .foregroundStyle(ui.paper.ink.opacity(T.paperHintAlpha))
            // 输入法组字期间 draft 仍是旧值，提交时由 commitDraft 读取编辑器并判断空态。
            Button(action: commitDraft) {
                Text("记下来")
            }
            .buttonStyle(PillButtonStyle(bg: ui.paper.ink.opacity(0.85),
                                         fg: ui.paper.paper,
                                         height: 28, hPad: 14)).handCursor()
        }
        .fixedSize()
    }

    /// 每种记录类型都可直接选择，待办会在保存时转成清单。
    private var tagChips: some View {
        HStack(spacing: 2) {
            ForEach(["灵感", "想法", "待办", "资料", "参考"], id: \.self) { t in
                Button { ui.tag = t } label: {
                    Text(t)
                        .font(.ui(T.metaSize))
                        .foregroundStyle(ui.tag == t ? ui.paper.ink.opacity(0.85)
                                                     : ui.paper.ink.opacity(T.paperHintAlpha))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 24)
                        .background(
                            Capsule().fill(ui.tag == t ? ui.paper.ink.opacity(0.11) : Color.clear)
                        )
                }
                .buttonStyle(.plain).handCursor()
                .help(t == "待办" ? "每行会自动变成可勾选项" : "记录类型，用于筛选和归类")
            }
        }
    }

    /// 六个色块必须垫在一条比纸面更深的轨道里，否则黄色色块和黄色纸面会重合。
    /// 色块是圆角方形而不是圆形：真实的便签纸就是方的，方形色块能被直接读成「一张纸」。
    private var paperTrack: some View {
        HStack(spacing: 0) {
            ForEach(Paper.allCases) { p in
                Button {
                    ui.paper = p
                } label: {
                    PaperSwatch(paper: p, ink: ui.paper.ink,
                                selected: ui.paper == p, side: 17, cell: 24)
                }
                .buttonStyle(.plain).handCursor()
                .accessibilityLabel("换成\(p.title)纸")
                .help(p.title)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(ui.paper.ink.opacity(0.105))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(ui.paper.ink.opacity(0.07), lineWidth: 1)
                )
        )
    }

    // MARK: 筛选行

    /// 第二行：类型 chips + 筛选气泡 + 清除 | 排序 + 网格/列表切换。
    /// 颜色 / 时间 / 状态三个维度收进「筛选」气泡，不在工具栏上排一排占地方。
    private var filterRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                contentFilterChips
                filterActions
                Spacer(minLength: 6)
                viewActions
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    contentFilterChips
                    Spacer(minLength: 0)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        filterActions
                        Spacer(minLength: 6)
                        viewActions
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        filterActions
                        HStack {
                            Spacer(minLength: 0)
                            viewActions
                        }
                    }
                }
            }
        }
        .measureWall(.filters)
    }

    private var contentFilterChips: some View {
        HStack(spacing: 6) {
            ForEach(ContentFilter.allCases) { f in
                Button { store.contentFilter = f } label: {
                    ChipLabel(text: f.title, active: store.contentFilter == f)
                }
                .buttonStyle(.plain).handCursor()
                .measureWall(f == .checklist ? .checkFilter : f == .all ? .allFilter : .otherFilter)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var filterActions: some View {
        HStack(spacing: 6) {
            if let tag = store.tagFilter {
                Button { store.tagFilter = nil } label: {
                    HStack(spacing: 5) {
                        Text("#\(tag)")
                            .font(.ui(T.auxSize))
                            .lineLimit(1)
                            .frame(maxWidth: 100)
                        Image(systemName: "xmark").font(.icon(8, .bold))
                    }
                    .foregroundStyle(T.accent)
                    .frame(height: 26)
                    .padding(.horizontal, 10)
                    .background(Capsule().fill(T.accent.opacity(0.12)))
                }
                .buttonStyle(.plain).handCursor()
            }

            filterPopoverButton

            if store.hasActiveFilters {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) { store.clearFilters() }
                } label: {
                    Text("清除")
                        .font(.ui(T.metaSize))
                        .foregroundStyle(T.textFaint)
                        .frame(height: 26)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain).handCursor()
                .help("清除全部筛选")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var viewActions: some View {
        HStack(spacing: 6) {
            pinnedListButton
            sortMenu
            viewToggle
            modeToggle
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// 墙顶「已钉」入口（设计 §5 审评 1）：常驻在排序菜单旁边，有几张钉着就写几张；
    /// 点开列出全部已钉便签，可逐个取下 / 全部取下。没有已钉的也看得见——
    /// 入口常驻，不藏。chip 不走 active 态：FilterChip 的 active 会画一个 ×，
    /// 意思是「点它取消筛选」，点这里是打开列表，不是取消钉住。
    @ViewBuilder
    private var pinnedListButton: some View {
        if RenderFlags.snapshot {
            FilterChip(title: pinnedChipTitle, symbol: "pin")
        } else {
            Button { ui.showPinnedPopover.toggle() } label: {
                FilterChip(title: pinnedChipTitle, symbol: "pin")
            }
            .buttonStyle(.plain).handCursor()
            .help("已钉到桌面的便签")
            .popover(isPresented: ui.bind(\.showPinnedPopover), arrowEdge: .bottom) {
                PinnedNotesPopover()
                    .environmentObject(store)
            }
        }
    }

    private var pinnedChipTitle: String {
        // 计数与列表同源：列表行是活便签的 join（PinnedNotesPopover.pinnedNotes），
        // 直接数 desktopPins 会把指向已删便签的脏 pin 也算进去，chip 与列表对不上。
        let count = PinnedNotesPopover.pinnedNotes(in: store).count
        return count == 0 ? "已钉" : "已钉 \(count)"
    }

    @ViewBuilder
    private var filterPopoverButton: some View {
        let active = !store.paperFilter.isEmpty || store.timeFilter != .any || store.statusFilter != .all || store.tagFilter != nil
        if RenderFlags.snapshot {
            FilterChip(title: "筛选", symbol: "line.3.horizontal.decrease", active: active)
        } else {
            Button { ui.showFilterPopover.toggle() } label: {
                FilterChip(title: "筛选", symbol: "line.3.horizontal.decrease", active: active)
            }
            .buttonStyle(.plain).handCursor()
            .measureWall(.filterTrigger)
            .help("按颜色、时间、状态筛选")
            .popover(isPresented: ui.bind(\.showFilterPopover), arrowEdge: .bottom) {
                WallFilterPanel().coordinateSpace(name: "wallContent")
            }
        }
    }



    /// 网格是桌面，列表是紧凑行。切视图不丢筛选与排序，只换排布。
    private var viewToggle: some View {
        HStack(spacing: 0) {
            Button { store.viewMode = .grid } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.icon(12))
                    .foregroundStyle(store.viewMode == .grid ? T.text : T.textDim)
                    .frame(width: 30, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(store.viewMode == .grid ? T.chipActive : Color.clear)
                    )
            }
            .buttonStyle(.plain).handCursor().help("网格视图")
            Button { store.viewMode = .list } label: {
                Image(systemName: "list.bullet")
                    .font(.icon(12))
                    .foregroundStyle(store.viewMode == .list ? T.text : T.textDim)
                    .frame(width: 30, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(store.viewMode == .list ? T.chipActive : Color.clear)
                    )
            }
            .buttonStyle(.plain).handCursor().help("列表视图")
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(T.inset)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(T.line, lineWidth: 0.8)
                )
        )
    }

    /// 整齐 / 旋转两种墙面。切模式不丢筛选与排序，只换倾斜与间距。
    private var modeToggle: some View {
        HStack(spacing: 0) {
            Button { store.neatMode = true } label: {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.icon(12))
                    .foregroundStyle(store.neatMode ? T.text : T.textDim)
                    .frame(width: 30, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(store.neatMode ? T.chipActive : Color.clear)
                    )
            }
            .buttonStyle(.plain).handCursor().help("整齐显示")
            .accessibilityLabel("整齐排列")
            Button { store.neatMode = false } label: {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .font(.icon(12))
                    .foregroundStyle(!store.neatMode ? T.text : T.textDim)
                    .frame(width: 30, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(!store.neatMode ? T.chipActive : Color.clear)
                    )
            }
            .buttonStyle(.plain).handCursor().help("旋转显示")
            .accessibilityLabel("自由旋转")
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(T.inset)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(T.line, lineWidth: 0.8)
                )
        )
    }

    @ViewBuilder
    private var sortMenu: some View {
        if RenderFlags.snapshot {
            FilterChip(title: store.sortMode.title, symbol: store.sortMode.symbol)
        } else {
            PaperMenu(items: SortMode.allCases.map { mode in
                PaperItem(title: mode.title, icon: mode.symbol, checked: mode == store.sortMode) {
                    store.sortMode = mode
                }
            }) {
                FilterChip(title: store.sortMode.title, symbol: store.sortMode.symbol)
            }
            .fixedSize().measureWall(.sortTrigger)
        }
    }

    // MARK: 便签区（网格 / 列表）

    @ViewBuilder
    private var notesArea: some View {
        let notes = store.visibleNotes
        if notes.isEmpty {
            if ui.hidesComposer || store.firstUse != .write || store.hasActiveFilters || store.smartView != nil || !store.searchText.isEmpty {
                emptyState
            }
        } else if store.viewMode == .list {
            // 列表是用来扫的：紧凑行、无旋转、无拖拽重排。
            LazyVStack(spacing: 8) {
                ForEach(notes) { note in
                    listCard(note)
                }
            }
            .padding(.top, 20)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: notes.map(\.id))
        } else {
            // 默认 3 列：两列时卡片被拉到 ~450pt 宽，太大、不像一面便签墙
            MasonryLayout(preferredColumns: 3, minColumnWidth: 260,
                          wideColumnWidth: 320, maxColumns: 4,
                          gap: store.neatMode ? 20 : 8) {
                ForEach(notes) { note in
                    card(note)
                }
                if !ui.browsing { ghostSlot }
            }
            .padding(.top, 20)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: notes.map(\.id))
        }
    }

    /// 虚线空位：墙上的最后一个格子永远留给「下一个灵感」。点它把焦点抢回英雄纸。
    private var ghostSlot: some View {
        Button {
            ui.revealComposer()
            pulseComposer()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.icon(12, .medium))
                Text("把下一个灵感贴在这里")
                    .font(.ui(13))
            }
            .foregroundStyle(T.textFaint)
            .frame(maxWidth: .infinity, minHeight: 120)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(T.textFaint.opacity(0.5),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .handCursor()
        .help("在英雄纸上开始写")
    }

    /// 列表视图的紧凑行：与卡片共用同一套操作（打开 / 置顶 / 收藏 / 复制 / 删除），
    /// 只是不旋转、不贴胶带、不拖拽。
    private func listCard(_ note: Note) -> some View {
        // 注意：NoteCard 是 memberwise 初始化，实参顺序必须跟属性声明顺序一致
        // （onOpen 在 tilt/neat/isNew/compact 之前），否则编译报错
        // "argument 'onOpen' must precede argument 'compact'"。
        NoteCard(
            note: note,
            walls: orderedWalls,
            onOpen: {
                ui.editing = note
                ui.showDetail = true
            },
            onToggleCheck: { itemID in
                store.toggleCheck(noteID: note.id, itemID: itemID)
            },
            onPin: { withAnimation { store.togglePin(note.id) } },
            onDelete: { delete(note) },
            onLock: { withAnimation { _ = store.lock(note.id) } },
            onUnlock: { unlock(note) },
            onRemoveLock: { removeLock(note) },
            isTemporarilyUnlocked: store.isTemporarilyUnlocked(note.id),
            onMoveToWall: { moveToWall(note.id, $0) },
            canLock: store.canLock(note),
            showCheckCount: store.checkCountVisible,
            neat: store.neatMode,
            compact: true,
            onFavorite: { withAnimation { store.toggleFavorite(note.id) } },
            fontScale: store.fontScale,
            onToggleDesktopPin: {
                store.isDesktopPinned(note.id)
                    ? store.unpinFromDesktop(note.id)
                    : store.pinToDesktop(note.id, frame: nil, displayID: nil)
            },
            isDesktopPinned: store.isDesktopPinned(note.id),
            canDesktopPin: store.canDesktopPin(note)
        )
    }

    @ViewBuilder
    private func card(_ note: Note) -> some View {
        if RenderFlags.snapshot {
            // 离屏渲染时 onDrop 会画一块黄色占位（截图里是卡片角上的黄边），截图路径不挂
            cardBody(note)
        } else {
            cardBody(note)
                .onDrop(of: [.plainText], delegate: NoteDropDelegate(
                    noteID: note.id,
                    drag: dragState,
                    onDrop: { source, target in drop(source, onto: target) },
                    onMove: { _ in }))
        }
    }

    private func cardBody(_ note: Note) -> some View {
        // 实参顺序跟 NoteCard 属性声明顺序一致（见 listCard 的注释）。
        NoteCard(
            note: note,
            walls: orderedWalls,
            isDragging: dragState.source == note.id,
            onOpen: {
                ui.editing = note
                ui.showDetail = true
            },
            onToggleCheck: { itemID in
                store.toggleCheck(noteID: note.id, itemID: itemID)
            },
            onPin: { withAnimation { store.togglePin(note.id) } },
            onDelete: { delete(note) },
            onLock: { withAnimation { _ = store.lock(note.id) } },
            onUnlock: { unlock(note) },
            onRemoveLock: { removeLock(note) },
            isTemporarilyUnlocked: store.isTemporarilyUnlocked(note.id),
            onMoveToWall: { moveToWall(note.id, $0) },
            onDragBegin: { dragState.begin(note.id) },
            canLock: store.canLock(note),
            showCheckCount: store.checkCountVisible,
            tilt: true,
            neat: store.neatMode,
            isNew: note.id == store.lastAddedID,
            onFavorite: { withAnimation { store.toggleFavorite(note.id) } },
            fontScale: store.fontScale,
            onToggleDesktopPin: {
                store.isDesktopPinned(note.id)
                    ? store.unpinFromDesktop(note.id)
                    : store.pinToDesktop(note.id, frame: nil, displayID: nil)
            },
            isDesktopPinned: store.isDesktopPinned(note.id),
            canDesktopPin: store.canDesktopPin(note)
        )
        // 卡片高度要从真实布局里量：判断「落在上半还是下半」需要它，
        // 而便签高度完全由内容决定，没有固定值可写
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { dragState.heights[note.id] = proxy.size.height }
                    .onChange(of: proxy.size.height) { h in
                        dragState.heights[note.id] = h
                    }
            }
        )
        .overlay(alignment: .top) { dropLine(note, after: false) }
        .overlay(alignment: .bottom) { dropLine(note, after: true) }
    }

    /// 插入指示线：画在卡片外侧的间隙里，不盖住正文
    @ViewBuilder
    private func dropLine(_ note: Note, after: Bool) -> some View {
        if NoteDrop.side(dragState.target, for: note.id) == after {
            Capsule()
                .fill(T.accent)
                .frame(height: 3)
                .padding(.horizontal, 6)
                .offset(y: after ? 6 : -6)
                .shadow(color: T.accent.opacity(0.45), radius: 3)
                .transition(.opacity)
        }
    }

    private var emptyState: some View {
        // 四种空态共用同一个 VStack：之前是两个 return 分支，底层类型对不上，
        // 编译报 "opaque return type 'some View' ... do not have matching underlying types"。
        // 桌面便签尚未实现：诚实说明，不放一个点不开的假入口。
        let filtered = store.hasActiveFilters || !store.searchText.isEmpty
        let icon: String
        let title: String
        let subtitle: String
        let showEdgeButton: Bool
        switch store.smartView {
        case .desktop:
            icon = "macwindow"
            title = "桌面便签即将推出"
            subtitle = "把重要的便签钉在桌面上，始终可见。先用屏幕边缘条顶一顶——它就在屏幕边上。"
            showEdgeButton = true
        case .favorites:
            icon = filtered ? "line.3.horizontal.decrease.circle" : "square.on.square.dashed"
            title = filtered ? "没有符合条件的便签" : "还没有收藏的便签"
            subtitle = filtered ? "试试放宽筛选条件" : "在卡片菜单里点「收藏」，它就会出现在这里"
            showEdgeButton = false
        case .recent:
            icon = filtered ? "line.3.horizontal.decrease.circle" : "square.on.square.dashed"
            title = filtered ? "没有符合条件的便签" : "最近 30 天没有动过的便签"
            subtitle = filtered ? "试试放宽筛选条件" : "改一张旧便签，它就会出现在这里"
            showEdgeButton = false
        case .none:
            icon = filtered ? "line.3.horizontal.decrease.circle" : "square.on.square.dashed"
            title = filtered ? "没有符合条件的便签" : "这面墙还是空的"
            subtitle = filtered ? "试试放宽筛选条件" : ui.hidesComposer ? "按 \(store.hotkeys.newNote.display) 随手记一条" : "按 \(store.hotkeys.newNote.display) 随手记一条，或直接在上面输入"
            showEdgeButton = false
        }
        return VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.icon(28, .semibold))
                .foregroundStyle(T.textFaint)
            Text(title)
                .font(.ui(14, .medium))
                .foregroundStyle(T.textDim)
            Text(subtitle)
                .font(.ui(T.auxSize))
                .foregroundStyle(T.textDim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            if showEdgeButton {
                Button("去设置里打开边缘条") {
                    ui.settingsSection = .edge
                    ui.showSettings = true
                }
                    .buttonStyle(GhostButtonStyle(height: 26, hPad: 12)).handCursor()
                    .padding(.top, 4)
            }
            if store.hasActiveFilters {
                Button("清除筛选") { withAnimation { store.clearFilters() } }
                    .buttonStyle(GhostButtonStyle(height: 26, hPad: 12)).handCursor()
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    // MARK: Toast

    @ViewBuilder
    private var toastBar: some View {
        if let message = toast.message {
            HStack(spacing: 10) {
                Text(message)
                    .font(.ui(T.auxSize))
                    .foregroundStyle(T.text)
                if let action = toast.actionTitle {
                    Button(action) { toast.runAction() }
                        .buttonStyle(PillButtonStyle(bg: T.insetPressed, fg: T.accent,
                                                     height: 24, hPad: 10)).handCursor()
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, toast.actionTitle == nil ? 14 : 8)
            .frame(height: 38)
            .background(
                Capsule()
                    .fill(T.float)
                    .overlay(Capsule().strokeBorder(T.lineStrong, lineWidth: 0.8))
                    .shadow(color: Color.dyn(0x000000, 0x000000,
                                             lightAlpha: 0.16, darkAlpha: 0.45), radius: 10, y: 4)
            )
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: 动作

    /// 卡片上点「已锁定」→ Touch ID → 解开后直接进详情，省掉一次额外点击。
    /// 解不开时不开详情：密钥换了也只在原地用 Toast 说明原因，锁着的便签
    /// 不因为「打不开的原因要解释」就被打开。
    private func unlock(_ note: Note) {
        store.unlock(note.id) { ok in
            guard let fresh = store.notes.first(where: { $0.id == note.id }) else { return }
            guard UnlockPresentation.shouldOpenDetail(unlockOK: ok, isLocked: fresh.isLocked) else {
                if store.keyStale {
                    // 文案复用详情页 lockedBody 里 keyStale 那行，不新写。
                    ToastCenter.shared.show("内容已无法解密：主密钥换过了。")
                }
                return
            }
            ui.editing = fresh
            ui.showDetail = true
        }
    }

    /// 卡片菜单「取消锁定…」/「取消锁定」：不打开详情页，原地完成。
    /// 点按时才查验证可用性：不可用时 Toast 给原因 + 解决办法，不静默失败；
    /// 成功弹 Toast「已取消锁定」，5 秒内可点「重新锁定」撤销（重新上锁不用验证）。
    /// 注意：show 的签名是 show(_:actionTitle:action:seconds:)，
    /// seconds 显式传参时闭包必须写进显式的 action: 标签，尾随闭包会被当成传给 seconds（0.3.7 教训）。
    private func removeLock(_ note: Note) {
        if let reason = store.authUnavailableReason {
            ToastCenter.shared.show(reason, seconds: 6)
            return
        }
        store.removeLock(note.id) { ok in
            guard ok else { return }
            ToastCenter.shared.show("已取消锁定", actionTitle: "重新锁定",
                                    action: { _ = store.lock(note.id) }, seconds: 5)
        }
    }

    private func delete(_ note: Note) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            store.delete(note.id)
        }
        ToastCenter.shared.show("已移到回收站", actionTitle: "撤销") { _ = store.undo() }
    }

    private func moveToWall(_ noteID: UUID, _ wallID: UUID) {
        guard let wall = store.walls.first(where: { $0.id == wallID }) else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            store.move(noteID, to: wallID)
        }
        ToastCenter.shared.show("已移到「\(wall.name)」", actionTitle: "撤销") { _ = store.undo() }
    }

    private func drop(_ source: UUID, onto target: DropTarget) {
        let wasManual = store.sortMode == .manual
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            store.reorder(source, droppingOn: target)
        }
        // 手动拖过之后要明确告诉用户「排序方式变了」，否则他会以为按时间排序坏了
        if !wasManual {
            ToastCenter.shared.show("已切换为手动排序", actionTitle: "撤销") { _ = store.undo() }
        }
    }

    private func commitDraft() {
        if ui.hidesComposer { ui.revealComposer(); return }
        // 0.3.7：正文以英雄纸 NSTextView 的实时文本为准（组字中的拼音也在 string 里），
        // 不要只信 ui.draft——组字期间它还是旧值，按钮就是这么被锁死的。
        // 先读后收组字态：unmarkText 的语义（提交还是丢弃）不影响已读到的串。
        let tv = composerText.textView ?? (NSApp.keyWindow?.firstResponder as? NSTextView)
        let liveText = tv?.string
        if let tv, tv.hasMarkedText() { tv.unmarkText() }
        guard let text = ComposerDraft.resolve(liveText: liveText, draft: ui.draft,
                                               hasImage: ui.draftImage != nil) else {
            ToastCenter.shared.show("先写点什么再记下来")
            return
        }
        // 待办自动转清单已收进 Store.add（P2-19），这里不再 inline 判断。
        var image: NoteImage? = nil
        if let ns = ui.draftImage {
            if let saved = ImageStore.save(ns) {
                image = saved
            } else if text.isEmpty {
                // 只有图、图又没存下来：没东西可存，别清空草稿（P1-10）。
                ToastCenter.shared.show("图片保存失败")
                return
            } else {
                ToastCenter.shared.show("图片保存失败，只保存了文字")
            }
        }
        let firstNote = store.firstUse == .write
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            store.add(text: text, paper: ui.paper, tag: ui.tag, image: image, temporary: ui.temporary)
        }
        ui.temporary = false
        ui.draft = ""
        // 直接清掉 NSTextView 里的串：只清 ui.draft 要等下一次重算才回写，
        // 那一帧没来之前旧文还在，下次组字提交会把它复活（P0-8）。
        if let tv, !tv.string.isEmpty, !tv.hasMarkedText() { tv.string = "" }
        withAnimation(.easeOut(duration: 0.15)) { ui.draftImage = nil }
        // 首张便签已有持久的成功提示，勿再遮住窄窗口下方的便签。
        if !firstNote { ToastCenter.shared.show("已记下来") }
        // 点按钮那一下焦点可能已不在纸上：把焦点抢回来，用户才能接着写。
        ui.focusComposerToken += 1
    }

    /// 点「新建便签」/ 虚线空位时给英雄纸一个 0.9s 描边脉冲。
    private func pulseComposer() {
        ui.composerPulsing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { ui.composerPulsing = false }
    }

    /// 详情页里 ⌘V：把图片贴到当前便签上（已有图就替换，旧文件一并删掉）
    private func attachImageToNote(_ note: Note) {
        guard let img = ImageStore.imageFromPasteboard(),
              let saved = ImageStore.save(img) else {
            ToastCenter.shared.show("剪贴板里没有可用的图片")
            return
        }
        let hadImage = note.image != nil
        var updated = note
        if let old = note.image { ImageStore.delete(old) }
        updated.image = saved
        store.update(updated)
        ui.editing = updated
        ToastCenter.shared.show(hadImage ? "已替换图片" : "已粘贴图片")
    }
}

// MARK: - 已钉列表

/// 墙顶「已钉」弹出列表（Task 4）：列出全部已钉便签，可逐个取下 / 全部取下。
/// 取下 ≠ 删除，便签还在墙上。行只认还活着的便签：pin 指向的便签被删 /
/// 找不到了就不显示（删的钩子本来就会取下，这里是第二道防线，不让脏 pin 露出来）。
struct PinnedNotesPopover: View {
    @EnvironmentObject private var store: AppStore

    /// 列表的行模型：desktopPins 与活便签的 join。抽成静态函数，
    /// --desktoptest 直接断言它，不复制一份 join 逻辑进测试。
    static func pinnedNotes(in store: AppStore) -> [Note] {
        store.desktopPins.compactMap { pin in
            store.notes.first(where: { $0.id == pin.noteID && $0.deletedAt == nil })
        }
    }

    private var rows: [Note] { Self.pinnedNotes(in: store) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(rows.isEmpty ? "桌面上没有钉住的便签" : "已钉到桌面（\(rows.count)）")
                    .font(.ui(13, .semibold))
                    .foregroundStyle(T.text)
                Spacer()
                if !rows.isEmpty {
                    Button("全部取下") {
                        for note in rows { store.unpinFromDesktop(note.id) }
                    }
                    .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                    .help("把全部已钉的便签从桌面取下（便签还在墙上）")
                    .desktopPinTestTarget("全部取下")
                }
            }
            .padding(.bottom, rows.isEmpty ? 0 : 10)
            if !rows.isEmpty {
                Divider().overlay(T.line)
                ForEach(rows) { note in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(note.paper.paper)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(T.line, lineWidth: 0.8))
                        Text(pinnedTitle(note))
                            .font(.ui(T.auxSize))
                            .foregroundStyle(T.textDim)
                            .lineLimit(1)
                            .frame(maxWidth: 180, alignment: .leading)
                        Spacer(minLength: 8)
                        Button("取下") { store.unpinFromDesktop(note.id) }
                            .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                            .help("从桌面取下（便签还在墙上）")
                            .desktopPinTestTarget("取下")
                    }
                    .padding(.vertical, 7)
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(T.float)
    }

    /// 行标题与墙上胶囊同款读法（WallContent.capsuleTitle）：首行 / 图片 / 空。
    /// 锁定的便签不露内容——列表里理论上不会出现（锁了会自动取下），
    /// 万一出现也只显示「已锁定的便签」。
    private func pinnedTitle(_ note: Note) -> String {
        if note.isLocked { return "已锁定的便签" }
        let line = note.text.components(separatedBy: "\n")
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        if !line.isEmpty { return line }
        if note.image != nil { return "图片便签" }
        return "空便签"
    }
}

// MARK: - 颜色筛选面板

struct WallFilterPanel: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ColorFilterPanel().environmentObject(store)
            HStack(alignment: .top, spacing: 12) {
                filterField("时间") {
                    PaperChoice(name: "时间", selection: store.bind(\.timeFilter), options: TimeFilter.allCases.map { ($0, $0.title) }).measureWall(.timeChoice)
                }
                filterField("状态") {
                    PaperChoice(name: "状态", selection: store.bind(\.statusFilter), options: StatusFilter.allCases.map { ($0, $0.title) })
                }
                if !store.allTags.isEmpty {
                    filterField("标签") {
                        PaperChoice(name: "标签", selection: Binding(
                            get: { store.tagFilter ?? "" },
                            set: { store.tagFilter = $0.isEmpty ? nil : $0 }),
                            options: [("", "全部标签")] + store.allTags.map { ($0, $0) })
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 392, alignment: .leading)
        .background(T.float)
    }

    private func filterField<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.ui(T.metaSize, .medium)).foregroundStyle(T.textDim)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ColorFilterPanel: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("按纸色筛选")
                .font(.ui(T.metaSize, .medium))
                .foregroundStyle(T.textDim)
            HStack(spacing: 4) {
                ForEach(Paper.allCases) { p in
                    let on = store.paperFilter.papers.contains(p)
                    Button { store.paperFilter.toggle(p) } label: {
                        VStack(spacing: 5) {
                            PaperSwatch(paper: p, ink: T.text, selected: on, side: 22, cell: 30)
                            Text(p.title)
                                .font(.ui(T.captionSize))
                                .foregroundStyle(on ? T.text : T.textFaint)
                        }
                        .frame(width: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).handCursor()
                    .help(p.title)
                }
            }
            if !store.paperFilter.isEmpty {
                Button("清除颜色") { store.paperFilter.papers = [] }
                    .buttonStyle(GhostButtonStyle(height: 24, hPad: 8)).handCursor()
            }
        }
    }
}

// MARK: - 键位监听

/// ⌘↩ 保存、⌘⇧↑↓ 翻转排序、⌘Z 撤销。用本地监听而不是 Button 快捷键，
/// 因为焦点在 TextEditor 里时命令菜单收不到按键。
final class KeyMonitor {
    static let shared = KeyMonitor()
    private var monitor: Any?
    private var handlers: [(NSEvent) -> Bool] = []

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            for h in self.handlers where h(event) { return nil }
            return event
        }
    }

    func add(_ handler: @escaping (NSEvent) -> Bool) {
        handlers.append(handler)
    }

    func clear() { handlers.removeAll() }
}
