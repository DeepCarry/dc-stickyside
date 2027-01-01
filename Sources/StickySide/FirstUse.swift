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
            return "在下方写一句话，点「记下来」。在其他应用里也能按 \(store.hotkeys.newNote.display) 随手记。"
        case .retrieve:
            if !store.edgeEnabled { return "边缘便签条已关闭。可在设置中开启，或按 \(store.hotkeys.openWall.display) 回到便签墙。" }
            if store.edgeNotes.isEmpty { return "边缘只显示最近的未锁定便签。再记一张试试。" }
            let side = store.edgeSide == .right ? "右" : "左"
            return "鼠标移到屏幕\(side)侧的彩色细条，点开一张便签，就能编辑或复制。"
        case .finished:
            return "按 \(store.hotkeys.newNote.display) 随手记，\(store.hotkeys.openWall.display) 打开便签墙。在墙上按 ⌘K 搜索。"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: step == .write ? "square.and.pencil" : "checkmark.circle.fill")
                .foregroundStyle(T.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(step == .write ? "1 / 2   记下第一张便签" : step == .retrieve ? "2 / 2   已记下，试试从边缘取回" : "已从边缘取回便签")
                    .font(.ui(13, .semibold)).foregroundStyle(T.text)
                Text(message).font(.ui(12)).foregroundStyle(T.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if step == .write {
                Button("开始写", action: focus)
            }
            Button(step == .finished ? "完成" : "跳过") { store.dismissFirstUse() }
                .help("关闭本仓库的新手提示")
        }
        .padding(10)
        .background(T.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .padding(.bottom, 10)
    }
}
