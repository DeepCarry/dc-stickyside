import SwiftUI
import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers
import ServiceManagement

// MARK: - 便签详情

final class NoteDraftBox: ObservableObject {
    @Published var note: Note
    init(_ note: Note) { self.note = note }
}

struct NoteDetailSheet: View {
    @EnvironmentObject private var store: AppStore
    @StateObject private var box: NoteDraftBox
    /// 清单/编辑双模式的开关（P1-3）：默认打勾模式，点“编辑”切回纯文本。
    @State private var isEditingText = false
    /// 详情编辑器抢焦点用（0.3.11 §1）：点“编辑”切到文本模式时 +1，
    /// 与英雄纸的 focusComposerToken 同款机制。
    @State private var focusDetailToken = 0
    /// 关详情时的脏比较基准（P2-20）：onDisappear 只在草稿真改过时写回。
    private let original: Note
    /// save() 已写回过：onDisappear 不再重复写回（updatedAt 会被 bump 两次，排序会抖）。
    @State private var savedOnClose = false
    @State private var liveSaveTask: Task<Void, Never>?
    @State private var desktopTextBaseline: String
    private let liveSave: Bool
    var onClose: () -> Void

    init(note: Note, onClose: @escaping () -> Void, liveSave: Bool = false) {
        self.original = note
        _box = StateObject(wrappedValue: NoteDraftBox(note))
        _desktopTextBaseline = State(initialValue: note.text)
        self.onClose = onClose
        self.liveSave = liveSave
    }

    private var draft: Note { box.note }

