import CoreGraphics
import Foundation

/// One mouse gesture, in AppKit screen points. The initial frame never follows the moving window.
struct WindowFrameInteraction {
    enum MoveSource: Equatable { case titlebar, editorBlank }
    enum Kind: Equatable { case move(MoveSource), liveResize }

    static let movementThreshold: CGFloat = 3
    let id = UUID()
    let kind: Kind
    let startFrame: CGRect
    let startDisplay: UInt32?
    private let startPointer: CGPoint
    private(set) var isTracking: Bool
    var resizeInterrupted = false

    init(kind: Kind, frame: CGRect, pointer: CGPoint, startDisplay: UInt32? = nil) {
        self.kind = kind
        startFrame = frame
        startPointer = pointer
        self.startDisplay = startDisplay
        isTracking = kind == .liveResize
    }

    mutating func moveOrigin(to pointer: CGPoint) -> CGPoint? {
        guard case .move = kind else { return nil }
        let dx = pointer.x - startPointer.x
        let dy = pointer.y - startPointer.y
        guard isTracking || max(abs(dx), abs(dy)) > Self.movementThreshold else { return nil }
        isTracking = true
        return CGPoint(x: startFrame.minX + dx, y: startFrame.minY + dy)
    }

    static func displayIndex(for frame: CGRect, displays: [CGRect], startingAt start: Int?,
                             pointer: CGPoint?) -> Int? {
        func overlap(_ index: Int) -> CGFloat {
            let area = displays[index].intersection(frame)
            return area.isEmpty ? 0 : area.width * area.height
        }
        let pointed = pointer.flatMap { point in displays.firstIndex { $0.contains(point) } }
        if let start, displays.indices.contains(start) {
            // Crossing the seam with only the pointer must not snap the whole window.
            if let pointed, pointed != start, overlap(pointed) > overlap(start) { return pointed }
            return start
        }
        return pointed ?? displays.indices.filter { overlap($0) > 0 }.max { overlap($0) < overlap($1) }
    }

    /// Preserve horizontal overflow, including on reopen and display changes. Keep enough
    /// header visible for a drag outside the trailing controls (which occupy up to 175pt).
    /// Vertical bounds retain the existing behavior; oversized notes keep a reachable header.
    static func clamp(_ frame: CGRect, to visible: CGRect) -> CGRect {
        guard !visible.isEmpty, !frame.isEmpty else { return frame }
        let grabWidth = min(220, frame.width, visible.width)
        let x = min(max(frame.minX, visible.minX + grabWidth - frame.width), visible.maxX - grabWidth)
        let reachableHeight = frame.height <= visible.height ? frame.height : min(30, visible.height)
        let top = min(max(frame.maxY, visible.minY + reachableHeight), visible.maxY)
        return CGRect(x: x, y: top - frame.height, width: frame.width, height: frame.height)
    }
}
