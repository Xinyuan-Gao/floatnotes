import Foundation

private let library = UUID()
private let mainFrame = CGRect(x: 0, y: 0, width: 1480, height: 980)
private func tab(_ index: Int, screen: String = "main", edge: EdgeTabSide = .right,
                 label: String = "悬页") -> EdgeTabItem {
    EdgeTabItem(libraryID: library, noteID: UUID(), label: label, preferredEdge: edge,
                orderIndex: index, displayKey: screen)
}

private func require(_ value: @autoclosure () -> Bool, _ failure: String) {
    precondition(value(), failure)
}

@main
enum EdgeLayoutCheck {
    static func main() {
        let dock = CGRect(x: 54, y: 0, width: 1426, height: 950)
        let standard = EdgeTabLayout.Display(key: "main", frame: mainFrame, visibleFrame: dock,
            safeFrame: CGRect(x: 54, y: 0, width: 1426, height: 937), isMain: true, scale: 2)
        let single = EdgeTabLayout.Topology(displays: [standard])
        let items = (0..<10).map { tab($0, edge: $0.isMultiple(of: 2) ? .left : .right) }
        let columns = single.layout(items: items, anchors: [:], minimal: false, showTail: true)
        let placements = columns.flatMap(\.tabs)
        require(placements.count == 6, "six tabs is an aggregate screen limit")
        require(Set(placements.map { $0.item.tabID }).count == 6, "one placement per identity")
        require(columns.flatMap(\.overflow).count == 4 && columns.filter { $0.overflowFrame != nil }.count == 1,
                "overflow forms one +N row")
        require(columns.filter { $0.tailFrame != nil }.count == 1, "one launcher tail per screen")
        let bodyRects = placements.map(\.frame) + columns.compactMap(\.overflowFrame) + columns.compactMap(\.tailFrame)
        for (index, frame) in bodyRects.enumerated() {
            require(frame.width == 30, "the default vertical spine rests at 30 pt")
            require(frame.minX >= 54 + 12 && frame.maxX <= 1480 - 12, "side Dock and activation corridor")
            require(frame.minY >= 80 && frame.maxY <= 937 - 80, "corner and notch clearance")
            require(!bodyRects.dropFirst(index + 1).contains { $0.intersects(frame) }, "separate hit rectangles")
        }
        let ribbons = single.layout(items: items, anchors: [:], minimal: false, showTail: true, earStyle: .ribbonBookmark)
        require(ribbons.flatMap(\.hitFrames).allSatisfy { $0.width == 30 }, "material does not change live spine width")
        require(EdgeTabLayout.earWidth(for: .ribbonBookmark, minimal: false) == 32 &&
                EdgeTabLayout.earWidth(for: .tornPaper, minimal: false) == 28,
                "previous offline capture dimensions remain available for their pixel checksums")
        require(ribbons.flatMap(\.tabs).count == 6, "ribbon construction preserves the six-tab cap")
        for column in ribbons {
            let frames = column.hitFrames.sorted { $0.maxY > $1.maxY }
            for (top, bottom) in zip(frames, frames.dropFirst()) {
                require(top.minY - bottom.maxY == 6, "rows leave an unclaimed six-point gap")
            }
            for frame in frames {
                let inset = column.edge == .left ? frame.minX - standard.safeFrame.minX : standard.safeFrame.maxX - frame.maxX
                require(inset == 12, "outward edge clearance is mirrored")
            }
        }
        let left = columns.first { $0.edge == .left }!
        let inGap = CGPoint(x: left.frame.midX, y: left.tabs[0].frame.minY - 2)
        require(left.frame.contains(inGap) && !bodyRects.contains { $0.contains(inGap) }, "column gaps stay unclaimed")
        let minimal = single.layout(items: items, anchors: [:], minimal: true, showTail: false).flatMap(\.tabs)
        require(minimal.count == 6 && minimal.allSatisfy { $0.frame.width == 12 && $0.frame.height == 44 },
                "minimal tabs keep 12 × 44 pt")
        print("PASS capped mixed columns, one overflow and launcher, exact hit body, corners/Dock/notch/minimal")

        var unboundContext = items
        for index in unboundContext.indices.prefix(6) {
            unboundContext[index].boundAppBundleIDs = ["com.figma.desktop"]
        }
        unboundContext[0].boundAppBundleIDs.append("com.google.chrome")
        let noContext = single.layout(items: unboundContext, anchors: [:], minimal: false, showTail: true)
        let globalIDs = Set(items.suffix(4).map(\.tabID))
        require(Set(noContext.flatMap(\.tabs).map(\.item.tabID)) == globalIDs,
                "only global tabs are visible before an external context is known")
        require(noContext.flatMap(\.overflow).isEmpty && noContext.allSatisfy { $0.overflowFrame == nil },
                "unmatched bindings cannot reserve an overflow slot")
        let chrome = single.layout(items: unboundContext, anchors: [:], minimal: false,
                                   showTail: true, activeContextBundleID: " \tCOM.GOOGLE.Chrome\n")
        require(Set(chrome.flatMap(\.tabs).map(\.item.tabID)) == globalIDs.union([items[0].tabID]),
                "multiple bindings are a disjunction and normalize the context identifier")
        require(chrome.flatMap(\.overflow).isEmpty && chrome.allSatisfy { $0.overflowFrame == nil },
                "unmatched rows with higher rank cannot occupy slots or create +N")
        let figmaColumns = single.layout(items: unboundContext, anchors: [:], minimal: false,
                                         showTail: true, activeContextBundleID: "com.figma.desktop")
        require(figmaColumns.flatMap(\.hitFrames) == columns.flatMap(\.hitFrames)
                && figmaColumns.flatMap(\.tabs).map(\.item.tabID) == columns.flatMap(\.tabs).map(\.item.tabID)
                && figmaColumns.flatMap(\.overflow).map(\.tabID) == columns.flatMap(\.overflow).map(\.tabID),
                "matching all scoped rows restores the same geometry and overflow")
        let figmaVisible = figmaColumns.flatMap(\.tabs).map(\.item.tabID) + figmaColumns.flatMap(\.overflow).map(\.tabID)
        require(globalIDs.isSubset(of: Set(figmaVisible)), "global tabs remain accessible regardless of external context")
        print("PASS nil and unmatched contexts, globally visible tabs, multi-App visibility and filtered 6/+N capacity")

        var mixed = unboundContext
        for index in [0, 2, 4, 6, 8] {
            mixed[index].tabKind = .aiAction
            mixed[index].aiAction = .init(preset: index.isMultiple(of: 4) ? .summarize : .translate)
        }
        var inert = tab(11)
        inert.tabKind = .aiAction
        let mixedFigma = single.layout(items: mixed + [inert], anchors: [:], minimal: false,
                                      showTail: true, activeContextBundleID: "com.figma.desktop")
        require(mixedFigma.flatMap(\.tabs).count == 6 && mixedFigma.flatMap(\.overflow).count == 4,
                "note and configured action ears share the six visible slots and +N overflow")
        require(mixedFigma.flatMap(\.tabs).filter { $0.item.tabKind == .aiAction }.count == 3 &&
                mixedFigma.flatMap(\.overflow).filter { $0.tabKind == .aiAction }.count == 2,
                "both kinds keep rank throughout the same layout")
        let mixedChrome = single.layout(items: mixed + [inert], anchors: [:], minimal: false,
                                       showTail: true, activeContextBundleID: "com.google.chrome")
        require(Set(mixedChrome.flatMap(\.tabs).map(\.item.tabID)) == globalIDs.union([items[0].tabID]) &&
                mixedChrome.flatMap(\.overflow).isEmpty,
                "app filtering includes either kind and ignores reserved unconfigured actions")
        print("PASS mixed note/action capacity, context filtering, shared rank and inert reservation")

        let rightDockFrame = CGRect(x: 0, y: 57, width: 1410, height: 900)
        let rightDock = EdgeTabLayout.Display(key: "main", frame: mainFrame, visibleFrame: rightDockFrame, isMain: true)
        let rightColumn = EdgeTabLayout.Topology(displays: [rightDock]).layout(items: [tab(0)], anchors: [:],
            minimal: false, showTail: false)[0]
        require(rightColumn.frame.maxX <= 1410 - 12 && rightColumn.frame.minY >= 57 + 80,
                "right and bottom reservations use visible coordinates")
        let stage = EdgeTabLayout.Topology(displays: [standard], stageManagerEnabled: true)
        require(stage.layout(items: [tab(0, edge: .left)], anchors: [:], minimal: false, showTail: false)[0].edge == .right,
                "unavailable left Stage Manager edge falls back to right")
        let code = EdgeTabLayout.Topology(displays: [standard], frontmostBundleID: "com.microsoft.VSCode")
        let codeColumn = code.layout(items: [tab(0, edge: .left)], anchors: [:], minimal: false, showTail: false)[0]
        require(codeColumn.edge == .right && codeColumn.frame.minY > standard.safeFrame.minY + 80,
                "VS Code uses right side above lower tool panel")
        let figma = EdgeTabLayout.Topology(displays: [standard], frontmostBundleID: "com.figma.Desktop")
        let figmaColumn = figma.layout(items: [tab(0, edge: .left)], anchors: [:], minimal: false, showTail: false)[0]
        require(figmaColumn.frame.minY > standard.safeFrame.minY + 80 &&
                figmaColumn.frame.maxY < standard.safeFrame.maxY - 80, "Figma avoids toolbar bands")
        print("PASS side Dock, Stage Manager fallback, known app geometric reservations")

        let externalFrame = CGRect(x: -1200, y: 130, width: 1200, height: 800)
        let external = EdgeTabLayout.Display(key: "east-port", frame: externalFrame, visibleFrame: externalFrame, scale: 1)
        let topology = EdgeTabLayout.Topology(displays: [external, standard])
        let externalItems = (20..<25).map { tab($0, screen: "east-port", edge: .right) }
        let externalAnchor = DisplayAnchor(libraryID: library, displayKey: "east-port",
                                          preferredEdge: .right, normalizedY: 0.2)
        let online = topology.layout(items: items + externalItems, anchors: ["east-port": externalAnchor],
                                     minimal: false, showTail: true)
        let moved = single.layout(items: items + externalItems, anchors: ["east-port": externalAnchor],
                                  minimal: false, showTail: true)
        require(online.filter { $0.displayKey == "east-port" }.flatMap(\.tabs).count == 5, "negative coordinate external")
        require(online.filter { $0.displayKey == "east-port" }.allSatisfy { $0.frame.maxX <= -12 },
                "right seam clearance on external")
        require(online.filter { $0.displayKey == "main" && $0.edge == .left }.allSatisfy { $0.frame.minX >= 12 },
                "left seam clearance on main")
        require(topology.display(at: CGPoint(x: -20, y: 500))?.scale == 1 && topology.main?.scale == 2,
                "point routing uses logical pt across mixed scaling")
        require(moved.flatMap(\.tabs).count == 6 && moved.flatMap(\.overflow).count == 9, "unplug moves external overflow")
        require(Set(moved.flatMap(\.overflow).filter { $0.displayKey == "east-port" }.map(\.tabID)) ==
                Set(externalItems.map(\.tabID)), "offline fallback preserves preferred IDs and does not displace main tabs")
        require(online == topology.layout(items: items + externalItems, anchors: ["east-port": externalAnchor],
                                           minimal: false, showTail: true), "reconnect reproduces the original columns")
        var scopedExternal = externalItems
        for index in scopedExternal.indices {
            scopedExternal[index].boundAppBundleIDs = index.isMultiple(of: 2) ? ["com.figma.desktop"] : ["com.google.chrome"]
        }
        let scopedIDs = Set(scopedExternal.filter { $0.isVisible(in: "com.google.chrome") }.map(\.tabID))
        let scopedOnline = topology.layout(items: items + scopedExternal, anchors: ["east-port": externalAnchor],
                                           minimal: false, showTail: true, activeContextBundleID: "com.google.chrome")
        let scopedOffline = single.layout(items: items + scopedExternal, anchors: ["east-port": externalAnchor],
                                          minimal: false, showTail: true, activeContextBundleID: "com.google.chrome")
        let externalColumns = scopedOnline.filter { $0.displayKey == "east-port" }
        require(Set(externalColumns.flatMap(\.tabs).map(\.item.tabID)) == scopedIDs &&
                externalColumns.allSatisfy { $0.frame.maxX <= -12 }, "context filtering preserves the external seam")
        let offlineOverflow = scopedOffline.flatMap(\.overflow)
        require(scopedOffline.flatMap(\.tabs).count == 6 && offlineOverflow.count == 4 + scopedIDs.count &&
                Set(offlineOverflow.filter { $0.displayKey == "east-port" }.map(\.tabID)) == scopedIDs,
                "unplug moves only the visible context-bound rows into fallback overflow")
        let rotatedFrame = CGRect(x: -900, y: 980, width: 900, height: 1280)
        let rotated = EdgeTabLayout.Display(key: "east-port", frame: rotatedFrame,
                                            visibleFrame: rotatedFrame, scale: 1.5)
        require(EdgeTabLayout.Topology(displays: [standard, rotated])
            .layout(items: externalItems, anchors: ["east-port": externalAnchor], minimal: false, showTail: false)
            .allSatisfy { rotatedFrame.contains($0.frame) }, "rotated/vertically arranged external kept inside safe screen")
        print("PASS negative origins, mixed scale, seam, rotated/vertical display, unplug and same-identity reconnect")

        let mirrored = EdgeTabLayout.Display(key: "mirror", frame: mainFrame, visibleFrame: dock,
                                             mirrorGroup: "main")
        let mirrorRoot = EdgeTabLayout.Display(key: "main", frame: mainFrame, visibleFrame: dock,
                                               isMain: true, scale: 2, mirrorGroup: "main")
        require(EdgeTabLayout.Topology(displays: [mirrored, mirrorRoot]).displays.count == 1,
                "mirror groups are one logical target")
        let duplicate = EdgeTabLayout.Display(key: "main", frame: externalFrame, visibleFrame: externalFrame)
        let ambiguous = EdgeTabLayout.Topology(displays: [standard, duplicate])
        require(ambiguous.displays.count == 2 && Set(ambiguous.displays.map(\.key)).count == 2 &&
                ambiguous.displays.allSatisfy { !$0.persistable },
                "ambiguous UUIDs cannot overwrite a display anchor")
        print("PASS mirrors collapse and ambiguous identities stay ephemeral")

        let row = placements[0]
        let edge = columns.first { $0.tabs.contains(row) }!.edge
        let page = single.pageFrame(near: row.frame, edge: edge, displayKey: "main", width: 340, height: 340)
        require(page?.width == 340 && page?.height == 340 && standard.safeFrame.contains(page!),
                "locked page fits the visible safe rectangle")
        require(!page!.intersects(row.frame), "page and its tab remain disjoint")
        let tinyFrame = CGRect(x: 0, y: 0, width: 270, height: 200)
        let tiny = EdgeTabLayout.Topology(displays: [
            .init(key: "tiny", frame: tinyFrame, visibleFrame: tinyFrame, isMain: true),
        ])
        require(tiny.pageFrame(near: tinyFrame, edge: .right, displayKey: "tiny", width: 280, height: 180) == nil,
                "no tight peek on an unsafe screen")
        require(tiny.layout(items: [tab(0)], anchors: [:], minimal: false, showTail: true).isEmpty,
                "no index body when corner clearance leaves less than one small rectangle")
        let narrowFrame = CGRect(x: 0, y: 0, width: 62, height: 800)
        let narrow = EdgeTabLayout.Topology(displays: [
            .init(key: "narrow", frame: narrowFrame, visibleFrame: narrowFrame, isMain: true),
        ])
        let narrowColumns = narrow.layout(items: [tab(0, edge: .left), tab(1, edge: .right)], anchors: [:],
                                          minimal: false, showTail: false)
        let narrowFrames = narrowColumns.flatMap(\.hitFrames)
        require(!narrowFrames.indices.contains { i in
            narrowFrames.dropFirst(i + 1).contains { $0.intersects(narrowFrames[i]) }
        }, "opposing rails never share a hit rectangle on a narrow synthetic display")
        let attachment = single.attachmentCandidate(pointer: CGPoint(x: 200, y: 550),
            frame: CGRect(x: 63, y: 380, width: 390, height: 340))
        require(attachment?.displayKey == "main" && attachment?.edge == .left && attachment?.persistable == true,
                "frame proximity requests attachment even with an inset titlebar pointer")
        require(stage.attachmentCandidate(pointer: CGPoint(x: 200, y: 550),
            frame: CGRect(x: 63, y: 380, width: 390, height: 340)) == nil,
                "unavailable edge will not show a ghost")
        require(single.attachmentCandidate(pointer: CGPoint(x: 600, y: 550),
            frame: CGRect(x: 550, y: 380, width: 390, height: 340)) == nil, "center drag does not propose a ghost")
        require(single.normalizedY(at: standard.safeFrame.maxY, displayKey: "main") == 0,
                "anchor direction is top to bottom")
        let ball = row.frame.insetBy(dx: -5, dy: -5)
        let movedBall = single.avoid(ball: ball, for: columns)
        require(movedBall != nil && movedBall!.size == ball.size &&
                !bodyRects.contains { $0.intersects(movedBall!) }, "independent sphere avoids tabs")
        print("PASS safe page admission, disjoint narrow rails, drop ghost, anchor direction and independent ball")

        for (presentation, rest, maximum, height): (EdgeEarPresentation, CGFloat, CGFloat, CGFloat) in [
            (.horizontalWave, 18, 196, 38),
            (.horizontalDrawer, 128, 196, 34),
            (.horizontalGlass, 120, 188, 32),
            (.verticalSpine, 30, 36, 48),
        ] {
            let perSide = single.layout(items: [tab(100, edge: .left), tab(101, edge: .right)],
                                        anchors: [:], minimal: false, showTail: false, presentation: presentation)
            require(perSide.count == 2, "each shape lays out both reflected sides")
            let left = perSide.first { $0.edge == .left }!.tabs[0].frame
            let right = perSide.first { $0.edge == .right }!.tabs[0].frame
            require(left.size == CGSize(width: rest, height: height) && right.size == left.size &&
                    left.minY == right.minY && left.minX - standard.safeFrame.minX == standard.safeFrame.maxX - right.maxX,
                    "rest window matches declared geometry and mirrors at the safe boundary")
            let packed = single.layout(items: items, anchors: [:], minimal: false,
                                       showTail: true, presentation: presentation)
            require(packed.flatMap(\.tabs).count == 6 && packed.flatMap(\.overflow).count == 4,
                    "the shape does not change the per-screen tab or overflow limits")
            let controls = packed.flatMap { [$0.overflowFrame, $0.tailFrame].compactMap { $0 } }
            require(controls.count == 2 && controls.allSatisfy { $0.width == presentation.widths(isControl: true).rest },
                    "overflow and launcher have their exact rest hit widths")
            require(!presentation.isHorizontal || presentation.widths(isControl: true).pull == 84,
                    "horizontal controls must fit the 84-point cap")

            let grownLeft = single.expandedEarFrame(from: left, edge: .left, displayKey: "main", width: maximum)
            let grownRight = single.expandedEarFrame(from: right, edge: .right, displayKey: "main", width: maximum)
            require(grownLeft.width == maximum && grownRight.width == maximum &&
                    grownLeft.minX == left.minX && grownRight.maxX == right.maxX &&
                    grownLeft.minY == left.minY && grownRight.minY == right.minY,
                    "horizontal growth mirrors and retains the outward anchor and row band")
            let leftPeek = single.pageFrame(near: grownLeft, edge: .left, displayKey: "main",
                                            width: 280, height: 225, presentation: presentation, peek: true)!
            let rightPeek = single.pageFrame(near: grownRight, edge: .right, displayKey: "main",
                                             width: 280, height: 225, presentation: presentation, peek: true)!
            require(leftPeek.minX - grownLeft.maxX == 10 && grownRight.minX - rightPeek.maxX == 10 &&
                    leftPeek.midY == rightPeek.midY && standard.safeFrame.contains(leftPeek) &&
                    standard.safeFrame.contains(rightPeek), "Peek mirrors beyond the live expanded frame")

            let compact = topology.layout(items: items + externalItems, anchors: ["east-port": externalAnchor],
                                          minimal: true, showTail: true, presentation: presentation)
            require(!compact.isEmpty && compact.flatMap(\.hitFrames).allSatisfy { $0.width == 12 && $0.height == 44 },
                    "each shape keeps exact compact windows for all ear types")
            let mixed = topology.layout(items: items + externalItems, anchors: ["east-port": externalAnchor],
                                        minimal: false, showTail: true, presentation: presentation)
            let externalExpanded = mixed.filter { $0.displayKey == "east-port" }.flatMap(\.tabs).map {
                topology.expandedEarFrame(from: $0.frame, edge: .right, displayKey: "east-port", width: maximum)
            }
            require(externalExpanded.count == 5 && externalExpanded.allSatisfy {
                external.safeFrame.contains($0) && $0.maxX <= -12
            }, "expanded windows never cross the negative-coordinate external seam")
        }
        let splitRect = CGRect(x: -340, y: 0, width: 340, height: 700)
        let split = EdgeTabLayout.Topology(displays: [.init(key: "main", frame: splitRect, visibleFrame: splitRect)])
        let splitColumns = split.layout(items: [tab(100, edge: .left), tab(101, edge: .right)], anchors: [:],
                                        minimal: false, showTail: false, presentation: .horizontalDrawer)
        let bounded = splitColumns.map {
            split.expandedEarFrame(from: $0.tabs[0].frame, edge: $0.edge, displayKey: $0.displayKey, width: 196)
        }
        require(bounded.count == 2 && bounded.allSatisfy { splitRect.contains($0) && $0.width == 155 } &&
                !bounded[0].intersects(bounded[1]), "narrow screens cap opposing expanded rows without overlapping hit windows")
        require(split.pageFrame(near: bounded[0], edge: splitColumns[0].edge, displayKey: "main",
                                width: 280, height: 225, presentation: .horizontalDrawer, peek: true) == nil,
                "an unsafe Peek is withheld before it can cover its own ear")
        print("PASS all four physical geometries, mirrored growth and Peek, compact cap, and mixed-scale safety")

        let fractionalRect = CGRect(x: -1200, y: 80, width: 1200, height: 900)
        let fractionalSafe = CGRect(x: -1174.65, y: 86.25, width: 1122.20, height: 860.80)
        let fractional = EdgeTabLayout.Topology(displays: [
            .init(key: "main", frame: fractionalRect, visibleFrame: fractionalRect, safeFrame: fractionalSafe, scale: 2),
        ], frontmostBundleID: "com.figma.desktop")
        let fractionalItems = [tab(100, edge: .left), tab(101, edge: .right)]
        let toolClearance = min(140, fractionalSafe.height * 0.22)
        for presentation in EdgeEarPresentation.allCases {
            for normalizedY in [0.0, 0.29, 1.0] {
                let anchor = DisplayAnchor(libraryID: library, displayKey: "main", normalizedY: normalizedY)
                let columns = fractional.layout(items: fractionalItems, anchors: ["main": anchor], minimal: false,
                                                showTail: false, presentation: presentation)
                require(columns.count == 2, "fractional safe frame still admits a rail on each side")
                let preferredTop = (fractionalSafe.maxY - fractionalSafe.height * normalizedY).rounded()
                for column in columns {
                    let frame = column.tabs[0].frame
                    let expectedTop = min(max(preferredTop, ceil(fractionalSafe.minY + toolClearance + frame.height)),
                                          floor(fractionalSafe.maxY - toolClearance))
                    let expectedOutwardX = column.edge == .left
                        ? ceil(fractionalSafe.minX + EdgeTabLayout.edgeClearance)
                        : floor(fractionalSafe.maxX - EdgeTabLayout.edgeClearance)
                    require(frame.origin.x == frame.origin.x.rounded() && frame.origin.y == frame.origin.y.rounded() &&
                            frame.maxY == expectedTop, "rest coordinates land exactly on whole AppKit points")
                    require((column.edge == .left ? frame.minX : frame.maxX) == expectedOutwardX &&
                            frame.width == presentation.restWidth && fractionalSafe.contains(frame) &&
                            frame.minY >= fractionalSafe.minY + toolClearance &&
                            frame.maxY <= fractionalSafe.maxY - toolClearance,
                            "integer rounding moves inward and preserves the protected screen regions")
                }
            }
        }
        print("PASS whole-point left/right origins and exact rest widths within fractional Figma-safe bounds at 3 anchors")

        let shortFrame = CGRect(x: 0, y: 0, width: 700, height: 300)
        let shortSafe = CGRect(x: 0, y: 0.2, width: 700, height: 242.2)
        let fractionalShort = EdgeTabLayout.Topology(displays: [
            .init(key: "main", frame: shortFrame, visibleFrame: shortFrame, safeFrame: shortSafe),
        ])
        let alternate = fractionalShort.layout(items: [tab(100, edge: .left), tab(101, edge: .left)], anchors: [:],
                                               minimal: false, showTail: false, presentation: .horizontalWave)
        require(alternate.count == 2 && alternate.allSatisfy { $0.tabs.count == 1 },
                "fractional band admission falls back to the other side before whole-point rounding can drop both ears")
        print("PASS integral fit sends a second row to the opposite edge in a fractionally tight band")

        if CommandLine.arguments.contains("--native") {
            let native = EdgeTabLayout.Displays.current(frontmostBundleID: nil, stageManagerEnabled: false)
            print("NSScreen read-only geometry: \(native.displays.count) logical display(s)")
            for screen in native.displays {
                print("frame=\(screen.frame) visible=\(screen.visibleFrame) safe=\(screen.safeFrame) scale=\(screen.scale) main=\(screen.isMain)")
            }
        }
    }
}
