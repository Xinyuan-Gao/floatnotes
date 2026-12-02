import AppKit
import CoreGraphics

enum EdgeTabLayout {
    private static let clearance: CGFloat = 6
    static func stackOverlap(for presentation: EdgeEarPresentation) -> CGFloat {
        presentation.isHorizontal ? 6 : 8
    }

    static func rowSpacing(minimal: Bool, presentation: EdgeEarPresentation) -> CGFloat {
        minimal ? clearance : -stackOverlap(for: presentation)
    }
    static let hotCornerClearance: CGFloat = 80
    static let edgeClearance: CGFloat = 12
    static let visibleTabLimit = 6
    /// Geometry of the sample frames in the earlier paper-rendering fixtures.
    static func earWidth(for style: EdgeEarStyle, minimal: Bool) -> CGFloat {
        if minimal { return 12 }
        return style == .ribbonBookmark ? 32 : 28
    }
    static func earWidth(for presentation: EdgeEarPresentation, minimal: Bool, isControl: Bool = false) -> CGFloat {
        minimal ? 12 : presentation.widths(isControl: isControl).rest
    }
    private static let controlHeight: CGFloat = 44
    private static let pageGap: CGFloat = 4
    private static let attachmentDistance: CGFloat = 20

    struct Display: Equatable {
        let key: String
        let frame: CGRect
        let visibleFrame: CGRect
        let safeFrame: CGRect
        let isMain: Bool
        let scale: CGFloat
        let persistable: Bool
        let mirrorGroup: String?

        init(key: String, frame: CGRect, visibleFrame: CGRect, safeFrame: CGRect? = nil,
             isMain: Bool = false, scale: CGFloat = 1, persistable: Bool = true,
             mirrorGroup: String? = nil) {
            self.key = key
            self.frame = frame
            self.visibleFrame = visibleFrame.intersection(frame)
            self.safeFrame = (safeFrame ?? visibleFrame).intersection(visibleFrame).intersection(frame)
            self.isMain = isMain
            self.scale = scale
            self.persistable = persistable
            self.mirrorGroup = mirrorGroup
        }

        fileprivate func withEphemeralKey(_ offset: Int) -> Self {
            .init(key: "session-duplicate-\(offset)-\(key)", frame: frame, visibleFrame: visibleFrame,
                  safeFrame: safeFrame, isMain: isMain, scale: scale, persistable: false,
                  mirrorGroup: mirrorGroup)
        }
    }

    struct TabPlacement: Equatable {
        let item: EdgeTabItem
        let frame: CGRect
    }

    struct Column: Equatable {
        let displayKey: String
        let edge: EdgeTabSide
        let tabs: [TabPlacement]
        let overflow: [EdgeTabItem]
        let overflowFrame: CGRect?
        let tailFrame: CGRect?

        var hitFrames: [CGRect] {
            tabs.map(\.frame) + [overflowFrame, tailFrame].compactMap { $0 }
        }

        /// A passive containment region for hover retention. Each actual hit window uses a body rectangle.
        var frame: CGRect { hitFrames.reduce(CGRect.null) { $0.union($1) } }
    }

    struct Attachment: Equatable {
        let displayKey: String
        let edge: EdgeTabSide
        let previewFrame: CGRect
        let normalizedY: Double
        let persistable: Bool
    }

    struct Topology {
        let displays: [Display]
        var main: Display? { displays.first(where: \.isMain) ?? displays.first }
        private let stageManagerEnabled: Bool
        private let frontmostBundleID: String?
        private let autoHiddenDockEdge: EdgeTabSide?

        init(displays: [Display], stageManagerEnabled: Bool = false, frontmostBundleID: String? = nil,
             autoHiddenDockEdge: EdgeTabSide? = nil) {
            self.stageManagerEnabled = stageManagerEnabled
            self.frontmostBundleID = frontmostBundleID?.lowercased()
            self.autoHiddenDockEdge = autoHiddenDockEdge
            let sorted = displays.enumerated().sorted { lhs, rhs in
                let l = Self.representativeRank(lhs.element)
                let r = Self.representativeRank(rhs.element)
                return l == r ? lhs.offset < rhs.offset : l < r
            }.map(\.element)
            var mirrorGroups: Set<String> = []
            let logical = sorted.filter { display in
                guard let group = display.mirrorGroup else { return true }
                return mirrorGroups.insert(group).inserted
            }
            let counts = Dictionary(grouping: logical, by: \.key).mapValues(\.count)
            self.displays = logical.enumerated().map { offset, display in
                counts[display.key] == 1 ? display : display.withEphemeralKey(offset)
            }
        }