    private func scheduleLiveSave() {
        guard liveSave else { return }
        liveSaveTask?.cancel()
        liveSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            saveDesktopDraft()
        }
    }

    private func saveDesktopDraft(tag: String? = nil, paper: Paper? = nil) {
        guard var fresh = liveDraft, !fresh.isLocked, fresh.deletedAt == nil else { return }
        // Merge only edited fields into the latest note, including when the panel closes.
        let changedText = draft.text != desktopTextBaseline
        guard changedText || tag != nil || paper != nil else { return }
        if changedText {
            desktopTextBaseline = draft.text
            fresh.text = Checklist.autoComplete(draft.text)
        }
        if let tag { fresh.tag = tag }
        if let paper { fresh.paper = paper }
        store.update(fresh)
    }

    var body: some View {
        Group {
            if liveSave {
                GeometryReader { geometry in
                    detailContent(imageHeight: min(220, geometry.size.height * 0.28))
                }
            } else {
                detailContent(imageHeight: 220)
            }
        }
        .background(lockShortcut)
        // liveSave：正文一改就防抖写回（scheduleLiveSave 里 350ms 后调 store.update）。
        .onChange(of: box.note.text) { _ in scheduleLiveSave() }
        // ⌘V 粘图是在主界面的键盘监听里做的（它才拿得到全局按键），
        // 这里把 store 里的新图同步进来——box 是独立副本，不同步就看不到刚贴的图。
        .onReceive(store.$notes) { notes in
            guard let fresh = notes.first(where: { $0.id == box.note.id }) else { return }
            if fresh.image?.fileName != box.note.image?.fileName { box.note.image = fresh.image }
            if liveSave {
                if fresh.tag != box.note.tag { box.note.tag = fresh.tag }
                if fresh.paper != box.note.paper { box.note.paper = fresh.paper }
                if draft.text == desktopTextBaseline, fresh.text != draft.text {
                    desktopTextBaseline = fresh.text
                    box.note.text = fresh.text
                }
            }
        }
        .onDisappear {
            liveSaveTask?.cancel()
            if liveSave {
                // Closing can occur inside a store publisher. Read the committed note on the next turn.
                if draft.text != desktopTextBaseline {
                    Task { @MainActor in saveDesktopDraft() }
                }
                return
            }
            guard !savedOnClose, !box.note.isLocked, box.note != original else { return }
            var n = box.note
            n.text = Checklist.autoComplete(n.text)
            store.update(n)
        }
    }

    private func detailContent(imageHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if draft.isLocked {
                lockedBody
            } else {
                if !liveSave { topBar }
                if liveSave && draft.isChecklist { editToggleRow }
                editor
                if let img = draft.image, let ns = ThumbCache.shared.full(img) {
                    imageBlock(ns, maxHeight: imageHeight)
                }
                if liveSave { desktopFooter } else { footer }
            }
        }
        .padding(.horizontal, liveSave ? 12 : 24)
        .padding(.vertical, liveSave ? 6 : 24)
        .frame(width: liveSave ? nil : 520)
        .background {
            if !liveSave {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(draft.paper.paper)
            }
        }
        .overlay(alignment: .topTrailing) { if !liveSave { closeButton } }
    }

    /// ⌘⇧L 锁定。用隐藏按钮而不是全局键盘监听：全局监听要额外管注册/注销，
    /// 而键盘快捷键是窗口级的，sheet 一关自然失效，不会残留到主界面。
    private var lockShortcut: some View {
        Button("") { lockNow() }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(!store.canLock(draft))
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }

    /// 详情页也要拦：锁着的时候连编辑框都不该存在，而不是「显示出来但禁止编辑」。
    private var lockedBody: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 19, weight: .light))
                .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                .frame(width: 48, height: 48)
                .background(Circle().fill(draft.paper.ink.opacity(0.07)))

            VStack(spacing: 5) {
                Text("这张便签已锁定")
                    .font(.ui(14, .medium))
                    .foregroundStyle(draft.paper.ink.opacity(0.82))
                Text(store.keyStale
                     ? "内容已无法解密：主密钥换过了。"
                     : (store.authenticator.kind.available
                        ? "内容以密文保存在本机，解锁需要 \(store.authenticator.kind.title)。"
                        : "这台 Mac 上无法验证身份（没有 Touch ID，也没设登录密码），暂时打不开。"))
                    .font(.ui(T.auxSize))
                    .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button { unlock() } label: { Text("解锁") }
                .buttonStyle(PillButtonStyle(bg: draft.paper.ink.opacity(0.86),
                                             fg: draft.paper.paper, height: 30, hPad: 18)).handCursor()
            // 0.3.23：锁着的详情页也有「取消锁定…」——验一次即永久解锁，不必先解锁查看。
            // 按钮永不置灰（C12）：验证不可用时点按给原因，见 removeLockFromDetail()。
            Button { removeLockFromDetail() } label: { Text("取消锁定…") }
                .buttonStyle(PillButtonStyle(bg: draft.paper.ink.opacity(0.09), fg: draft.paper.ink, height: 30, hPad: 18)).handCursor()
                .accessibilityLabel("取消锁定这张便签")
                .help("验一次身份，这张便签以后不再自动上锁")

            if let at = draft.lockedAt {
                Text("锁定于 \(TimeLabel.card(at))")
                    .font(.ui(T.captionSize))
                    .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 44)
        .padding(.bottom, 40)
    }

    private func unlock() {
        if store.keyStale {
            ToastCenter.shared.show("内容已无法解密：主密钥换过了。")
            return
        }
        if let reason = store.authUnavailableReason {
            ToastCenter.shared.show(reason, seconds: 6)
            return
        }
        store.unlock(draft.id) { ok in
            guard ok, let fresh = store.notes.first(where: { $0.id == draft.id }) else { return }
            box.note = fresh
        }
    }

    /// 详情页里的取消锁定（锁着的详情页 + 页脚共用）：验一次即永久解锁，
    /// 成功后详情留在打开状态（内容已可见），Toast 带 5 秒「重新锁定」撤销。
    /// id 先取出来：Toast 的撤销闭包在 5 秒后才跑，届时再读 draft 不稳（P1-1 同款）。
    private func removeLockFromDetail() {
        let id = draft.id
        if draft.isLocked, let reason = store.authUnavailableReason {
            ToastCenter.shared.show(reason, seconds: 6)
            return
        }
        store.removeLock(id) { ok in
            guard ok, let fresh = store.notes.first(where: { $0.id == id }) else { return }
            box.note = fresh
            ToastCenter.shared.show("已取消锁定", actionTitle: "重新锁定",
                                    action: { _ = store.lock(id) }, seconds: 5)
        }
    }

    private func lockNow() {
        // 先保存再上锁：save() 会 onClose()，锁在关掉之后做；id 先取出来，
        // 不然 onClose 之后再读 draft 不稳（P1-1）。
        let id = draft.id
        if liveSave { saveDesktopDraft() } else { save() }
        _ = store.lock(id)
    }

    /// 页脚锁开关「未锁定」分支：点按即上锁。空便签与密钥坏了时锁不上，
    /// 点按要给一句话原因，不静默失败（C12 同款）。
    private func lockFooter() {
        guard store.canLock(draft) else {
            ToastCenter.shared.show(draft.hasContent ? "密钥出了问题，暂时无法上锁" : "空便签不用上锁")
            return
        }
        lockNow()
    }

    /// 页脚钉住按钮读活的 store 便签，不读草稿：草稿是打开那一刻的副本，
    /// 墙里刚锁 / 删了它，草稿还以为能钉（Task 4）。id 不会变，动作只用 id。
    private var liveDraft: Note? { store.notes.first(where: { $0.id == draft.id }) }

    /// 与卡片按钮同一条置灰规则：钉不上去、且没什么可取下时才置灰。
    /// 便签已被删（活便签找不到了）也置灰：没东西可钉。
    private var desktopPinDisabled: Bool {
        guard let live = liveDraft else { return true }
        return !store.canDesktopPin(live) && !store.isDesktopPinned(live.id)
    }

    /// 置灰时给真原因：锁定的说锁定、空的说空，活便签找不到了说已删除，
    /// 不拿一句假话糊过去。
    private var desktopPinHelp: String {
        guard let live = liveDraft else { return "这张便签已被删除" }
        if store.isDesktopPinned(draft.id) { return "从桌面取下（便签还在墙上）" }
        if live.isLocked { return "已锁定的便签不能钉到桌面" }
        if !live.hasContent { return "空便签不能钉到桌面" }
        return "钉到桌面"
    }

    /// 页脚钉住切换：已钉就取下，没钉就钉上。只改桌面状态，不关详情页。
    private func toggleDesktopPin() {
        let id = draft.id
        if store.isDesktopPinned(id) {
            store.unpinFromDesktop(id)
        } else {
            store.pinToDesktop(id, frame: nil, displayID: nil)
        }
    }

    private let detailTags = ["想法", "灵感", "待办", "资料", "参考"]

    private var topBar: some View {
        HStack(spacing: 8) {
            ForEach(detailTags, id: \.self) { tag in
                Button {
                    // 与英雄纸一致：永远选中一个，点已选中的不清空（P2-2）。
                    box.note.tag = tag
                } label: {
                    Text(tag)
                        .font(.ui(T.auxSize, .medium))
                        .foregroundStyle(draft.paper.ink.opacity(draft.tag == tag ? 1 : T.paperHintAlpha))
                        .frame(height: 24)
                        .padding(.horizontal, 9)
                        .background(
                            Capsule().fill(draft.paper.ink.opacity(draft.tag == tag ? 0.13 : 0))
                        )
                }
                .buttonStyle(.plain).handCursor()
            }
            Spacer(minLength: 8)
            if draft.isChecklist { editToggleRow }
            Color.clear.frame(width: 24, height: 24)
        }
        .measureWall(.detailTags)
        .padding(.bottom, 16)
    }

    /// 清单/编辑双模式（P1-3，照抄刘海详情的交互，不发明新交互）：
    /// 默认是可打勾的清单行，点“编辑”切回纯文本；两种模式同高 150，切换时详情页不跳尺寸。
    @ViewBuilder
    private var editor: some View {
        if isEditingText || !draft.isChecklist {
            editorBody
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if liveSave {
                        desktopChecklist
                    } else {
                        ForEach(Checklist.parse(draft.text)) { item in
                            checkRow(item)
                        }
                    }
                }
                .padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: liveSave ? 0 : 150, maxHeight: liveSave ? .infinity : 150)
        }
    }

    private var desktopChecklist: some View {
        let items = Dictionary(uniqueKeysWithValues: Checklist.parse(draft.text).map { ($0.lineIndex, $0) })
        let lines = draft.text.components(separatedBy: .newlines)
        return ForEach(lines.indices, id: \.self) { index in
            if let item = items[index] {
                checkRow(item)
            } else {
                Text(lines[index])
                    .font(.ui(13.5))
                    .foregroundStyle(draft.paper.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 原编辑器整体搬进来：占位 + PlainTextEditor，150 高度不变。
    private var editorBody: some View {
        ZStack(alignment: .topLeading) {
            if RenderFlags.snapshot {
                if draft.text.isEmpty {
                    Text("写点什么…")
                        .font(.ui(15))
                        .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                        // 与 TextEditor 的文字起点对齐，否则光标压在占位字上
                        .offset(x: EditorMetrics.textOrigin.width, y: EditorMetrics.textOrigin.height)
                }
                Text(draft.text)
                    .font(.ui(15))
                    .foregroundStyle(draft.paper.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: liveSave ? 0 : 150, maxHeight: liveSave ? .infinity : 150,
                           alignment: .topLeading)
                    .lineSpacing(5)
            } else {
                EditorPlaceholder(text: "写点什么…",
                                  color: draft.paper.ink.opacity(T.paperHintAlpha),
                                  fontSize: 15)
                    .frame(maxWidth: .infinity, minHeight: liveSave ? 0 : 150,
                           maxHeight: liveSave ? .infinity : 150,
                           alignment: .topLeading)
                    .allowsHitTesting(false)
                PlainTextEditor(text: box.bind(\.note.text), fontSize: 15,
                                ink: draft.paper.ink,
                                focusOnAppear: !liveSave || isEditingText, showsVerticalScroller: liveSave,
                                acceptsFirstClick: liveSave, focusToken: focusDetailToken)
                    .frame(minHeight: liveSave ? 0 : 150, maxHeight: liveSave ? .infinity : 150)
            }
        }
    }

    /// 清单行（P1-3，照抄刘海详情 checkRow 的视觉语言：圆圈/勾选圆圈 + 文字 + 完成删除线）。
    /// 打勾只改 box.note.text，不直接调 store.toggleCheck——详情页是草稿箱模型，
    /// 直接调会与关闭时 save() 的 store.update(box.note) 互相覆盖（P0-2 同根因）。
    /// 落盘唯一入口仍是 save()。
    private func checkRow(_ item: Checklist.Item) -> some View {
        Button { box.note.text = Checklist.toggle(box.note.text, itemID: item.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.icon(15))
                    .foregroundStyle(item.done ? draft.paper.ink : draft.paper.ink.opacity(T.paperHintAlpha))
                Text(item.text)
                    .font(.ui(13.5))
                    .foregroundStyle(item.done ? draft.paper.ink.opacity(T.paperHintAlpha) : draft.paper.ink)
                    .strikethrough(item.done, color: draft.paper.ink.opacity(T.paperHintAlpha))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).handCursor()
    }

    /// 清单/编辑模式切换（P1-3）：只在待办清单便签上出现。切换只改 isEditingText，
    /// 不写盘、不调 save()。样式与刘海详情页脚同款胶囊：圆角 7、ink 8% 底、
    /// 13pt 文案 + 12pt 图标。
    private var editToggleRow: some View {
        HStack {
            if liveSave { Spacer(minLength: 0) }
            Button {
                isEditingText.toggle()
                if isEditingText { focusDetailToken += 1 }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isEditingText ? "checkmark" : "pencil")
                        .font(.icon(T.captionSize, .medium))
                    Text(isEditingText ? "完成" : "编辑")
                        .font(.ui(T.auxSize, .medium))
                }
                .foregroundStyle(draft.paper.ink.opacity(0.9))
                .padding(.horizontal, 10)
                .frame(height: liveSave ? 28 : 24)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(draft.paper.ink.opacity(0.08))
                )
            }
            .buttonStyle(.plain).handCursor()
        }
        .padding(.bottom, liveSave ? 4 : 0)
    }

    private func imageBlock(_ ns: NSImage, maxHeight: CGFloat) -> some View {
        Image(nsImage: ns)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxHeight: maxHeight)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.top, liveSave ? 4 : 12)
    }

    private var desktopFooter: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(detailTags, id: \.self) { tag in
                    Button { saveDesktopDraft(tag: tag) } label: {
                        if draft.tag == tag { Label(tag, systemImage: "checkmark") } else { Text(tag) }
                    }
                }
            } label: {
                Text(draft.tag.isEmpty ? "类型" : draft.tag)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .environment(\.colorScheme, .light)
            .font(.ui(T.captionSize, .medium))
            .foregroundStyle(draft.paper.ink)
            .frame(maxWidth: 80, alignment: .leading)
            .accessibilityLabel("便签类型")
            .accessibilityValue(draft.tag)
            Spacer(minLength: 0)
            paperTrack
            let temporarilyUnlocked = store.isTemporarilyUnlocked(draft.id)
            Button {
                if temporarilyUnlocked { removeLockFromDetail() } else { lockFooter() }
            } label: {
                Image(systemName: "lock.open")
                    .font(.icon(11, .medium))
                    .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).handCursor()
            .accessibilityLabel(temporarilyUnlocked ? "取消锁定这张便签" : "锁定这张便签")
            .help(temporarilyUnlocked ? "取消锁定" : "锁定这张便签")
        }
        .frame(height: 28)
        .padding(.top, 6)
        .padding(.trailing, 16)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(draft.paper.ink.opacity(0.10))
            HStack(spacing: 6) {
                Text("添加于 \(TimeLabel.card(draft.createdAt))")
                    .font(.ui(T.captionSize))
                    .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                if draft.updatedAt.timeIntervalSince(draft.createdAt) > 60 {
                    Text("· 编辑于 \(TimeLabel.card(draft.updatedAt))")
                        .font(.ui(T.captionSize))
                        .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.top, 6)

            HStack(spacing: 8) {
                // 0.3.23：锁状态常驻可见、一点就切换（C12）。图标表状态（lock.open = 现在是解开的），
                // 文字表下一步动作；完整句子放 .help。
                //   - 本次查看中（关闭后会重新上锁）：「取消锁定」，点按即永久解锁，详情不关闭；
                //   - 从没锁过：「未锁定」，点按即上锁（保存、关详情、上锁，同 lockNow）。
                if store.isTemporarilyUnlocked(draft.id) {
                    Button { removeLockFromDetail() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "lock.open")
                                .font(.icon(10.5, .medium))
                            Text("取消锁定")
                                .font(.ui(T.captionSize))
                        }
                        .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                    }
                    .buttonStyle(.plain).handCursor()
                    .fixedSize()
                    .accessibilityLabel("取消锁定这张便签")
                    .help("取消锁定：以后不再自动上锁")
                    .padding(.trailing, 2)
                } else {
                    Button { lockFooter() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "lock.open")
                                .font(.icon(10.5, .medium))
                            Text("未锁定")
                                .font(.ui(T.captionSize))
                        }
                        .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                    }
                    .buttonStyle(.plain).handCursor()
                    .fixedSize()
                    .accessibilityLabel("锁定这张便签")
                    .help("点按锁定这张便签（⌘⇧L，解锁要验证身份）")
                    .padding(.trailing, 2)
                }
                Button { toggleDesktopPin() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: store.isDesktopPinned(draft.id) ? "pin.fill" : "pin")
                            .font(.icon(10.5, .medium))
                        Text(store.isDesktopPinned(draft.id) ? "从桌面取下" : "钉到桌面")
                            .font(.ui(T.captionSize))
                    }
                    .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                }
                .buttonStyle(.plain).handCursor()
                .fixedSize()
                .accessibilityLabel(store.isDesktopPinned(draft.id) ? "从桌面取下" : "钉到桌面")
                .help(desktopPinHelp)
                .disabled(desktopPinDisabled)
                .padding(.trailing, 2)
                Spacer(minLength: 0)
                paperTrack
                Button { save() } label: { Text("保存") }
                    .buttonStyle(PillButtonStyle(bg: draft.paper.ink.opacity(0.86),
                                                 fg: draft.paper.paper,
                                                 height: 28, hPad: 14)).handCursor()
                    .desktopPinTestTarget("保存")
            }
            .measureWall(.detailActions)
        }
        .padding(.top, 16)
    }

    private var paperTrack: some View {
        HStack(spacing: 0) {
            ForEach(Paper.allCases) { p in
                Button {
                    if liveSave { saveDesktopDraft(paper: p) } else { box.note.paper = p }
                } label: {
                    PaperSwatch(paper: p, ink: draft.paper.ink,
                                selected: draft.paper == p, side: liveSave ? 13 : 15, cell: 24)
                }
                .buttonStyle(.plain).handCursor()
                .accessibilityLabel("换成\(p.title)纸")
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(draft.paper.ink.opacity(0.10))
        )
        .padding(.trailing, liveSave ? 0 : 6)
    }

    private var closeButton: some View {
        Button { save() } label: {
            Image(systemName: "xmark")
                .font(.icon(9, .bold))
                .foregroundStyle(draft.paper.ink.opacity(T.paperHintAlpha))
                .frame(width: 24, height: 24)
                .background(Circle().fill(draft.paper.ink.opacity(0.06)))
        }
        .buttonStyle(.plain).handCursor()
        .measureWall(.detailClose)
        .accessibilityLabel("关闭")
        .desktopPinTestTarget("关闭")
        .padding(24)
    }

    private func save() {
        guard !draft.isLocked else { onClose(); return }
        var n = box.note
        n.text = Checklist.autoComplete(n.text)
        store.update(n)
        savedOnClose = true
        onClose()
    }
}

