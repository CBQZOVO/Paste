import AppKit
import PasteAgent
import PasteCore
import SwiftUI

/// Plain value extracted from NSEvent. A global monitor must hop onto the
/// main queue, and NSEvent is not Sendable under Swift 6 — carrying only
/// these values keeps the keyboard rules identical for both event paths.
private struct KeyEventInfo: Sendable {
    let keyCode: UInt16
    let command: Bool
    let control: Bool
    let characters: String

    init(_ event: NSEvent) {
        keyCode = event.keyCode
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        command = flags.contains(.command)
        control = flags.contains(.control)
        characters = event.charactersIgnoringModifiers ?? ""
    }
}

/// Same idea for scroll wheels: deltas plus the pointer position at the
/// moment of the event, so the global fallback can tell whether the cursor
/// was actually over the panel.
private struct WheelEventInfo: Sendable {
    let deltaX: Double
    let deltaY: Double
    let scrollingDeltaX: Double
    let scrollingDeltaY: Double
    let hasPreciseDeltas: Bool
    let mouseX: Double
    let mouseY: Double

    init(_ event: NSEvent) {
        deltaX = Double(event.deltaX)
        deltaY = Double(event.deltaY)
        scrollingDeltaX = Double(event.scrollingDeltaX)
        scrollingDeltaY = Double(event.scrollingDeltaY)
        hasPreciseDeltas = event.hasPreciseScrollingDeltas
        let point = NSEvent.mouseLocation
        mouseX = Double(point.x)
        mouseY = Double(point.y)
    }
}

/// Preferred path: the window receives its own keyDown events and can
/// consume them before they reach the first responder.
@MainActor
private final class KeyPanel: NSPanel {
    var keyHandler: ((KeyEventInfo) -> Bool)?

    // Borderless panels default to canBecomeKey = false on macOS, which blocks
    // TextField's field editor (NSTextView) and IME input from ever activating.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(KeyEventInfo(event)) == true { return }
        super.sendEvent(event)
    }
}

/// Hosts the SwiftUI panel in a borderless NSPanel. Placement uses
/// NSScreen.visibleFrame, which already excludes the Dock and menu bar.
@MainActor
final class PanelWindow {
    /// Toolbar + card row fit comfortably in 326pt.
    private static let panelHeight: CGFloat = 326

    private let panel: KeyPanel
    private let viewModel: PanelViewModel
    private var globalClickMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalWheelMonitor: Any?
    private var localWheelMonitor: Any?
    private var shownAt = Date.distantPast
    private var isShowing = false
    private var hideGeneration = 0

    init(viewModel: PanelViewModel) {
        self.viewModel = viewModel
        let frame = NSRect(x: 0, y: 0, width: 1200, height: PanelWindow.panelHeight)
        let panel = KeyPanel(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        // NSPanel defaults to becomesKeyOnlyIfNeeded = true, which stops it
        // from ever taking key status on its own.
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let effect = NSVisualEffectView(frame: frame)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 18
        effect.layer?.masksToBounds = true
        let hosting = NSHostingView(rootView: PanelRootView(vm: viewModel))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = effect
        self.panel = panel

        panel.keyHandler = { [weak self] info in
            self?.handleKey(info) ?? false
        }
    }

    var isVisible: Bool { isShowing && panel.isVisible }

    func show() {
        guard let screen = Self.screenWithCursor() ?? NSScreen.main else { return }
        let position = viewModel.settings.panelPosition
        let rect = PanelGeometry.frame(
            visible: screen.visibleFrame,
            panelHeight: Self.panelHeight,
            position: position
        )
        let finalRect = rect.insetBy(dx: 10, dy: 0)
        let slideOffset: CGFloat
        switch position {
        case "top": slideOffset = 14
        case "bottom": slideOffset = -14
        default: slideOffset = 0
        }
        let startRect = finalRect.offsetBy(dx: 0, dy: slideOffset)

        // Activate BEFORE asking the panel to become key: an inactive app
        // cannot own a key window. Activation is asynchronous, so makeKey is
        // also repeated on the next run-loop turn.
        hideGeneration += 1
        isShowing = true
        shownAt = Date()
        NSApplication.shared.activate()
        NSRunningApplication.current.activate(options: [])

        viewModel.refetch(resetSelection: true)
        viewModel.showTick += 1

        panel.alphaValue = 0
        panel.setFrame(startRect, display: false)
        panel.makeKeyAndOrderFront(nil)
        panel.makeKey()
        // Clear any leftover field editor from a previous search.
        _ = panel.makeFirstResponder(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(finalRect, display: true)
        }

        NSLog("[paste] panel shown; keyWindow=%d", panel.isKeyWindow ? 1 : 0)
        installFocusWatch()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.panel.makeKey()
        }
    }