        private static func representativeRank(_ display: Display) -> Int {
            if display.isMain { return 0 }
            if display.key == display.mirrorGroup { return 1 }
            return 2
        }

        func display(at point: CGPoint) -> Display? {
            displays.first { $0.frame.contains(point) }
        }

        func layout(items: [EdgeTabItem], anchors: [String: DisplayAnchor],
                    minimal: Bool, showTail: Bool, earStyle _: EdgeEarStyle = .tornPaper,
                    presentation: EdgeEarPresentation = .verticalSpine,
                    activeContextBundleID: String? = nil) -> [Column] {
            guard let main else { return [] }
            let online = Set(displays.map(\.key))
            let visible = items.filter { $0.isAvailableInRail && $0.isVisible(in: activeContextBundleID) }
            return displays.flatMap { display in
                let assigned = visible.filter { item in
                    item.displayKey == display.key || (display.key == main.key && !online.contains(item.displayKey))
                }
                return columns(for: display, items: assigned, anchor: anchors[display.key], minimal: minimal,
                               showTail: showTail && (display.key == main.key || !assigned.isEmpty),
                               presentation: presentation)
            }
        }

        private struct Rail {
            var tabs: [EdgeTabItem] = []
            var overflow: [EdgeTabItem] = []
            var tail = false

            var rows: Int { tabs.count + (overflow.isEmpty ? 0 : 1) + (tail ? 1 : 0) }

            func height(minimal: Bool, presentation: EdgeEarPresentation) -> CGFloat {
                tabs.reduce(0) { $0 + EdgeTabLayout.tabHeight($1, minimal: minimal, presentation: presentation) }
                    + CGFloat((overflow.isEmpty ? 0 : 1) + (tail ? 1 : 0))
                    * EdgeTabLayout.controlHeight(minimal: minimal, presentation: presentation)
                    + CGFloat(max(0, rows - 1)) * rowSpacing(minimal: minimal, presentation: presentation)
            }
        }