// MARK: - 回收站

struct TrashSheet: View {
    @EnvironmentObject private var store: AppStore
    var onClose: () -> Void
    /// 同一个视图上叠两个 `.alert` 只有最后一个会响应（WallView 的老教训），
    /// 所以清空 / 彻底删除共用一个确认态，标题与按钮按 case 切换。
    private enum TrashConfirm: Equatable {
        case empty
        case delete(UUID)
    }
    @State private var confirm: TrashConfirm? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("回收站").font(.ui(16, .semibold)).foregroundStyle(T.text)
                Spacer()
                Button("清空") { confirm = .empty }
                    .buttonStyle(GhostButtonStyle(height: 26, hPad: 10)).handCursor()
                    .disabled(store.trashedNotes.isEmpty)
                Button("关闭") { onClose() }
                    .buttonStyle(PillButtonStyle(bg: T.insetPressed, fg: T.text, height: 26, hPad: 12)).handCursor()
            }
            .padding(.bottom, 16)

            if store.trashedNotes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "trash").font(.icon(24)).foregroundStyle(T.textDim)
                    Text("回收站是空的").font(.ui(14, .semibold)).foregroundStyle(T.text)
                    Text("删除的便签会在这里保留 30 天。")
                        .font(.ui(T.auxSize)).foregroundStyle(T.textDim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if RenderFlags.snapshot {
                trashRows
            } else {
                ScrollView { trashRows }
            }
        }
        .padding(24)
        .frame(width: 520, height: 420, alignment: .topLeading)
        .background(T.panel)
        .alert(confirm == .empty ? "清空回收站？" : "彻底删除这张便签？", isPresented: Binding(
            get: { confirm != nil },
            set: { if !$0 { confirm = nil } }
        )) {
            if case .empty = confirm {
                Button("清空", role: .destructive) { store.emptyTrash(); confirm = nil }
            } else if case .delete(let id) = confirm {
                Button("彻底删除", role: .destructive) { store.deleteForever(id); confirm = nil }
            }
            Button("取消", role: .cancel) { confirm = nil }
        } message: {
            if case .empty = confirm {
                Text("回收站里的便签会被彻底删除，无法撤销。")
            } else {
                Text("删除后无法恢复，也不能用 ⌘Z 撤销。")
            }
        }
    }

    private func trashTitle(_ note: Note) -> String {
        if let line = note.text.split(whereSeparator: \.isNewline).first {
            return String(line.prefix(80))
        }
        return note.image == nil ? "空便签" : "图片便签"
    }

    private var trashRows: some View {
        VStack(spacing: 8) {
            ForEach(store.trashedNotes) { note in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(note.paper.paper)
                        .frame(width: 24, height: 24)
                    if note.isLocked {
                        // 锁定便签在回收站里也不露出内容（PRD §2.8）
                        Label("已锁定的便签", systemImage: "lock.fill")
                            .font(.ui(T.auxSize)).foregroundStyle(T.textDim)
                    } else {
                        Text(trashTitle(note))
                            .font(.ui(T.auxSize)).foregroundStyle(T.text)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("恢复") { store.restore(note.id) }
                        .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                    Button("彻底删除") { confirm = .delete(note.id) }
                        .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).fill(T.panelCard))
            }
        }
    }

}

