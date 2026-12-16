import AppKit
import PasteAgent
import PasteCore
import SwiftUI

struct PanelRootView: View {
    @ObservedObject var vm: PanelViewModel
    @State private var confirmClear = false
    @State private var addingBoard = false
    @State private var newBoard = ""
    @State private var moreOpen = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            ToolbarView(
                vm: vm,
                addingBoard: $addingBoard,
                newBoard: $newBoard,
                moreOpen: $moreOpen
            )
            Rectangle()
                .fill(PanelPalette.divider(scheme))
                .frame(height: 1)

            // Only one secondary bar at a time: stacked bars would squeeze
            // the card previews into nothing.
            if moreOpen && !confirmClear && !addingBoard {
                MoreBar(vm: vm, confirmClear: $confirmClear)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if confirmClear {
                ConfirmBar(message: "清空全部历史？置顶项会保留", confirmLabel: "清空") {
                    vm.clearHistory()
                    confirmClear = false
                } onCancel: {
                    confirmClear = false
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if addingBoard {
                NewBoardBar(text: $newBoard) {
                    vm.createPinboard(name: newBoard)
                    newBoard = ""
                    addingBoard = false
                } onCancel: {
                    newBoard = ""
                    addingBoard = false
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack(spacing: 0) {
                if vm.state.sidebarOpen {
                    SidebarView(vm: vm)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    Rectangle()
                        .fill(PanelPalette.divider(scheme))
                        .frame(width: 1)
                }
                CardStripView(vm: vm)
            }
        }
        .animation(.snappy(duration: 0.18), value: moreOpen)
        .animation(.snappy(duration: 0.18), value: confirmClear)
        .animation(.snappy(duration: 0.18), value: addingBoard)
        .animation(.snappy(duration: 0.18), value: vm.state.sidebarOpen)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(PanelPalette.panelBorder(scheme), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .stroke(PanelPalette.panelHighlight(scheme), lineWidth: 0.5)
                .padding(1)
                .allowsHitTesting(false)
        }
        .overlay {
            if let clip = vm.detailClip {
                DetailOverlay(
                    clip: clip,
                    onCopy: { vm.copySelected() },
                    onPaste: { vm.pasteSelected() },
                    onPastePlain: { vm.pasteSelected(plain: true) },
                    onClose: { vm.closeDetail() }
                )
                .transition(.opacity.animation(.easeOut(duration: 0.14)))
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = vm.toast {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(.black.opacity(0.80), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .padding(.bottom, 14)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.snappy(duration: 0.18), value: vm.toast)
    }
}

// MARK: - Toolbar

/// Search, board tabs and the "+" button sit in the toolbar; filters and
/// secondary actions live in an expandable bar INSIDE the panel (a real
/// NSMenu would pop outside the frame and trip the click-outside auto-hide).
private struct ToolbarView: View {
    @ObservedObject var vm: PanelViewModel
    @Binding var addingBoard: Bool
    @Binding var newBoard: String
    @Binding var moreOpen: Bool

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            HStack(spacing: 6) {
                BoardTabButton(
                    title: "剪贴板",
                    dotColor: vm.paused ? .orange : .green,
                    active: vm.currentBoard == nil
                ) {
                    vm.setBoard(nil)
                }
                ForEach(vm.pinboards, id: \.id) { board in
                    BoardTabButton(
                        title: board.name,
                        dotColor: nil,
                        active: vm.currentBoard == board.id
                    ) {
                        vm.setBoard(board.id)
                    }
                }
                ToolbarIconButton(systemName: "plus", active: addingBoard) {
                    addingBoard.toggle()
                }
            }

            HStack {
                SearchFieldView(
                    search: vm.search,
                    onQueryChanged: { vm.scheduleSearch($0) },
                    onClear: { vm.clearSearch(collapse: true) },
                    onSubmit: { vm.pasteSelected() }
                )
                Spacer()
            }

            HStack(spacing: 8) {
                Spacer()
                if let activeKind = vm.state.kindFilter, !moreOpen {
                    Button { vm.setKind(nil) } label: {
                        HStack(spacing: 4) {
                            Text(Self.kindLabel(activeKind))
                                .font(.system(size: 11, weight: .medium))
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
                if vm.paused {
                    Button { vm.onTogglePause?() } label: {
                        HStack(spacing: 4) {
                            Circle().fill(Color.orange).frame(width: 6, height: 6)
                            Text("已暂停")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.orange)
                    }
                    .buttonStyle(.plain)
                }
                ToolbarIconButton(systemName: "ellipsis", active: moreOpen) {
                    moreOpen.toggle()
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(PanelPalette.primary(scheme))
        .padding(.horizontal, 18)
        .frame(height: 46)
    }

    private static func kindLabel(_ kind: ClipKind) -> String {
        switch kind {
        case .text: return "文本"
        case .link: return "链接"
        case .image: return "图片"
        case .file: return "文件"
        case .color: return "颜色"
        }
    }
}

/// Isolated search input observing only `SearchFieldModel`. Keystrokes and IME
/// composition stay completely local to this view without triggering a full
/// PanelRootView / CardStripView diff.
private struct SearchFieldView: View {
    @ObservedObject var search: SearchFieldModel
    let onQueryChanged: (String) -> Void
    let onClear: () -> Void
    let onSubmit: () -> Void

    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if search.expanded || !search.text.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PanelPalette.secondary(scheme))
                    TextField("搜索剪贴板…", text: $search.text)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($focused)
                        .onSubmit(onSubmit)
                        .onAppear {
                            DispatchQueue.main.async { focused = true }
                        }
                        .onChange(of: search.focusTick) { _, _ in
                            DispatchQueue.main.async { focused = true }
                        }
                        .onChange(of: focused) { _, value in
                            search.focused = value
                        }
                        .onChange(of: search.text) { _, value in
                            onQueryChanged(value)
                        }
                        .onDisappear {
                            search.focused = false
                        }
                    if !search.text.isEmpty {
                        Button(action: onClear) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(PanelPalette.secondary(scheme))
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 6)
                .frame(height: 28)
                .frame(width: 220)
                .background(PanelPalette.chip(scheme), in: Capsule())
                .overlay(
                    Capsule().stroke(
                        focused ? Color.accentColor.opacity(0.65) : PanelPalette.cardStroke(scheme),
                        lineWidth: 1
                    )
                )
            } else {
                Button {
                    search.expanded = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .medium))
                        Text("搜索")
                            .font(.system(size: 11.5))
                        Text("/")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(PanelPalette.chip(scheme), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .foregroundStyle(PanelPalette.secondary(scheme))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(PanelPalette.chip(scheme), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct BoardTabButton: View {
    let title: String
    let dotColor: Color?
    let active: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle().fill(dotColor).frame(width: 5.5, height: 5.5)
                }
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                active
                    ? PanelPalette.chipHover(scheme)
                    : (hovered ? PanelPalette.chip(scheme) : Color.clear),
                in: Capsule()
            )
            .foregroundStyle(
                active ? PanelPalette.primary(scheme) : PanelPalette.secondary(scheme)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// Bare SF Symbol buttons are only a few points tall; give every icon-only
/// toolbar button a real 28x28 circular hit target with crisp hover feedback.
private struct ToolbarIconButton: View {
    let systemName: String
    let active: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 28, height: 28)
                .background(
                    active
                        ? Color.accentColor.opacity(0.16)
                        : (hovered ? PanelPalette.chip(scheme) : Color.clear),
                    in: Circle()
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(
            active
                ? Color.accentColor
                : (hovered ? PanelPalette.primary(scheme) : PanelPalette.secondary(scheme))
        )
        .onHover { hovered = $0 }
    }
}

// MARK: - Expandable options bar

private struct MoreBar: View {
    @ObservedObject var vm: PanelViewModel
    @Binding var confirmClear: Bool
    @Environment(\.colorScheme) private var scheme

    private let filters: [(String, ClipKind?)] = [
        ("全部", nil), ("文本", .text), ("链接", .link),
        ("图片", .image), ("文件", .file), ("颜色", .color),
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(filters, id: \.0) { label, kind in
                let active = vm.state.kindFilter == kind
                Button(label) { vm.setKind(kind) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(
                        active ? Color.accentColor : PanelPalette.chip(scheme),
                        in: Capsule()
                    )
                    .foregroundStyle(active ? Color.white : PanelPalette.secondary(scheme))
            }
            Divider().frame(height: 14).padding(.horizontal, 4)
            Button(vm.paused ? "恢复采集" : "暂停采集") { vm.onTogglePause?() }
                .buttonStyle(.borderless)
            Button("设置") { vm.onOpenSettings?() }.buttonStyle(.borderless)
            Button("侧栏") { vm.toggleSidebar() }.buttonStyle(.borderless)
            Button("清空历史…") { confirmClear = true }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
            Spacer()
        }
        .font(.system(size: 11.5))
        .foregroundStyle(PanelPalette.primary(scheme))
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(PanelPalette.chip(scheme))
    }
}

// MARK: - Inline confirmations

private struct ConfirmBar: View {
    let message: String
    let confirmLabel: String
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
            Text(message).font(.system(size: 12, weight: .medium))
            // Buttons sit right after the message instead of hugging the
            // right edge: on a wide screen the far end is out of reach.
            Button("取消", action: onCancel).buttonStyle(.borderless)
            Button(confirmLabel, action: onConfirm)
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
            Spacer()
        }
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(PanelPalette.chip(scheme))
    }
}

private struct NewBoardBar: View {
    @Binding var text: String
    let onCreate: () -> Void
    let onCancel: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            TextField("收藏板名称", text: $text, onCommit: onCreate)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
            Button("创建", action: onCreate).buttonStyle(.borderless)
            Button("取消", action: onCancel).buttonStyle(.borderless)
            Spacer()
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(PanelPalette.chip(scheme))
    }
}

// MARK: - Optional sidebar

private struct SidebarView: View {
    @ObservedObject var vm: PanelViewModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            sidebarRow(title: "全部历史", active: vm.currentBoard == nil) {
                vm.setBoard(nil)
            }
            ForEach(vm.pinboards, id: \.id) { board in
                HStack(spacing: 4) {
                    sidebarRow(title: board.name, active: vm.currentBoard == board.id) {
                        vm.setBoard(board.id)
                    }
                    Button {
                        vm.deletePinboard(board.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(PanelPalette.secondary(scheme))
                }
            }
            Spacer()
        }
        .font(.system(size: 12))
        .foregroundStyle(PanelPalette.primary(scheme))
        .padding(10)
        .frame(width: 152)
    }

    private func sidebarRow(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .regular))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    active ? PanelPalette.chipHover(scheme) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Detail

private struct DetailOverlay: View {
    let clip: Clip
    let onCopy: () -> Void
    let onPaste: () -> Void
    let onPastePlain: () -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            let size = PanelGeometry.detailSize(available: geometry.size)
            ZStack {
                Color.black.opacity(0.42).onTapGesture(perform: onClose)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Text(ClipFormatting.title(for: clip))
                            .font(.system(size: 14, weight: .semibold))
                        Text(ClipFormatting.caption(for: clip))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("复制", action: onCopy).buttonStyle(.borderless)
                        if clip.kind == .text || clip.kind == .link {
                            Button("纯文本", action: onPastePlain).buttonStyle(.borderless)
                        }
                        Button("粘贴", action: onPaste).buttonStyle(.borderedProminent).controlSize(.small)
                        Button("关闭", action: onClose).buttonStyle(.borderless)
                    }
                    Divider()
                    if clip.kind == .image, let path = clip.imagePath {
                        AsyncThumbnailView(path: path, maxPixel: 1200)
                            .padding(8)
                            .background(Checkerboard())
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if clip.kind == .color, let rgb = parsedRGB(clip.text ?? "") {
                        HStack(spacing: 16) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(red: rgb.r, green: rgb.g, blue: rgb.b))
                                .frame(width: 120)
                                .frame(maxHeight: .infinity)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(PanelPalette.cardStroke(scheme), lineWidth: 1)
                                )
                            VStack(alignment: .leading, spacing: 8) {
                                Text((clip.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
                                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                                    .textSelection(.enabled)
                                Text("RGB(\(Int(round(rgb.r * 255))), \(Int(round(rgb.g * 255))), \(Int(round(rgb.b * 255))))")
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                Spacer()
                            }
                            .padding(.top, 4)
                            Spacer()
                        }
                    } else if clip.kind == .file {
                        let paths = ClipMedia.paths(from: clip.files)
                        ScrollView(.vertical) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(paths, id: \.self) { path in
                                    HStack(spacing: 8) {
                                        Image(nsImage: ThumbnailCache.shared.fileIcon(for: path))
                                            .resizable()
                                            .interpolation(.high)
                                            .scaledToFit()
                                            .frame(width: 20, height: 20)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text((path as NSString).lastPathComponent)
                                                .font(.system(size: 12.5, weight: .medium))
                                            Text(path)
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .textSelection(.enabled)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        // fixedSize(horizontal: false) makes long lines
                        // (keys, URLs, base64) wrap at the available width
                        // instead of being clipped on the right edge.
                        ScrollView(.vertical) {
                            Text(ClipFormatting.detailText(for: clip))
                                .font(.system(size: 12.5, design: .monospaced))
                                .lineSpacing(3.5)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(18)
                .frame(width: size.width, height: size.height)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(PanelPalette.panelBorder(scheme), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.28), radius: 18, y: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
