import AppKit

enum PinnedAnnotationHandle {
    enum Edge { case minimum, maximum }
    case box(x: Edge?, y: Edge?)
    case endpoint(Int)
}

extension PinnedAnnotation {
    func selectionHandles(in target: CGRect) -> [(kind: PinnedAnnotationHandle, point: CGPoint)] {
        switch tool {
        case .rectangle, .mosaic:
            let box = pointBounds(in: target)
            return [
                (.box(x: .minimum, y: .minimum), CGPoint(x: box.minX, y: box.minY)),
                (.box(x: .maximum, y: .minimum), CGPoint(x: box.maxX, y: box.minY)),
                (.box(x: .minimum, y: .maximum), CGPoint(x: box.minX, y: box.maxY)),
                (.box(x: .maximum, y: .maximum), CGPoint(x: box.maxX, y: box.maxY)),
                (.box(x: .minimum, y: nil), CGPoint(x: box.minX, y: box.midY)),
                (.box(x: .maximum, y: nil), CGPoint(x: box.maxX, y: box.midY)),
                (.box(x: nil, y: .minimum), CGPoint(x: box.midX, y: box.minY)),
                (.box(x: nil, y: .maximum), CGPoint(x: box.midX, y: box.maxY))
            ]
        case .arrow:
            return points.enumerated().map { (.endpoint($0.offset), Self.viewPoint($0.element, in: target)) }
        case .highlighter, .text:
            return []
        }
    }

    func hitForSelection(_ point: CGPoint, in target: CGRect) -> Bool {
        let box = bounds(in: target).insetBy(dx: -5, dy: -5)
        switch tool {
        case .rectangle where options.style == .ellipse:
            return CGPath(ellipseIn: box, transform: nil).contains(point)
        case .rectangle, .mosaic, .text:
            return box.contains(point)
        case .arrow, .highlighter:
            let unit = min(target.width, target.height)
            let tolerance = max(7, unit * (tool == .arrow ? 0.035 : 0.052))
            return zip(points, points.dropFirst()).contains { first, last in
                Self.distance(point, toSegmentFrom: Self.viewPoint(first, in: target),
                              to: Self.viewPoint(last, in: target)) <= tolerance
            }
        }
    }

    func moving(by delta: CGPoint, in target: CGRect) -> Self {
        let box = tool == .text ? bounds(in: target) : pointBounds(in: target)
        let dx = Self.clamped(delta.x, between: (target.minX - box.minX) / target.width,
                              and: (target.maxX - box.maxX) / target.width)
        let dy = Self.clamped(delta.y, between: (target.minY - box.minY) / target.height,
                              and: (target.maxY - box.maxY) / target.height)
        var moved = self
        moved.points = points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        return moved
    }

    func resizing(_ handle: PinnedAnnotationHandle, to point: CGPoint, in target: CGRect) -> Self {
        var resized = self
        switch handle {
        case .endpoint(let index):
            guard points.indices.contains(index) else { return self }
            resized.points[index] = point
        case .box(let x, let y):
            guard let first = points.first, let last = points.last else { return self }
            let minWidth = min(8 / target.width, abs(first.x - last.x))
            let minHeight = min(8 / target.height, abs(first.y - last.y))
            let newX = Self.resizedAxis(x, first.x, last.x, proposed: point.x, minimumSize: minWidth)
            let newY = Self.resizedAxis(y, first.y, last.y, proposed: point.y, minimumSize: minHeight)
            resized.points = [CGPoint(x: newX.0, y: newY.0), CGPoint(x: newX.1, y: newY.1)]
        }
        return resized
    }

    static func viewPoint(_ normalized: CGPoint, in target: CGRect) -> CGPoint {
        CGPoint(x: target.minX + normalized.x * target.width, y: target.minY + normalized.y * target.height)
    }

    private func pointBounds(in target: CGRect) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else { return .zero }
        return CGRect(x: target.minX + minX * target.width, y: target.minY + minY * target.height,
                      width: (maxX - minX) * target.width, height: (maxY - minY) * target.height)
    }

    private static func resizedAxis(_ edge: PinnedAnnotationHandle.Edge?, _ a: CGFloat, _ b: CGFloat,
                                    proposed: CGFloat, minimumSize: CGFloat) -> (CGFloat, CGFloat) {
        let lower = min(a, b), upper = max(a, b)
        let newLower = edge == .minimum ? min(proposed, upper - minimumSize) : lower
        let newUpper = edge == .maximum ? max(proposed, lower + minimumSize) : upper
        return a <= b ? (newLower, newUpper) : (newUpper, newLower)
    }

    private static func clamped(_ value: CGFloat, between lower: CGFloat, and upper: CGFloat) -> CGFloat {
        guard lower <= upper else { return 0 }
        return min(max(value, lower), upper)
    }

    private static func distance(_ point: CGPoint, toSegmentFrom start: CGPoint, to end: CGPoint) -> CGFloat {
        let dx = end.x - start.x, dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(point.x - start.x, point.y - start.y) }
        let t = clamped(((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared,
                        between: 0, and: 1)
        return hypot(point.x - start.x - t * dx, point.y - start.y - t * dy)
    }
}