// MARK: - 设置

/// 设置里可深链定位的分组。目前只有「屏幕边缘」需要从桌面便签 CTA 跳过去。
enum SettingsSection: String, Hashable { case edge }

/// 设置 sheet 自己配置滚动条，避免常驻滚动条占用右侧正文宽度。
private struct SettingsScrollerOverlay: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Anchor() }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let scrollView = self?.enclosingScrollView else { return }
                scrollView.scrollerStyle = .overlay
                scrollView.autohidesScrollers = true
            }
        }
    }
}

struct SettingsSheet: View {
    @EnvironmentObject private var store: AppStore
    @State private var loginItemStatus: SMAppService.Status = .notRegistered
    @State private var loginItemError: String?
    @State private var confirmEmptyTrash = false
    /// 打开时要定位到的分组；nil = 不定位（快照与 --settingstest 不传）。
    /// 做成可选参数是有意的：`main.swift:771` 的 `--settingstest` 调用点也在
    /// 无法走 API 推送的文件里，必填参数会让 CI 在 L0 落地前一直是红的。
    /// 只在 onAppear 里读一次（定位 + 清掉），从不观察它，所以是普通属性，
    /// 不是 @ObservedObject——Optional 不符合 ObservableObject，包一层会编译失败。
    var ui: WallUI?
    var onClose: () -> Void

