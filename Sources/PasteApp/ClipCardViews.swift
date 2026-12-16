import AppKit
import PasteAgent
import PasteCore
import SwiftUI

/// Light/dark palette for the panel: refined macOS vibrancy with high-contrast
/// elevated cards, crisp hairline borders and soft depth.
enum PanelPalette {
    static func cardSurface(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.white.opacity(0.96) : Color(white: 0.145, opacity: 0.94)
    }

    static func cardStroke(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.08) : Color.white.opacity(0.11)
    }

    static func cardHoverStroke(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.16) : Color.white.opacity(0.22)
    }

    static func panelBorder(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.11) : Color.white.opacity(0.16)
    }

    static func panelHighlight(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.white.opacity(0.55) : Color.white.opacity(0.10)
    }

    static func primary(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.88) : Color.white.opacity(0.94)
    }

    static func secondary(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.52) : Color.white.opacity(0.56)
    }

    static func tertiary(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.36) : Color.white.opacity(0.38)
    }

    static func chip(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.055) : Color.white.opacity(0.09)
    }

    static func chipHover(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.10) : Color.white.opacity(0.16)
    }

    static func divider(_ scheme: ColorScheme) -> Color {
        scheme == .light ? Color.black.opacity(0.065) : Color.white.opacity(0.085)
    }
}