        private func columns(for display: Display, items: [EdgeTabItem], anchor: DisplayAnchor?,
                             minimal: Bool, showTail: Bool, presentation: EdgeEarPresentation) -> [Column] {
            let preferred = anchor?.preferredEdge ?? .right
            let edges = [preferred, Self.opposite(preferred)]
            let width = earWidth(for: presentation, minimal: minimal)
            let spacing = rowSpacing(minimal: minimal, presentation: presentation)
            let controlWidth = earWidth(for: presentation, minimal: minimal, isControl: true)
            let controlHeight = controlHeight(minimal: minimal, presentation: presentation)
            let bands = edges.reduce(into: [EdgeTabSide: ClosedRange<CGFloat>]()) { result, edge in
                result[edge] = railBand(on: display, edge: edge, width: width)
            }
            var rails: [EdgeTabSide: Rail] = [.left: Rail(), .right: Rail()]

            func fits(_ rail: Rail, on edge: EdgeTabSide) -> Bool {
                guard let band = bands[edge] else { return false }
                let height = rail.height(minimal: minimal, presentation: presentation)
                return ceil(band.lowerBound + height) <= floor(band.upperBound)
            }

            if showTail, let edge = edges.first(where: { fits(Rail(tail: true), on: $0) }) {
                rails[edge]?.tail = true
            }

            var overflow: [EdgeTabItem] = []
            var visible = 0
            let ordered = items.sorted {
                let firstLocal = $0.displayKey == display.key
                let secondLocal = $1.displayKey == display.key
                if firstLocal != secondLocal { return firstLocal }
                if $0.orderIndex != $1.orderIndex { return $0.orderIndex < $1.orderIndex }
                if $0.preferredEdge != $1.preferredEdge { return $0.preferredEdge == preferred }
                return $0.tabID.uuidString < $1.tabID.uuidString
            }
            for item in ordered {
                if visible == visibleTabLimit {
                    overflow.append(item)
                    continue
                }

                let candidates = [item.preferredEdge, Self.opposite(item.preferredEdge)]
                for edge in candidates {
                    var rail = rails[edge]!
                    rail.tabs.append(item)
                    if fits(rail, on: edge) {
                        rails[edge] = rail
                        visible += 1
                        break
                    }
                    if edge == candidates.last { overflow.append(item) }
                }
            }

            if !overflow.isEmpty {
                var best: (edge: EdgeTabSide, rail: Rail)?
                for edge in edges {
                    var rail = rails[edge]!
                    rail.overflow = overflow
                    while !fits(rail, on: edge), let removed = rail.tabs.popLast() {
                        rail.overflow.insert(removed, at: 0)
                    }
                    if fits(rail, on: edge),
                       rail.overflow.count < (best?.rail.overflow.count ?? Int.max) {
                        best = (edge, rail)
                    }
                }
                if let best { rails[best.edge] = best.rail }
            }

            let normalizedY = CGFloat(anchor?.normalizedY ?? 0.42)
            let preferredTop = display.safeFrame.maxY - display.safeFrame.height * normalizedY
            return edges.compactMap { edge in
                guard let rail = rails[edge], rail.rows > 0, let band = bands[edge] else { return nil }
                let height = rail.height(minimal: minimal, presentation: presentation)
                // AppKit rounds display-window origins to points. Select that
                // same origin inside the safe band before deriving hit frames.
                let minimumTop = ceil(band.lowerBound + height)
                let maximumTop = floor(band.upperBound)
                guard minimumTop <= maximumTop else { return nil }
                var y = clamped(preferredTop.rounded(), lower: minimumTop, upper: maximumTop)
                func takeRow(width: CGFloat, height: CGFloat) -> CGRect {
                    let x = railX(on: display, edge: edge, width: width, row: (y - height)...y)
                    let frame = CGRect(x: x, y: y - height, width: width, height: height)
                    y -= height + spacing
                    return frame
                }
                let tabs = rail.tabs.map {
                    TabPlacement(item: $0, frame: takeRow(width: width, height: tabHeight($0, minimal: minimal, presentation: presentation)))
                }
                let overflowFrame = rail.overflow.isEmpty ? nil : takeRow(width: controlWidth, height: controlHeight)
                let tailFrame = rail.tail ? takeRow(width: controlWidth, height: controlHeight) : nil
                return Column(displayKey: display.key, edge: edge, tabs: tabs, overflow: rail.overflow,
                              overflowFrame: overflowFrame, tailFrame: tailFrame)
            }
        }

        private func railBand(on display: Display, edge: EdgeTabSide, width: CGFloat) -> ClosedRange<CGFloat>? {
            let safe = display.safeFrame
            guard !safe.isEmpty, !stageManagerEnabled || edge == .right else { return nil }
            let x = railX(on: display, edge: edge, width: width, row: safe.minY...safe.maxY)
            let fitsWidth = edge == .left ? x + width <= safe.midX - clearance / 2 : x >= safe.midX + clearance / 2
            guard fitsWidth else { return nil }
            var lower = safe.minY + hotCornerClearance
            var upper = safe.maxY - hotCornerClearance
            switch frontmostBundleID {
            case "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.visualstudio.code.oss":
                // Default Activity Bar occupies the left edge. The lower-right terminal/panel can
                // reach the other edge. The persistent side preference is unchanged by this fallback.
                guard edge == .right else { return nil }
                lower = max(lower, safe.minY + min(240, safe.height * 0.30))
                upper = min(upper, safe.maxY - 100)
            case "com.figma.desktop":
                // Avoid the upper controls and bottom tools. Custom inspector layouts use Pause
                // or the menu entry when the display edge itself is in use.
                lower = max(lower, safe.minY + min(140, safe.height * 0.22))
                upper = min(upper, safe.maxY - min(140, safe.height * 0.22))
            default:
                break
            }
            return lower <= upper ? lower...upper : nil
        }

        func railX(on display: Display, edge: EdgeTabSide, width: CGFloat, row: ClosedRange<CGFloat>) -> CGFloat {
            let left = edge == .left
            let physical = left ? display.frame.minX : display.frame.maxX
            let safe = left ? display.safeFrame.minX : display.safeFrame.maxX
            let sharesEdge = displays.contains { other in
                other.key != display.key && (left ? other.frame.maxX : other.frame.minX) == physical &&
                    other.frame.minY < row.upperBound && other.frame.maxY > row.lowerBound
            }
            let inset = safe != physical || sharesEdge || autoHiddenDockEdge == edge ? edgeClearance : 0
            return left ? ceil(safe + inset) : floor(safe - inset) - width
        }