    init(ui: WallUI? = nil, onClose: @escaping () -> Void) {
        self.ui = ui
        self.onClose = onClose
    }

    private var lockedCount: Int { store.notes.filter(\.isLocked).count }

    /// 说明文字跟着当前选择走：三种模式的实际行为不一样，不要用一句通用废话糊过去。
    private var appearanceHint: String {
        switch store.appearance {
        case .system: return "随 macOS 自动切换浅色和深色。"
        case .light:  return "始终使用浅色外观。"
        case .dark:   return "始终使用深色外观。"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(T.line)
            Group {
                if RenderFlags.snapshot {
                    settingsBody
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: true) {
                            settingsBody.background(SettingsScrollerOverlay())
                        }
                            .onAppear {
                                if let section = ui?.settingsSection {
                                    proxy.scrollTo(section, anchor: .top)
                                    ui?.settingsSection = nil
                                }
                            }
                            .onDisappear { ui?.settingsSection = nil }
                    }
                }
            }
        }
        .frame(width: SettingsSheet.windowWidth,
               height: (RenderFlags.snapshot || SettingsSheet.autoHeight) ? nil : 640)
        .background(T.panel)
    }

    /// 自检用：放开固定高度，一屏截完整个设置页（真实使用永远是 580 的 sheet）
    static var autoHeight = false

    /// 窗口与内容区的间距。标题栏和内容用同一个数，左右才对齐。
    static let gutter: CGFloat = 28
    static let windowWidth: CGFloat = 600
    static var contentWidth: CGFloat { windowWidth - gutter * 2 }

    private var header: some View {
        HStack(spacing: 10) {
            Text("设置").font(.ui(16, .semibold)).foregroundStyle(T.text)
            Spacer()
            Button("完成") { onClose() }
                .buttonStyle(PillButtonStyle(bg: T.insetPressed, fg: T.text, height: 26, hPad: 12)).handCursor()
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, Self.gutter)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private var launchAtLoginRequested: Bool {
        loginItemStatus == .enabled || loginItemStatus == .requiresApproval
    }

    private var loginItemRow: some View {
        let needsApproval = loginItemStatus == .requiresApproval
        let title = "开机自动启动"
        let subtitle = loginItemError ?? (needsApproval
            ? "请在系统设置的登录项中允许随手贴"
            : "登录时自动打开随手贴")

        return row(title, subtitle: subtitle, showDivider: false) {
            if RenderFlags.snapshot {
                FakeSwitch(on: false)
            } else {
                if needsApproval {
                    Button("打开登录项") { SMAppService.openSystemSettingsLoginItems() }
                }
                Toggle(title, isOn: Binding(
                    get: { launchAtLoginRequested },
                    set: setLaunchAtLogin
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .handCursor()
            }
        }
        .onAppear(perform: refreshLoginItemStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginItemStatus()
        }
    }

    private func refreshLoginItemStatus() {
        guard !RenderFlags.snapshot else { return }
        let current = LaunchAtLogin.status
        if current != loginItemStatus {
            loginItemError = nil
        }
        loginItemStatus = current
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            try LaunchAtLogin.set(enabled)
        } catch {
            NSLog("StickySide: 开机自启设置失败 \(error)")
        }
        refreshLoginItemStatus()

        if launchAtLoginRequested != enabled {
            loginItemError = enabled ? "无法开启自动启动，请重试。" : "无法关闭自动启动，请重试。"
        }
    }

    private var vaultSubtitle: String {
        if let root = VaultManager.currentRoot, root.standardizedFileURL.path != Paths.support.standardizedFileURL.path {
            return root.path
        }
        return "切换或新建仓库后，随手贴会重新启动"
    }

    private var settingsBody: some View {
        VStack(alignment: .leading, spacing: 24) {
                    group("外观") {
                        VStack(alignment: .leading, spacing: 10) {
                            AppearancePicker(current: store.appearance) { mode in
                                store.appearance = mode
                            }
                            Text(appearanceHint)
                                .font(.ui(T.captionSize)).foregroundStyle(T.textFaint)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Text("字体大小").font(.ui(T.auxSize))
                                Spacer()
                                Picker("字体大小", selection: Binding(
                                    get: { store.fontPreset },
                                    set: { store.fontScale = $0.scale }
                                )) {
                                    ForEach(FontSizePreset.allCases) { preset in
                                        Text(preset.title).tag(preset)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 150)
                                Text("\(Int((store.fontScale * 100).rounded()))%")
                                    .font(.ui(T.auxSize, .medium))
                                    .foregroundStyle(T.textDim)
                                    .monospacedDigit().fixedSize()
                                    .frame(minWidth: 56, alignment: .trailing)
                                    .measureWall(.scaleValue)
                            }
                            Text("按 ⌘+ 或 ⌘− 每次调整 5%，按 ⌘0 恢复默认。")
                                .font(.ui(T.captionSize)).foregroundStyle(T.textFaint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    group("通用") {
                        row("显示清单完成数", subtitle: "卡片底部显示 2/5 这样的计数") {
                            if RenderFlags.snapshot {
                                FakeSwitch(on: store.checkCountVisible)
                            } else {
                                Toggle("", isOn: store.bind(\.checkCountVisible))
                                    .toggleStyle(.switch).labelsHidden().handCursor()
                            }
                        }
                        loginItemRow
                    }

                    group("更新") {
                        row("自动检查更新", subtitle: "每天最多检查一次，发现新版会先提示") {
                            if RenderFlags.snapshot {
                                // 快照不建 updater：离屏渲染进程没有 Info.plist，
                                // 开关只画默认值（新安装默认开，与 SUEnableAutomaticChecks 一致）。
                                FakeSwitch(on: true)
                            } else {
                                Toggle("", isOn: Binding(
                                    get: { UpdateController.shared.automaticallyChecksForUpdates },
                                    set: { UpdateController.shared.automaticallyChecksForUpdates = $0 }
                                ))
                                .toggleStyle(.switch).labelsHidden().handCursor()
                                .disabled(!UpdateController.isAvailable)
                            }
                        }
                        row("立即检查更新", subtitle: "现在就向更新服务器查询一次", showDivider: false) {
                            Button("立即检查更新…") { UpdateController.shared.checkForUpdates() }
                                .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                                .disabled(!RenderFlags.snapshot && !UpdateController.isAvailable)
                        }
                        hint("检查时仅向更新服务器请求版本信息，不上传任何数据。")
                    }

                    group("快捷键") {
                        hotkeyRow(.newNote)
                        hotkeyRow(.openWall)
                        row("钉住捕获面板", subtitle: "保存后不自动关闭（面板打开时才生效）") {
                            keyCap("⌘ ⇧ P")
                        }
                        row("恢复默认", subtitle: "\(HotkeyConfig.standard.newNote.display) 新建 · \(HotkeyConfig.standard.openWall.display) 打开", showDivider: false) {
                            Button("恢复") { store.resetHotkeys() }
                                .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                                .disabled(store.hotkeys == .standard)
                        }
                        if let msg = store.hotkeyMessage {
                            Label(msg, systemImage: "exclamationmark.triangle.fill")
                                .font(.ui(T.metaSize))
                                .foregroundStyle(T.accent)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 10)
                        } else {
                            hint("点按快捷键即可更改。全局快捷键在所有应用中生效，冲突时会在这里提示。")
                        }
                    }

                    group("屏幕边缘") {
                        row("刘海悬浮窗", subtitle: "将指针移到刘海处展开便签，关闭后可留给其他应用使用") {
                            if RenderFlags.snapshot {
                                FakeSwitch(on: store.notchEnabled)
                            } else {
                                Toggle("", isOn: store.bind(\.notchEnabled))
                                    .toggleStyle(.switch).labelsHidden().handCursor()
                            }
                        }
                        row("边缘便签条", subtitle: "屏幕边缘常驻一条细边，鼠标移过去展开") {
                            if RenderFlags.snapshot {
                                FakeSwitch(on: store.edgeEnabled)
                            } else {
                                Toggle("边缘便签条", isOn: store.bind(\.edgeEnabled))
                                    .toggleStyle(.switch).labelsHidden().handCursor()
                            }
                        }
                        row("停靠在", subtitle: "换边立即生效，也可以右键边缘条切换") {
                            edgePicker(
                                selection: store.bind(\.edgeSide),
                                options: EdgeSide.allCases.map { ($0, $0.title) }
                            )
                            .disabled(!store.edgeEnabled)
                            .opacity(store.edgeEnabled ? 1 : 0.45)
                        }
                        row("最多显示", subtitle: "按最近编辑排序，锁定的便签不会显示", showDivider: false) {
                            stepperControl(value: store.bind(\.edgeCount), range: 3...12, unit: "张")
                                .disabled(!store.edgeEnabled)
                                .opacity(store.edgeEnabled ? 1 : 0.45)
                        }
                    }
                    .id(SettingsSection.edge)

                    group("安全") {
                        row("解锁方式", subtitle: "锁定后内容在本机加密保存，解锁需验证身份") {
                            valueText(store.authenticator.kind.title,
                                      accent: !store.authenticator.kind.available)
                        }
                        policyRow
                        idleRelockRow
                        row("已锁定", subtitle: "这些便签的正文与图片在磁盘上都是密文") {
                            valueText("\(lockedCount) 张")
                        }
                        row("加密", subtitle: "AES-GCM 256 · 主密钥 \(store.vault.keyID)",
                            showDivider: !store.keyStale) {
                            valueText("vault.key")
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            row("密钥备份", subtitle: "主密钥只存在本机一个文件里；删文件或换电脑后，锁定的便签打不开",
                                showDivider: false) {
                                Button("导出…") { exportKey() }
                                    .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                                    .disabled(Vault.keyWriteFailed)
                            }
                            hint("恢复时：先退出随手贴，再把备份文件改名为 vault.key，放回数据文件夹（见下方「存储位置」），重新打开即可。不要把备份发给任何人，也不要放进网盘共享文件夹。", top: 0)
                        }
                        if store.keyStale {
                            row("主密钥已更换", subtitle: "与存档里的密文不匹配，锁定的便签暂时无法解密",
                                showDivider: false) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.icon(11)).foregroundStyle(T.accent)
                            }
                        }
                        hint("锁定后隐藏正文和缩略图，退出应用时自动重新上锁。密钥单独保存在本机，不随便签存档或 Time Machine 备份。")
                    }

                    group("数据") {
                        row("存储位置", subtitle: Paths.support.path) {
                            Button("在访达中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([Paths.support])
                            }
                            .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                        }
                        row("当前仓库", subtitle: vaultSubtitle) {
                            HStack(spacing: 6) {
                                Button("切换仓库…") { switchVault() }
                                    .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                                Button("新建仓库…") { createVault() }
                                    .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                            }
                        }
                        row("捕获面板位置", subtitle: store.captureFrame == nil ? "默认在屏幕中央偏上" : "已记住上次的位置") {
                            Button("重置") { store.captureFrame = nil }
                                .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                                .disabled(store.captureFrame == nil)
                        }
                        if !store.corruptBackups.isEmpty {
                            ForEach(store.corruptBackups, id: \.self) { url in
                                row("存档备份（已损坏）", subtitle: "\(url.lastPathComponent) · \(TimeLabel.card(backupDate(url)))") {
                                    HStack(spacing: 6) {
                                        Button("显示") {
                                            NSWorkspace.shared.activateFileViewerSelecting([url])
                                        }
                                        .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                                        Button("忽略") { store.dismissCorruptBackup(url) }
                                            .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                                    }
                                }
                            }
                            hint("这是损坏前存档的原样拷贝。恢复是手动的：打开文件，把需要的文字拷出来，再新建便签贴回去。")
                        }
                        row("回收站", subtitle: "\(store.trashedNotes.count) 张便签待清理", showDivider: false) {
                            Button("清空") { confirmEmptyTrash = true }
                                .buttonStyle(GhostButtonStyle(height: 24, hPad: 9)).handCursor()
                                .disabled(store.trashedNotes.isEmpty)
                                .alert("清空回收站？", isPresented: $confirmEmptyTrash) {
                                    Button("清空", role: .destructive) { store.emptyTrash() }
                                    Button("取消", role: .cancel) {}
                                } message: {
                                    Text("回收站里的便签会被彻底删除，无法撤销。")
                                }
                        }
                    }

                    group("关于") {
                        row("版本", subtitle: "反馈问题时请附上版本和构建号") {
                            valueText(AppVersion.display)
                        }
                    }
                }
        // 正文和标题栏共用窗口宽度，避免 SwiftUI 在滚动条切换前按较窄的宽度排版。
        .frame(width: Self.contentWidth, alignment: .leading)
        .padding(.leading, Self.gutter)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 24)
    }

    /// 快捷键行：右侧是可录制的组合键，选中热门/危险组合时在行下给出引导。
    /// 引导文字算在这一行里，所以分隔线画在它后面，不能画在行本身。
    @ViewBuilder
    private func hotkeyRow(_ slot: HotkeySlot, showDivider: Bool = true) -> some View {
        let combo = store.hotkeys.combo(for: slot)
        VStack(spacing: 0) {
            row(slot.title,
                subtitle: slot == .newNote ? "在任何 App 里唤起悬浮输入面板" : "唤起整个随手贴窗口",
                showDivider: false) {
                if RenderFlags.snapshot {
                    keyCap(combo.display)
                } else {
                    HotkeyRecorder(combo: combo) { new in
                        store.setHotkey(slot, to: new)
                    }
                }
            }
            if let advice = HotkeyRules.advisory(combo) {
                hint(advice, top: 0)
            }
            if showDivider {
                Rectangle().fill(T.line).frame(height: 0.5).padding(.leading, 16)
            }
        }
    }

    /// 解锁有效期。做成一行下拉而不是三个开关：这几个值互斥，开关会让人误会能组合。
    @ViewBuilder
    private var policyRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("解锁有效期", subtitle: "解锁后多久自动重新上锁", showDivider: false) {
                if RenderFlags.snapshot {
                    menuChrome(store.unlockPolicy.title)
                } else {
                    Picker("", selection: store.bind(\.unlockPolicy)) {
                        ForEach(UnlockPolicy.allCases) { p in
                            Text(p.title).tag(p)
                        }
                    }
                    .pickerStyle(.menu).handCursor()
                    .labelsHidden()
                    .controlSize(.regular)
                    .fixedSize()
                }
            }
            hint(store.unlockPolicy.hint, top: 0)
        }
    }

    /// 闲置自动重锁（D5）：只对「本次运行」策略生效。非 session 策略下整行置灰，
    /// hint 说清原因，不让用户误以为“开了闲置重锁就万无一失”。
    @ViewBuilder
    private var idleRelockRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("闲置自动重锁", subtitle: "没碰随手贴多久后，把本次解锁过的便签重新锁上", showDivider: false) {
                if RenderFlags.snapshot {
                    menuChrome(store.idleRelock.title)
                } else {
                    Picker("", selection: store.bind(\.idleRelock)) {
                        ForEach(IdleRelockOption.allCases) { opt in
                            Text(opt.title).tag(opt)
                        }
                    }
                    .pickerStyle(.menu).handCursor()
                    .labelsHidden()
                    .controlSize(.regular)
                    .fixedSize()
                }
            }
            .disabled(store.unlockPolicy != .session)
            .opacity(store.unlockPolicy == .session ? 1 : 0.45)
            hint("仅在解锁有效期为「本次运行」时生效。其他限时解锁按各自的倒计时重新上锁。", top: 0)
        }
    }

    /// 密钥导出（D5）：NSSavePanel 存到用户选的位置，文件 32 字节、0600 权限。
    /// 本版只做导出 + 文字版导入说明，不做导入按钮（导入要处理“当前已有锁 + 密钥冲突”
    /// 的分支，属于另一版的范围；手动恢复的路径已在 hint 里写死）。
    private func exportKey() {
        guard let data = store.vault.exportKeyData() else {
            ToastCenter.shared.show("没有可导出的密钥（密钥文件写失败，本次运行未落盘）")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "随手贴-主密钥.key"
        panel.allowedContentTypes = [.data]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }   // 取消 = 静默返回，不弹提示
        do {
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            ToastCenter.shared.show("密钥已导出，请保存在安全的地方")
        } catch {
            ToastCenter.shared.show("导出失败：\(error.localizedDescription)")
        }
    }

    /// 切换仓库（设计 §2.3）：面板 → 校验 → 确认 → saveNow（旧仓库）
    /// → adoptRoot → relaunch。取消（面板取消或确认框取消）：什么都不改。
    /// 顺序是丢数据的坑：saveNow 必须在 adoptRoot 之前，否则旧进程此后
    /// 的写盘会把旧仓库整份 store.json 盖到新仓库上。
    private func switchVault() {
        guard let url = VaultPanels.pickExisting() else { return }
        guard VaultManager.validateVault(at: url) else {
            showVaultError()
            return
        }
        guard url != VaultManager.currentRoot else { return }
        confirmSwitch(to: url)
    }

    /// 新建仓库（设计 §2.3）：面板 → （不存在就）建目录 → 校验 → 确认
    /// → saveNow → adoptRoot → relaunch。目录已存在且是合法仓库时当作
    /// 打开处理；已存在但非空又没有 store.json → 报错，留在设置里。
    private func createVault() {
        guard let url = VaultPanels.createNew() else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                showVaultError("创建文件夹失败：\(error.localizedDescription)")
                return
            }
        }
        guard VaultManager.validateVault(at: url) else {
            showVaultError()
            return
        }
        confirmSwitch(to: url)
    }

    /// 切换确认（Carry 2026-11-15 19:50 定）：对话框写清目标路径 + 会重启。
    /// 点「切换并重启」才走 saveNow → adoptRoot → relaunch；点「取消」
    /// 什么都不改、留在设置里。
    private func confirmSwitch(to url: URL) {
        let alert = NSAlert()
        alert.messageText = "切换到这个仓库？"
        alert.informativeText = "仓库：\(url.path)\n切换后随手贴会重启，当前仓库的内容会先保存。"
        alert.addButton(withTitle: "切换并重启")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.saveNow()
        VaultManager.adoptRoot(url)
        guard VaultSwitcher.relaunch() else {
            showVaultError("切换失败：无法启动新实例，请手动退出并重新打开随手贴。")
            return
        }
    }

    /// 仓库校验不过 / 建目录失败时的报错（选择器里同款文案的行内报错，
    /// 设置里没有行内报错的位置，改弹对话框）。
    private func showVaultError(_ message: String = "这个文件夹里没有随手贴仓库，也不是空文件夹") {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    /// 损坏备份文件的修改时间（D4）：读不出来就用现在，TimeLabel 只做展示。
    private func backupDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
    }

    /// 下拉选择的外观。macOS 的 `borderlessButton` 菜单只剩一行字，
    /// 用户根本看不出它可点——所以统一加胶囊底 + chevron，和开关、按钮说同一套语言。
    private func menuChrome(_ text: String) -> some View {
        HStack(spacing: 5) {
            Text(text)
                .font(.ui(T.auxSize, .medium))
                .foregroundStyle(T.text)
            Image(systemName: "chevron.down")
                .font(.icon(7.5, .bold))
                .foregroundStyle(T.textFaint)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(T.inset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(T.line, lineWidth: 0.5)
        )
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func edgePicker<Value: Hashable>(selection: Binding<Value>,
                                             options: [(Value, String)]) -> some View {
        let current = options.first { $0.0 == selection.wrappedValue }?.1 ?? ""
        if RenderFlags.snapshot {
            menuChrome(current)
        } else {
            // 用系统标准的下拉外观，不要自己画壳，也不要 borderlessButton：
            // 后者会把自定义 label 简化成一行字，还在**左边**补一个箭头，
            // 看上去既不像控件也不是 macOS 的惯例。
            Picker("", selection: selection) {
                ForEach(options, id: \.0) { value, title in
                    Text(title).tag(value)
                }
            }
            .pickerStyle(.menu).handCursor()
            .labelsHidden()
            .controlSize(.regular)
            .fixedSize()
        }
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.ui(14, .semibold))
                .kerning(0.2)
                .foregroundStyle(T.text)
            VStack(spacing: 0) { content() }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(T.panelCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(T.line, lineWidth: 0.5)
                )
        }
    }

    /// 设置行。`showDivider` 由调用方给最后一行传 false——分组末尾不该再有一条半截线。
    private func row(_ title: String, subtitle: String, showDivider: Bool = true,
                     @ViewBuilder trailing: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.ui(T.auxSize, .medium)).foregroundStyle(T.text)
                    Text(subtitle)
                        .font(.ui(T.captionSize))
                        .foregroundStyle(T.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                trailing()
                    .layoutPriority(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if showDivider {
                Rectangle()
                    .fill(T.line)
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
    }

    /// 只读值（Touch ID / 已锁定 / 密钥文件名）。不是控件，所以不给底、不给边，
    /// 只靠右对齐和颜色跟左侧标题拉开层次——免得它和下拉长得像。
    private func valueText(_ s: String, accent: Bool = false) -> some View {
        Text(s)
            .font(.ui(T.auxSize, .medium))
            .foregroundStyle(accent ? T.accent : T.textDim)
            .lineLimit(1)
    }

    /// 步进器。系统 `Stepper` 是两根 8pt 的上下箭头，在一行设置里几乎看不见，
    /// 也说不清「现在到底是多少」——换成 [−] 数值 [＋] 的一体胶囊。
    private func stepperControl(value: Binding<Int>, range: ClosedRange<Int>,
                                unit: String) -> some View {
        HStack(spacing: 0) {
            stepGlyph("minus", enabled: value.wrappedValue > range.lowerBound) {
                value.wrappedValue = max(range.lowerBound, value.wrappedValue - 1)
            }
            Text("\(value.wrappedValue) \(unit)")
                .font(.ui(T.auxSize, .medium))
                .foregroundStyle(T.text)
                .monospacedDigit()
                .frame(minWidth: 42)
                .padding(.horizontal, 2)
            stepGlyph("plus", enabled: value.wrappedValue < range.upperBound) {
                value.wrappedValue = min(range.upperBound, value.wrappedValue + 1)
            }
        }
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(T.inset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(T.line, lineWidth: 0.5)
        )
    }

    private func stepGlyph(_ symbol: String, enabled: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.icon(9, .bold))
                .foregroundStyle(enabled ? T.text : T.textFaint)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).handCursor()
        .disabled(!enabled)
    }

    /// 分组底部的说明文字：跟行的左内边距对齐
    private func hint(_ s: String, top: CGFloat = 2) -> some View {
        Text(s)
            .font(.ui(T.captionSize))
            .foregroundStyle(T.textFaint)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, top)
            .padding(.bottom, 10)
    }

    private func keyCap(_ s: String) -> some View {
        Text(s)
            .font(.ui(T.captionSize, .medium))
            .foregroundStyle(T.textDim)
            .padding(.horizontal, 8).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(T.inset))
    }
}