struct CardStripView: View {
    @ObservedObject var vm: PanelViewModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Measure available height so every card fills the strip cleanly.
        GeometryReader { geometry in
            if vm.state.clips.isEmpty {
                emptyState
                    .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                let cardHeight = max(1, geometry.size.height - 26)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 13) {
                            ForEach(Array(vm.state.clips.enumerated()), id: \.element.id) { index, clip in
                                ClipCardView(
                                    clip: clip,
                                    selected: index == vm.state.selection,
                                    shortcutIndex: index + 1,
                                    quickPaste: vm.settings.quickPaste,
                                    referenceTimeMs: vm.referenceTimeMs
                                )
                                .equatable()
                                .frame(height: cardHeight)
                                .id(clip.id)
                                // Single click selects and pastes.
                                .onTapGesture {
                                    vm.select(index: index)
                                    vm.pasteSelected()
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 13)
                    }
                    .onChange(of: vm.showTick) { _, _ in
                        if let firstID = vm.state.clips.first?.id {
                            proxy.scrollTo(firstID, anchor: .leading)
                        }
                    }
                    .onChange(of: vm.navigationTick) { _, _ in
                        guard let newID = selectedID else { return }
                        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.88)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var selectedID: Int64? { PanelLogic.selectedClip(vm.state)?.id }

    private var emptyState: some View {
        let filtering = !vm.state.query.isEmpty || vm.state.kindFilter != nil
        return VStack(spacing: 8) {
            Image(systemName: filtering ? "magnifyingglass" : "doc.on.clipboard")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(PanelPalette.tertiary(scheme))
            Text(filtering ? "没有匹配的剪贴板记录" : "暂无剪贴板历史")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(PanelPalette.secondary(scheme))
            if filtering {
                Text("尝试更换关键词或切换类型筛选")
                    .font(.system(size: 11))
                    .foregroundStyle(PanelPalette.tertiary(scheme))
            }
        }
    }
}

private struct ClipCardView: View, Equatable {
    let clip: Clip
    let selected: Bool
    let shortcutIndex: Int
    let quickPaste: Bool
    let referenceTimeMs: Int64

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    nonisolated static func == (lhs: ClipCardView, rhs: ClipCardView) -> Bool {
        lhs.clip == rhs.clip
            && lhs.selected == rhs.selected
            && lhs.shortcutIndex == rhs.shortcutIndex
            && lhs.quickPaste == rhs.quickPaste
            && lhs.referenceTimeMs == rhs.referenceTimeMs
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 0) {
            header
            content
            caption
        }
        .frame(width: 244)
        .frame(maxHeight: .infinity)
        .background(surface)
        .clipShape(shape)
        .overlay(
            shape.stroke(
                selected
                    ? Color.accentColor
                    : (hovered ? PanelPalette.cardHoverStroke(scheme) : PanelPalette.cardStroke(scheme)),
                lineWidth: selected ? 2 : 1
            )
        )
        .shadow(
            color: selected
                ? Color.accentColor.opacity(scheme == .light ? 0.22 : 0.34)
                : Color.black.opacity(scheme == .light ? (hovered ? 0.11 : 0.06) : (hovered ? 0.36 : 0.22)),
            radius: selected ? 10 : (hovered ? 7 : 4),
            x: 0,
            y: selected ? 4 : (hovered ? 3 : 2)
        )
        .offset(y: hovered && !selected ? -1.5 : 0)
        .scaleEffect(selected ? 1.012 : 1.0)
        .animation(.snappy(duration: 0.16), value: selected)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .zIndex(selected ? 2 : (hovered ? 1 : 0))
        .onHover { hovered = $0 }
    }

    private var surface: Color {
        PanelPalette.cardSurface(scheme)
    }

    // MARK: Header

    private var header: some View {
        let style = headerStyle
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 5) {
                    Image(systemName: kindSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .opacity(0.92)
                    Text(ClipFormatting.title(for: clip))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                Text(ClipFormatting.relativeTime(
                    nowMs: referenceTimeMs,
                    createdAtMs: clip.createdAt
                ))
                .font(.system(size: 10.5, weight: .medium))
                .opacity(0.78)
            }
            Spacer(minLength: 4)
            AsyncAppIconView(
                iconPath: clip.sourceIcon,
                fallbackName: clip.sourceName,
                foreground: style.foreground
            )
        }
        .foregroundStyle(style.foreground)
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(
            LinearGradient(
                colors: [style.top, style.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var kindSymbol: String {
        switch clip.kind {
        case .text: return "doc.text"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "folder"
        case .color: return "paintpalette"
        }
    }

    private var headerStyle: (top: Color, bottom: Color, foreground: Color) {
        switch clip.kind {
        case .text:
            return (
                Color(red: 0.24, green: 0.53, blue: 0.94),
                Color(red: 0.18, green: 0.44, blue: 0.86),
                .white
            )
        case .link:
            return (
                Color(red: 0.09, green: 0.62, blue: 0.84),
                Color(red: 0.05, green: 0.49, blue: 0.74),
                .white
            )
        case .image:
            return (
                Color(red: 0.50, green: 0.38, blue: 0.92),
                Color(red: 0.40, green: 0.28, blue: 0.84),
                .white
            )
        case .file:
            return (
                Color(red: 0.93, green: 0.58, blue: 0.18),
                Color(red: 0.83, green: 0.46, blue: 0.11),
                .white
            )
        case .color:
            if let rgb = parsedRGB(clip.text ?? "") {
                let base = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
                let deeper = Color(
                    red: max(0, rgb.r * 0.85),
                    green: max(0, rgb.g * 0.85),
                    blue: max(0, rgb.b * 0.85)
                )
                let luminance = 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b
                return (base, deeper, luminance > 0.68 ? Color.black.opacity(0.84) : .white)
            }
            return (
                Color(red: 0.88, green: 0.34, blue: 0.54),
                Color(red: 0.75, green: 0.23, blue: 0.44),
                .white
            )
        }
    }

    // MARK: Content

    private var content: some View {
        ClipPreview(clip: clip, surface: surface)
            .foregroundStyle(PanelPalette.primary(scheme))
            .padding(.top, clip.kind == .image ? 8 : 11)
            .padding(.horizontal, clip.kind == .image ? 8 : 13)
            .padding(.bottom, clip.kind == .image ? 6 : 6)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: clip.kind == .image ? .center : .topLeading
            )
            .background {
                if clip.kind == .image {
                    Checkerboard()
                } else {
                    surface
                }
            }
    }

    // MARK: Caption

    private var caption: some View {
        HStack(spacing: 6) {
            if clip.kind == .image, let path = clip.imagePath {
                AsyncImageCaption(path: path, fallback: ClipFormatting.caption(for: clip))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PanelPalette.tertiary(scheme))
                    .lineLimit(1)
            } else {
                Text(ClipFormatting.caption(for: clip))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PanelPalette.tertiary(scheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if (1...9).contains(shortcutIndex) {
                Text(quickPaste ? "⌘\(shortcutIndex)" : "\(shortcutIndex)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected ? Color.accentColor : PanelPalette.secondary(scheme))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        selected
                            ? Color.accentColor.opacity(scheme == .light ? 0.13 : 0.24)
                            : PanelPalette.chip(scheme),
                        in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    )
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .background(surface)
    }
}

// MARK: - Async media views (zero main-thread disk I/O)

private struct AsyncAppIconView: View {
    let iconPath: String
    let fallbackName: String
    let foreground: Color

    @State private var image: NSImage?

    init(iconPath: String, fallbackName: String, foreground: Color) {
        self.iconPath = iconPath
        self.fallbackName = fallbackName
        self.foreground = foreground
        _image = State(initialValue: ThumbnailCache.shared.cachedAppIcon(for: iconPath))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(2)
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            } else {
                Text(String(fallbackName.prefix(1)).uppercased())
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(foreground)
            }
        }
        .frame(width: 26, height: 26)
        .background(
            Color.white.opacity(image == nil ? 0.20 : 0.24),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .task(id: iconPath) {
            guard image == nil, !iconPath.isEmpty else { return }
            if let cached = ThumbnailCache.shared.cachedAppIcon(for: iconPath) {
                image = cached
                return
            }
            image = await ThumbnailCache.shared.loadAppIcon(for: iconPath)
        }
    }
}

struct AsyncThumbnailView: View {
    let path: String
    let maxPixel: Int

    @Environment(\.colorScheme) private var scheme
    @State private var image: NSImage?
    @State private var missing: Bool

    init(path: String, maxPixel: Int) {
        self.path = path
        self.maxPixel = maxPixel
        let cached = ThumbnailCache.shared.cachedThumbnail(for: path, maxPixel: maxPixel)
        _image = State(initialValue: cached)
        _missing = State(initialValue: cached == nil && ThumbnailCache.shared.isKnownMissing(path))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .transition(.opacity.animation(.easeOut(duration: 0.14)))
            } else if missing {
                VStack(spacing: 4) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 18))
                    Text("图片文件已丢失")
                        .font(.caption)
                }
                .foregroundStyle(PanelPalette.secondary(scheme))
            } else {
                ProgressView()
                    .controlSize(.small)
                    .opacity(0.6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(path)#\(maxPixel)") {
            guard image == nil, !missing else { return }
            if let cached = ThumbnailCache.shared.cachedThumbnail(for: path, maxPixel: maxPixel) {
                image = cached
                return
            }
            if let loaded = await ThumbnailCache.shared.loadThumbnail(for: path, maxPixel: maxPixel) {
                image = loaded
            } else {
                missing = true
            }
        }
    }
}

private struct AsyncImageCaption: View {
    let path: String
    let fallback: String

    @State private var label: String

    init(path: String, fallback: String) {
        self.path = path
        self.fallback = fallback
        if let size = ThumbnailCache.shared.cachedPixelSize(at: path) {
            _label = State(initialValue: "\(size.width) × \(size.height)")
        } else {
            _label = State(initialValue: fallback)
        }
    }

    var body: some View {
        Text(label)
            .task(id: path) {
                if let size = ThumbnailCache.shared.cachedPixelSize(at: path) {
                    label = "\(size.width) × \(size.height)"
                    return
                }
                if let size = await ThumbnailCache.shared.loadPixelSize(at: path) {
                    label = "\(size.width) × \(size.height)"
                }
            }
    }
}

/// Transparency checkerboard behind image clips. Batches all dark squares into
/// a single Path so Canvas issues 2 GPU fills total instead of ~450.
struct Checkerboard: View {
    @Environment(\.colorScheme) private var scheme
    private let square: CGFloat = 8

    var body: some View {
        Canvas(opaque: true) { context, size in
            let light = scheme == .light ? Color(white: 0.97) : Color(white: 0.18)
            let dark = scheme == .light ? Color(white: 0.91) : Color(white: 0.135)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(light))

            var darkPath = Path()
            var row = 0
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = (row % 2 == 0) ? square : 0
                while x < size.width {
                    darkPath.addRect(CGRect(x: x, y: y, width: square, height: square))
                    x += square * 2
                }
                y += square
                row += 1
            }
            context.fill(darkPath, with: .color(dark))
        }
    }
}

