import SwiftUI

struct PaperItem {
    let title: String
    let icon: String
    var checked = false
    var disabled = false
    var divider = false
    var destructive = false
    var children: [PaperItem] = []
    var action: () -> Void = {}
}

struct PaperMenu<Label: View>: View {
    let items: [PaperItem]
    @ViewBuilder var label: () -> Label
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button { open.toggle() } label: {
            label()
                .background(open || hovered ? T.chipActive : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).handCursor()
        .onHover { hovered = $0 }
        .accessibilityHint("展开选项")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            PaperOptions(items: items) { open = false }
        }
    }
}

private struct PaperOptions: View {
    let items: [PaperItem]
    let close: () -> Void
    @State private var submenu: Int?
    @State private var active: Int?
    @FocusState private var focused: Bool

    private var rows: [PaperItem] {
        guard let submenu, items.indices.contains(submenu) else { return items }
        return [PaperItem(title: "返回", icon: "chevron.left")] + items[submenu].children
    }

    private func choose(_ index: Int) {
        guard rows.indices.contains(index), !rows[index].disabled else { return }
        let item = rows[index]
        if submenu != nil && index == 0 {
            active = submenu
            submenu = nil
        } else if !item.children.isEmpty {
            submenu = index
            active = 0
        } else {
            close()
            item.action()
        }
    }

    @ViewBuilder private var list: some View {
        VStack(spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, item in
                if item.divider { T.line.frame(height: 1).padding(.horizontal, 8) }
                Button { choose(index) } label: {
                    HStack(spacing: 8) {
                        if !item.icon.isEmpty {
                            Image(systemName: item.icon).font(.icon(13, .medium)).frame(width: 18)
                        }
                        Text(item.title).font(.ui(T.auxSize, item.checked ? .semibold : .medium))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if item.checked || !item.children.isEmpty {
                            Image(systemName: item.checked ? "checkmark" : "chevron.right").font(.icon(12, .bold))
                        }
                    }
                    .foregroundStyle(item.destructive ? Color.red : item.checked ? T.accent : T.text)
                    .padding(.horizontal, 10).frame(minHeight: 34)
                    .background(active == index ? T.chipActive : item.checked ? T.accent.opacity(0.11) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false).handCursor()
                .disabled(item.disabled).opacity(item.disabled ? 0.45 : 1)
                .accessibilityAddTraits(item.checked ? .isSelected : [])
                .help(item.title).id(index)
                .onHover { inside in
                    if inside && !item.disabled { active = index }
                    else if active == index { active = nil }
                }
            }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ViewThatFits(in: .vertical) {
                list.fixedSize(horizontal: false, vertical: true)
                ScrollView { list }.frame(height: 304)
            }
            .frame(width: 204).frame(maxHeight: 304).fixedSize(horizontal: false, vertical: true)
            .padding(8).background(T.float)
            .focusable().focusEffectDisabled().focused($focused)
            .onAppear {
                focused = true
                if let selected = rows.firstIndex(where: { $0.checked }) {
                    active = selected
                    proxy.scrollTo(selected)
                }
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape, .space]) { key in
                if key.key == .escape {
                    if submenu != nil { choose(0) } else { close() }
                } else if key.key == .return || key.key == .space {
                    if let active { choose(active) }
                } else if !rows.isEmpty {
                    let step = key.key == .downArrow ? 1 : -1
                    var i = active ?? rows.firstIndex(where: { $0.checked }) ?? (step > 0 ? -1 : 0)
                    for _ in rows.indices {
                        i = (i + step + rows.count) % rows.count
                        if !rows[i].disabled { active = i; proxy.scrollTo(i); break }
                    }
                }
                return .handled
            }
        }
    }
}

struct PaperChoice<Value: Hashable>: View {
    let name: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var body: some View {
        let title = options.first { $0.0 == selection }?.1 ?? ""
        PaperMenu(items: options.map { value, title in
            PaperItem(title: title, icon: "", checked: value == selection) { selection = value }
        }) {
            HStack(spacing: 6) {
                Text(title).font(.ui(T.auxSize, .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.icon(10, .semibold))
            }
            .foregroundStyle(T.text).padding(.horizontal, 10).frame(minHeight: 30)
            .background(T.chipActive, in: RoundedRectangle(cornerRadius: 8))
        }
        .accessibilityLabel(name).accessibilityValue(title)
        .measureWall(name == "停靠在" ? .dockChoice : name == "时间" ? .timeChoice : .otherChoice)
    }
}