        /// Move the inner edge only. Reserve a central gap even when the two rails
        /// expand simultaneously on a narrow display.
        func expandedEarFrame(from rest: CGRect, edge: EdgeTabSide, displayKey: String, width: CGFloat) -> CGRect {
            guard width.isFinite, let display = displays.first(where: { $0.key == displayKey }),
                  display.safeFrame.contains(rest) else { return rest }
            let safe = display.safeFrame
            let toMiddle = edge == .left ? safe.midX - rest.minX : rest.maxX - safe.midX
            let maximum = max(rest.width, toMiddle - clearance / 2)
            let actual = clamped(width, lower: rest.width, upper: maximum)
            let x = edge == .left ? rest.minX : rest.maxX - actual
            return CGRect(x: x, y: rest.minY, width: actual, height: rest.height)
        }

        func pageFrame(near reference: CGRect, edge: EdgeTabSide, displayKey: String,
                       width: CGFloat, height: CGFloat, earStyle _: EdgeEarStyle = .tornPaper,
                       minimal: Bool = false, presentation: EdgeEarPresentation = .verticalSpine,
                       peek: Bool = false) -> CGRect? {
            guard let display = displays.first(where: { $0.key == displayKey }), !display.safeFrame.isEmpty else {
                return nil
            }
            let safe = display.safeFrame
            let gap = peek ? 10 : pageGap
            let restWidth = earWidth(for: presentation, minimal: minimal)
            let band = safe.minY...safe.maxY
            let outer = safe.insetBy(dx: 0, dy: edgeClearance)
            let left = edge == .left ? max(safe.minX, reference.maxX) + gap
                : railX(on: display, edge: .left, width: restWidth, row: band) + restWidth + gap
            let right = edge == .right ? min(safe.maxX, reference.minX) - gap
                : railX(on: display, edge: .right, width: restWidth, row: band) - gap
            let contentWidth = min(width, right - left)
            let contentHeight = min(height, outer.height)
            guard contentWidth >= 280, contentHeight >= 180 else { return nil }
            let x = edge == .left ? left : right - contentWidth
            let proposedY = peek ? reference.midY - contentHeight / 2 : reference.maxY - contentHeight
            let y = clamped(proposedY, lower: outer.minY, upper: outer.maxY - contentHeight)
            return CGRect(x: x, y: y, width: contentWidth, height: contentHeight)
        }

        func normalizedY(at y: CGFloat, displayKey: String) -> Double? {
            guard let display = displays.first(where: { $0.key == displayKey }), display.safeFrame.height > 0 else {
                return nil
            }
            return Double(clamped((display.safeFrame.maxY - y) / display.safeFrame.height, lower: 0, upper: 1))
        }

        func attachmentCandidate(pointer: CGPoint, frame: CGRect, earStyle _: EdgeEarStyle = .tornPaper,
                                 minimal: Bool = false, presentation: EdgeEarPresentation = .verticalSpine) -> Attachment? {
            guard let display = display(at: pointer), !display.safeFrame.isEmpty else { return nil }
            let safe = display.safeFrame
            let leftDistance = min(abs(pointer.x - display.frame.minX), abs(frame.minX - safe.minX))
            let rightDistance = min(abs(pointer.x - display.frame.maxX), abs(frame.maxX - safe.maxX))
            let edge: EdgeTabSide = leftDistance <= rightDistance ? .left : .right
            let width = earWidth(for: presentation, minimal: minimal)
            let previewHeight = !minimal && presentation.isHorizontal ? presentation.height : EdgeTabLayout.controlHeight
            guard min(leftDistance, rightDistance) <= attachmentDistance,
                  let band = railBand(on: display, edge: edge, width: width),
                  band.upperBound - band.lowerBound >= previewHeight,
                  band.contains(pointer.y) else { return nil }
            let y = clamped(pointer.y - previewHeight / 2, lower: band.lowerBound, upper: band.upperBound - previewHeight)
            let rect = CGRect(x: railX(on: display, edge: edge, width: width, row: y...(y + previewHeight)), y: y,
                              width: width, height: previewHeight)
            guard let normalizedY = normalizedY(at: rect.maxY, displayKey: display.key) else { return nil }
            return Attachment(displayKey: display.key, edge: edge, previewFrame: rect,
                              normalizedY: normalizedY, persistable: display.persistable)
        }

