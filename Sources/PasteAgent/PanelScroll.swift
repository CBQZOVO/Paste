import CoreGraphics
import Foundation

/// Input extracted from an `NSEvent` scrollWheel event so trackpad and mouse
/// scroll routing can be unit-tested without AppKit.
public struct PanelScrollInput: Equatable, Sendable {
    public let scrollingDeltaX: CGFloat
    public let scrollingDeltaY: CGFloat
    public let deltaX: CGFloat
    public let deltaY: CGFloat
    public let hasPreciseScrollingDeltas: Bool
    public let naturalVerticalProjection: Bool
    public let isDetailOpen: Bool

    public init(
        scrollingDeltaX: CGFloat = 0,
        scrollingDeltaY: CGFloat = 0,
        deltaX: CGFloat = 0,
        deltaY: CGFloat = 0,
        hasPreciseScrollingDeltas: Bool,
        naturalVerticalProjection: Bool = false,
        isDetailOpen: Bool = false
    ) {
        self.scrollingDeltaX = scrollingDeltaX
        self.scrollingDeltaY = scrollingDeltaY
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.hasPreciseScrollingDeltas = hasPreciseScrollingDeltas
        self.naturalVerticalProjection = naturalVerticalProjection
        self.isDetailOpen = isDetailOpen
    }
}

public enum PanelScrollAction: Equatable, Sendable {
    /// Ignore negligible noise.
    case none
    /// Let AppKit / SwiftUI handle the event natively (1:1 trackpad swipe,
    /// momentum, rubber-banding, or vertical scrolling inside DetailOverlay).
    case passThrough
    /// Project the gesture into a horizontal `NSScrollView` content offset delta
    /// (positive moves right toward older cards).
    case scrollHorizontally(CGFloat)
}

/// Pure scroll routing policy for the horizontal card strip.
///
/// - Detail overlay open: always pass through so long text scrolls natively.
/// - Trackpad horizontal swipe (`hasPreciseScrollingDeltas` & `|dx| >= |dy|`):
///   pass through to the native `NSScrollView` for 1:1 tracking, inertia and
///   rubber-banding.
/// - Trackpad vertical swipe or notched mouse wheel: project cleanly into
///   horizontal scroll offset so any scroll device glides through cards.
public enum PanelScrollPlanner {
    public static let minimumDelta: CGFloat = 0.05
    public static let mouseWheelMultiplier: CGFloat = 32

    public static func planLocal(for input: PanelScrollInput) -> PanelScrollAction {
        if input.isDetailOpen {
            return .passThrough
        }

        if input.hasPreciseScrollingDeltas {
            let absX = abs(input.scrollingDeltaX)
            let absY = abs(input.scrollingDeltaY)
            guard max(absX, absY) >= minimumDelta else { return .none }

            // Native horizontal trackpad swipe (including momentum): never hijack.
            if absX >= absY {
                return .passThrough
            }

            // Vertical two-finger trackpad scroll over the horizontal strip:
            // project smoothly into horizontal scrolling.
            let projected = input.naturalVerticalProjection
                ? input.scrollingDeltaY
                : -input.scrollingDeltaY
            return .scrollHorizontally(projected)
        }

        // Notched mouse wheel (discrete line deltas).
        let absX = abs(input.deltaX)
        let absY = abs(input.deltaY)
        guard max(absX, absY) >= minimumDelta else { return .none }

        let primary = absX >= absY ? input.deltaX : input.deltaY
        let raw = -primary * mouseWheelMultiplier
        let projected = input.naturalVerticalProjection ? -raw : raw
        return .scrollHorizontally(projected)
    }

    /// Fallback when the panel is hovered while another app is active:
    /// AppKit does not route local events to our NSScrollView, so both
    /// horizontal and vertical gestures are converted to a horizontal delta.
    public static func globalHorizontalDelta(for input: PanelScrollInput) -> CGFloat? {
        guard !input.isDetailOpen else { return nil }
        switch planLocal(for: input) {
        case .scrollHorizontally(let delta):
            return delta
        case .passThrough:
            guard abs(input.scrollingDeltaX) >= minimumDelta else { return nil }
            return -input.scrollingDeltaX
        case .none:
            return nil
        }
    }
}