// MARK: - Content previews

private struct ClipPreview: View {
    let clip: Clip
    let surface: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch clip.kind {
        case .text:
            Text(ClipFormatting.previewText(for: clip))
                .font(.system(size: 13))
                .lineSpacing(3.5)
                .lineLimit(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .overlay(alignment: .bottom) {
                    bottomFade
                }
        case .link:
            LinkPreview(raw: ClipFormatting.previewText(for: clip), surface: surface)
        case .color:
            ColorPreview(raw: clip.text ?? "")
        case .image:
            if let path = clip.imagePath {
                AsyncThumbnailView(path: path, maxPixel: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Text("图片文件已丢失")
                    .font(.caption)
                    .foregroundStyle(PanelPalette.secondary(scheme))
            }
        case .file:
            FilePreview(files: clip.files)
        }
    }

    private var bottomFade: some View {
        LinearGradient(
            colors: [surface.opacity(0), surface],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 18)
        .allowsHitTesting(false)
    }
}

private struct LinkPreview: View {
    let raw: String
    let surface: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = URL(string: trimmed)
        let host = parsed?.host?.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)

        VStack(alignment: .leading, spacing: 7) {
            if let host, !host.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(host)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PanelPalette.primary(scheme))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(PanelPalette.chip(scheme), in: Capsule())
            }
            Text(trimmed)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.accentColor.opacity(scheme == .light ? 0.92 : 0.95))
                .lineSpacing(2.5)
                .lineLimit(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [surface.opacity(0), surface],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 16)
            .allowsHitTesting(false)
        }
    }
}