    func hide(animated: Bool = true) {
        removeFocusWatch()
        isShowing = false
        hideGeneration += 1
        let gen = hideGeneration

        guard animated, panel.isVisible else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            // Clear search, focus and the detail overlay so a stale state cannot
            // change what Esc or a letter key does on the next open.
            viewModel.resetForHide()
            return
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.10
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hideGeneration == gen, !self.isShowing else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.viewModel.resetForHide()
            }
        }
    }

    /// Auto-hide triggers plus keyboard/wheel monitors. Global monitors see
    /// events belonging to OTHER apps, local ones see this app's events. A
    /// key the rules pass through travels on to sendEvent, which re-runs the
    /// same side-effect-free checks before handing it to the field editor.
    private func installFocusWatch() {
        removeFocusWatch()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isVisible else { return }
                    // show() insets the window frame by 10pt; expand it back
                    // so clicks on the visual edge do not count as "outside".
                    if !self.panel.frame.insetBy(dx: -10, dy: 0).contains(NSEvent.mouseLocation) {
                        self.hide()
                    }
                }
            }
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let info = KeyEventInfo(event)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isVisible else { return }
                    _ = self.handleKey(info)
                }
            }
        }
        globalWheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let info = WheelEventInfo(event)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isVisible else { return }
                    _ = self.handleGlobalWheel(info)
                }
            }
        }
        // Events belonging to THIS app, even when the panel is not the key
        // window. Returning nil consumes the event, so the app behind the
        // panel never sees arrows/Enter while it is open.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            // Do not steal keys from another window of this app (the settings
            // window). A nil keyWindow means nobody else owns the event.
            if let keyWindow = NSApplication.shared.keyWindow,
               keyWindow !== self.panel { return event }
            let info = KeyEventInfo(event)
            return self.handleKey(info) ? nil : event
        }
        localWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isVisible else { return event }
            // Let native horizontal trackpad swipes (and DetailOverlay vertical
            // scroll) flow straight into NSScrollView; only intercept vertical
            // scroll over the card strip to project it horizontally.
            return self.handleLocalWheel(WheelEventInfo(event)) ? nil : event
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    private func removeFocusWatch() {
        for monitor in [globalClickMonitor, globalKeyMonitor, globalWheelMonitor,
                        localKeyMonitor, localWheelMonitor] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        globalClickMonitor = nil
        globalKeyMonitor = nil
        globalWheelMonitor = nil
        localKeyMonitor = nil
        localWheelMonitor = nil
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    @objc private func appActivated(_ note: Notification) {
        // Activating ourselves can produce an activation notification for
        // the previously frontmost app; ignore that short window so the
        // panel is not hidden the moment it appears.
        guard isVisible,
              Date().timeIntervalSince(shownAt) > 0.5,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                  as? NSRunningApplication else { return }
        if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            hide()
        }
    }

    /// The screen under the cursor, falling back to the main screen.
    private static func screenWithCursor() -> NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(point) }
    }

    // MARK: - Wheel & Trackpad

    private func scrollInput(from info: WheelEventInfo) -> PanelScrollInput {
        PanelScrollInput(
            scrollingDeltaX: CGFloat(info.scrollingDeltaX),
            scrollingDeltaY: CGFloat(info.scrollingDeltaY),
            deltaX: CGFloat(info.deltaX),
            deltaY: CGFloat(info.deltaY),
            hasPreciseScrollingDeltas: info.hasPreciseDeltas,
            naturalVerticalProjection: viewModel.settings.wheelDirection == "natural",
            isDetailOpen: viewModel.state.detailClipId != nil
        )
    }

    /// Returns true when the event was consumed (projected into horizontal
    /// scroll); returns false to let AppKit / SwiftUI handle it natively.
    private func handleLocalWheel(_ info: WheelEventInfo) -> Bool {
        guard panel.frame.contains(NSPoint(x: info.mouseX, y: info.mouseY)) else {
            return false
        }
        switch PanelScrollPlanner.planLocal(for: scrollInput(from: info)) {
        case .passThrough, .none:
            return false
        case .scrollHorizontally(let deltaX):
            return scrollCardStrip(by: deltaX)
        }
    }

    private func handleGlobalWheel(_ info: WheelEventInfo) -> Bool {
        guard panel.frame.contains(NSPoint(x: info.mouseX, y: info.mouseY)) else {
            return false
        }
        guard let deltaX = PanelScrollPlanner.globalHorizontalDelta(for: scrollInput(from: info)) else {
            return false
        }
        return scrollCardStrip(by: deltaX)
    }

    @discardableResult
    private func scrollCardStrip(by deltaX: CGFloat) -> Bool {
        guard let contentView = panel.contentView,
              let scrollView = Self.findHorizontalScrollView(in: contentView),
              let documentView = scrollView.documentView else {
            return false
        }
        let clipView = scrollView.contentView
        let maxX = max(0, documentView.bounds.width - clipView.bounds.width)
        guard maxX > 0 else { return true }
        let targetX = min(max(clipView.bounds.origin.x + deltaX, 0), maxX)
        if abs(targetX - clipView.bounds.origin.x) >= 0.01 {
            clipView.scroll(to: NSPoint(x: targetX, y: clipView.bounds.origin.y))
            scrollView.reflectScrolledClipView(clipView)
        }
        return true
    }

    private static func findHorizontalScrollView(in root: NSView) -> NSScrollView? {
        var candidates: [NSScrollView] = []
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if let sv = view as? NSScrollView {
                candidates.append(sv)
            }
            stack.append(contentsOf: view.subviews)
        }
        // Prefer the scroll view whose document overflows horizontally (the card strip).
        if let horizontal = candidates.first(where: { sv in
            let docWidth = sv.documentView?.bounds.width ?? 0
            return docWidth > sv.contentView.bounds.width + 1
        }) {
            return horizontal
        }
        return candidates.max { $0.bounds.width < $1.bounds.width }
    }

    // MARK: - Keyboard

    private func handleKey(_ info: KeyEventInfo) -> Bool {
        let cmd = info.command
        let ctrl = info.control
        let chars = info.characters
        // SwiftUI's TextField uses an NSTextView field editor. While one is
        // editing (search box, new-board name), yield every key except Escape
        // (and even Escape while an IME has active marked text) so typing,
        // candidate selection, Return and text-editing shortcuts work natively.
        let textView = panel.firstResponder as? NSTextView
        let editing = textView != nil
        if editing {
            if info.keyCode != 53 || textView?.hasMarkedText() == true {
                return false
            }
        }
        let inSearch = viewModel.search.focused || editing

        switch info.keyCode {
        case 53: // Escape
            if inSearch && viewModel.hasActiveQuery {
                viewModel.clearSearch()
            } else if viewModel.state.detailClipId != nil {
                viewModel.closeDetail()
            } else {
                hide()
            }
            return true
        case 36: // Return
            viewModel.pasteSelected(plain: cmd || ctrl)
            return true
        case 49: // Space — full-content preview
            if inSearch && viewModel.hasActiveQuery { return false }
            viewModel.toggleDetail()
            return true
        case 123, 124: // Left / Right
            // Only yield to caret movement when the search box actually has
            // text; a stale focus flag must not block card navigation.
            if inSearch && viewModel.hasActiveQuery { return false }
            viewModel.move(info.keyCode == 123 ? -1 : 1)
            return true
        case 48: // Tab — cycle kind filter
            viewModel.cycleKind()
            return true
        case 51, 117: // Delete / Forward Delete
            if inSearch && viewModel.hasActiveQuery { return false }
            viewModel.deleteSelected()
            return true
        default:
            break
        }

        let lower = chars.lowercased()
        if cmd && lower == "p" { viewModel.pinSelected(); return true }
        if cmd && lower == "b" { viewModel.toggleSidebar(); return true }
        if cmd && lower == "c" { viewModel.copySelected(); return true }

        // Typing anywhere jumps into search. Feed the character directly so
        // the first keystroke is never lost; "/" just expands the field.
        if !cmd && !ctrl, let character = chars.first,
           character.isLetter || character.isNumber || character == "/" {
            if !inSearch {
                if character == "/" {
                    viewModel.beginSearch()
                } else {
                    viewModel.appendToQuery(String(character))
                }
                return true
            }
        }
        return false
    }
}