/// 仅为离屏渲染准备的开关替身（真实 Toggle 由 AppKit 绘制，截不出来）
struct FakeSwitch: View {
    var on: Bool
    var body: some View {
        Capsule()
            .fill(on ? T.accent : T.insetPressed)
            .frame(width: 38, height: 22)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .padding(2)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
            }
    }
}

// MARK: - 录键控件

/// 录键期间的瞬时状态。本地键盘监听只在录制中存在，
/// 不录制时一个多余的事件都不碰。
@MainActor
final class RecorderBox: ObservableObject {
    @Published var isRecording = false
    /// 按住修饰键还没敲主键时的实时预览，如「⌥ …」
    @Published var live: String? = nil

    private var monitor: Any? = nil
    private var onCommit: ((HotkeyCombo) -> Void)? = nil

    func start(onCommit: @escaping (HotkeyCombo) -> Void) {
        guard !isRecording else { return }
        self.onCommit = onCommit
        isRecording = true
        live = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? event }
        }
    }

    func stop() {
        isRecording = false
        live = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard isRecording else { return event }
        if event.type == .flagsChanged {
            // 只按修饰键时给个预览，不算完成
            live = KeySymbols.modifierPreview(carbonModifiers: event.modifierFlags.carbonMask)
            return event
        }
        // Esc 是「取消」不是「录成 Esc」
        if event.keyCode == UInt16(kVK_Escape) {
            stop()
            return nil
        }
        let combo = HotkeyCombo(event: event)
        stop()
        onCommit?(combo)
        return nil
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// 平时显示当前组合键；点一下开始录制，敲下组合键提交，Esc 取消
struct HotkeyRecorder: View {
    let combo: HotkeyCombo
    var onCommit: (HotkeyCombo) -> Void
    @StateObject private var box = RecorderBox()

    var body: some View {
        Button {
            // 再点一次 = 取消，比「只能按 Esc」多一条出路
            if box.isRecording { box.stop() } else { box.start(onCommit: onCommit) }
        } label: {
            Text(box.isRecording ? (box.live ?? "按下新的组合键") : combo.display)
                .font(.ui(T.captionSize, .medium))
                .foregroundStyle(box.isRecording ? T.accent : T.textDim)
                .frame(minWidth: 100)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(box.isRecording ? T.accent.opacity(0.12) : T.inset)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(box.isRecording ? T.accent.opacity(0.7) : Color.clear,
                                      lineWidth: 1)
                )
        }
        .buttonStyle(.plain).handCursor()
        .help("点一下，再按下想要的组合键；Esc 取消")
        .onDisappear { box.stop() }   // 设置页关掉时别留一个还在监听键盘的监控器
    }
}