private struct ColorPreview: View {
    let raw: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let rgb = parsedRGB(raw)
        let swatch = rgb.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? .gray
        let label = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        VStack(alignment: .leading, spacing: 9) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(swatch)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(PanelPalette.cardStroke(scheme), lineWidth: 1)
                )
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(PanelPalette.chip(scheme), in: Capsule())
                if let rgb {
                    Text("\(Int(round(rgb.r * 255))), \(Int(round(rgb.g * 255))), \(Int(round(rgb.b * 255)))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(PanelPalette.tertiary(scheme))
                        .lineLimit(1)
                }
            }
        }
    }
}

/// File clips show async thumbnails for image paths (Finder copies /
/// screenshots) and real macOS Finder icons for all file rows.
private struct FilePreview: View {
    let files: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let paths = ClipMedia.paths(from: files)
        let images = ClipMedia.imagePaths(in: paths, limit: 2)
        return VStack(alignment: .leading, spacing: 6) {
            if !images.isEmpty {
                HStack(spacing: 6) {
                    ForEach(images, id: \.self) { path in
                        AsyncThumbnailView(path: path, maxPixel: 220)
                            .frame(width: 68, height: 68)
                            .background(PanelPalette.chip(scheme))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(PanelPalette.cardStroke(scheme), lineWidth: 1)
                            )
                    }
                }
            }
            ForEach(Array(paths.prefix(images.isEmpty ? 4 : 2)), id: \.self) { path in
                HStack(spacing: 6) {
                    Image(nsImage: ThumbnailCache.shared.fileIcon(for: path))
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                    Text((path as NSString).lastPathComponent)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PanelPalette.chip(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            let shownCount = images.isEmpty ? 4 : 2
            if paths.count > shownCount {
                Text("还有 \(paths.count - shownCount) 个文件…")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PanelPalette.tertiary(scheme))
                    .padding(.leading, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

func parsedRGB(_ raw: String) -> (r: Double, g: Double, b: Double)? {
    guard let hex = ClipClassifier.normalizedColor(raw), hex.count == 7 else { return nil }
    let digits = Array(hex.dropFirst())
    func component(_ high: Character, _ low: Character) -> Double {
        Double(Int(String(high) + String(low), radix: 16) ?? 0) / 255.0
    }
    return (
        component(digits[0], digits[1]),
        component(digits[2], digits[3]),
        component(digits[4], digits[5])
    )
}
