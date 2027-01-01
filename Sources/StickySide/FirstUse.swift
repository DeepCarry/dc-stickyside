import SwiftUI

/// nil 表示旧仓库或已关闭。进度属于仓库，不创建或修改用户便签。
enum FirstUse: String {
    case write, retrieve, finished
}

struct FirstUseStrip: View {
    @EnvironmentObject private var store: AppStore
    let step: FirstUse
    let focus: () -> Void

    private var message: String {
        switch step {
        case .write:
            return "写一句话，点「记下来」。"
        case .retrieve:
            if !store.edgeEnabled { return "边缘便签条已关闭。可在设置中开启，或按 \(store.hotkeys.openWall.display) 回到便签墙。" }
            if store.edgeNotes.isEmpty { return "边缘只显示最近的未锁定便签。再记一张试试。" }
            let side = store.edgeSide == .right ? "右" : "左"
            return "鼠标移到屏幕\(side)侧的彩条，点开便签。"
        case .finished:
            return "\(store.hotkeys.newNote.display) 随手记，\(store.hotkeys.openWall.display) 打开便签墙，⌘K 搜索。"
        }
    }

    private var title: String {
        switch step {
        case .write: return store.notes.isEmpty ? "记下第一张便签" : "记一张新便签"
        case .retrieve: return "已记下，试试从边缘取回"
        case .finished: return "已从边缘取回便签"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if step == .finished {
                    Image(systemName: "checkmark").font(.icon(13, .semibold))
                } else {
                    Text(step == .write ? "1" : "2").font(.ui(14, .semibold))
                }
            }
            .foregroundStyle(T.pillFg)
            .frame(width: 28, height: 28)
            .background(Circle().fill(T.accent.opacity(0.18)))
            .accessibilityLabel(step == .finished ? "已完成" : step == .write ? "第 1 步，共 2 步" : "第 2 步，共 2 步")
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.ui(14, .semibold)).foregroundStyle(T.text)
                Text(message).font(.ui(T.auxSize)).foregroundStyle(T.textDim)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if step == .write {
                Button("开始写", action: focus)
                    .buttonStyle(PillButtonStyle(height: 28, hPad: 12)).handCursor()
            }
            Button { store.dismissFirstUse() } label: {
                Text(step == .finished ? "完成" : "跳过")
                    .font(.ui(T.auxSize, .medium)).foregroundStyle(T.textDim)
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
                .buttonStyle(.plain).handCursor()
                .help("关闭本仓库的新手提示")
                .measureWall(.dismiss)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(T.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .measureWall(.guide)
    }
}