        func avoid(ball: CGRect, for columns: [Column]) -> CGRect? {
            guard let display = display(at: CGPoint(x: ball.midX, y: ball.midY)) ?? main else { return nil }
            let safe = display.safeFrame
            guard !safe.isEmpty, ball.width <= safe.width, ball.height <= safe.height else { return nil }
            let x = clamped(ball.minX, lower: safe.minX, upper: safe.maxX - ball.width)
            let lower = safe.minY
            let upper = safe.maxY - ball.height
            let y = clamped(ball.minY, lower: lower, upper: upper)
            let blocks = columns.filter { $0.displayKey == display.key }.compactMap { column -> CGRect? in
                let padded = column.frame.insetBy(dx: -clearance, dy: -clearance)
                return padded.maxX > x && padded.minX < x + ball.width ? padded : nil
            }
            let candidates = [y, lower, upper] + blocks.flatMap { [$0.minY - ball.height, $0.maxY] }
            return candidates.filter { $0 >= lower && $0 <= upper }
                .sorted { abs($0 - y) < abs($1 - y) }
                .lazy
                .map { CGRect(x: x, y: $0, width: ball.width, height: ball.height) }
                .first { rect in !blocks.contains { $0.intersects(rect) } }
        }

        private static func opposite(_ edge: EdgeTabSide) -> EdgeTabSide {
            edge == .left ? .right : .left
        }
    }

    enum Displays {
        static func current(frontmostBundleID: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                            stageManagerEnabled: Bool? = nil) -> Topology {
            let source = NSScreen.screens.compactMap { screen -> (NSScreen, CGDirectDisplayID)? in
                guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return nil
                }
                return (screen, number.uint32Value)
            }
            let targets = Set(source.map { CGDisplayMirrorsDisplay($0.1) }.filter { $0 != kCGNullDirectDisplay })
            let screens = source.map { screen, id in
                let key = displayUUID(id)
                let mirrors = CGDisplayMirrorsDisplay(id)
                let root = mirrors == kCGNullDirectDisplay ? (targets.contains(id) ? id : nil) : mirrors
                let insets = screen.safeAreaInsets
                let frame = screen.frame
                let safeFrame = CGRect(x: frame.minX + insets.left, y: frame.minY + insets.bottom,
                                       width: max(0, frame.width - insets.left - insets.right),
                                       height: max(0, frame.height - insets.bottom - insets.top))
                return Display(key: key ?? "session-display-\(id)", frame: frame, visibleFrame: screen.visibleFrame,
                               safeFrame: safeFrame, isMain: id == CGMainDisplayID(), scale: screen.backingScaleFactor,
                               persistable: key != nil, mirrorGroup: root.map { displayUUID($0) ?? "session-display-\($0)" })
            }
            return Topology(displays: screens, stageManagerEnabled: stageManagerEnabled ?? currentStageManagerState(),
                            frontmostBundleID: frontmostBundleID, autoHiddenDockEdge: currentAutoHiddenDockEdge())
        }

        private static func displayUUID(_ id: CGDirectDisplayID) -> String? {
            guard let value = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
            return CFUUIDCreateString(nil, value) as String?
        }

        private static func currentStageManagerState() -> Bool {
            // There is no AppKit mode flag. Read the system desktop preference as an advisory hint.
            (CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString)
                as? NSNumber)?.boolValue ?? false
        }

        private static func currentAutoHiddenDockEdge() -> EdgeTabSide? {
            let domain = "com.apple.dock" as CFString
            guard (CFPreferencesCopyAppValue("autohide" as CFString, domain) as? NSNumber)?.boolValue == true,
                  let side = CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String else { return nil }
            return EdgeTabSide(rawValue: side)
        }
    }

    private static func tabHeight(_ item: EdgeTabItem, minimal: Bool, presentation: EdgeEarPresentation) -> CGFloat {
        if minimal { return controlHeight }
        if presentation.isHorizontal { return presentation.height }
        return spineHeight(for: item.label)
    }

    static func spineHeight(for label: String) -> CGFloat {
        let letters = label.filter { !$0.isWhitespace }.count
        return min(148, 58 + CGFloat(letters) * 10)
    }

    private static func controlHeight(minimal: Bool, presentation: EdgeEarPresentation) -> CGFloat {
        minimal || !presentation.isHorizontal ? controlHeight : max(28, presentation.height - 6)
    }

    private static func clamped(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}
