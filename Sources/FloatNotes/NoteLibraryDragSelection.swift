import AppKit
import SwiftUI

/// Only the checkbox gutter captures mouse events. The row's native button and
/// scroll view keep their usual behavior everywhere else.
struct LibrarySelectionDragContext: Equatable {
    let ids: [String]
    let revision: Int
    let query: String
    let sort: String
    let directory: URL
}

final class NoteLibraryDragController: ObservableObject {
    private final class WeakView {
        weak var value: NSView?
        init(_ value: NSView) { self.value = value }
    }
    private var handles: [String: WeakView] = [:]
    private weak var window: NSWindow?
    private weak var scrollView: NSScrollView?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var activeContext: LibrarySelectionDragContext?
    private var pointer = NSPoint.zero
    private var downPointer = NSPoint.zero
    private var hasDragged = false
    private var context: (() -> LibrarySelectionDragContext)?
    private var read: (() -> NoteLibrarySelection)?
    private var write: ((NoteLibrarySelection) -> Void)?
    private var allowed: (() -> Bool)?

    var isTracking: Bool { activeContext != nil }

    func configure(context: @escaping () -> LibrarySelectionDragContext,
                   read: @escaping () -> NoteLibrarySelection,
                   write: @escaping (NoteLibrarySelection) -> Void,
                   allowed: @escaping () -> Bool) {
        self.context = context
        self.read = read
        self.write = write
        self.allowed = allowed
        if isTracking && !valid {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isTracking && !self.valid else { return }
                self.finish()
            }
        }
    }

    func register(_ view: NSView, id: String) {
        // Lazy rows can release or reuse native views while scrolling.
        handles = handles.filter { $0.value.value != nil && ($0.key == id || $0.value.value !== view) }
        handles[id] = WeakView(view)
    }

    func attach(to next: NSWindow?) {
        guard window !== next else { return }
        finish()
        if let monitor { NSEvent.removeMonitor(monitor) }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        monitor = nil
        window = next
        guard let next else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: next, queue: .main) { [weak self] _ in self?.finish() })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.finish() })
    }

    private var valid: Bool {
        guard let activeContext, activeContext == context?(), allowed?() == true,
              read?().isSelecting == true, read?().isDragging == true else { return false }
        return true
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        if isTracking {
            guard valid, event.window === window else { finish(); return event }
            if event.type == .leftMouseDragged || event.type == .leftMouseUp {
                pointer = event.locationInWindow
                if event.type == .leftMouseDragged && hypot(pointer.x - downPointer.x, pointer.y - downPointer.y) >= 3 {
                    hasDragged = true
                }
                if hasDragged { updateRange() }
                if event.type == .leftMouseUp { finish() }
                return nil
            }
            if event.type == .keyDown || event.type == .scrollWheel || event.type == .leftMouseDown { finish() }
        }
        guard event.type == .leftMouseDown, event.window === window,
              allowed?() == true, var selection = read?(), selection.isSelecting,
              let context = context?() else { return event }
        let hit = handles.first { id, handle in
            guard context.ids.contains(id), let view = handle.value, view.window === window,
                  let scroll = view.enclosingScrollView else { return false }
            return view.convert(view.bounds, to: nil).contains(event.locationInWindow)
                && scroll.contentView.convert(scroll.contentView.bounds, to: nil).contains(event.locationInWindow)
        }
        guard let (id, handle) = hit, let view = handle.value,
              let scroll = view.enclosingScrollView else { return event }
        window?.makeFirstResponder(nil)
        activeContext = context
        scrollView = scroll
        pointer = event.locationInWindow
        downPointer = pointer
        hasDragged = false
        selection.beginDrag(at: id, orderedIDs: context.ids)
        write?(selection)
        let tick = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.autoscroll() }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
        return nil
    }

    private func updateRange() {
        guard valid, let scroll = scrollView, let window,
              let context = activeContext, var selection = read?() else { finish(); return }
        let viewport = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
        let y = min(max(pointer.y, viewport.minY + 1), viewport.maxY - 1)
        let visible = context.ids.compactMap { id -> (String, NSRect)? in
            guard let view = handles[id]?.value, view.window === window else { return nil }
            let frame = view.convert(view.bounds, to: nil)
            return frame.intersects(viewport) ? (id, frame) : nil
        }
        guard let nearest = visible.min(by: { abs($0.1.midY - y) < abs($1.1.midY - y) }) else { return }
        selection.updateDrag(through: nearest.0)
        write?(selection)
    }

    private func autoscroll() {
        guard valid, let scroll = scrollView, let document = scroll.documentView else { finish(); return }
        guard hasDragged else { return }
        let clip = scroll.contentView
        let viewport = clip.convert(clip.bounds, to: nil)
        let edge: CGFloat = 32
        let direction: CGFloat
        let distance: CGFloat
        if pointer.y > viewport.maxY - edge {
            direction = -1
            distance = pointer.y - (viewport.maxY - edge)
        } else if pointer.y < viewport.minY + edge {
            direction = 1
            distance = viewport.minY + edge - pointer.y
        } else { return }
        var origin = clip.bounds.origin
        let speed = min(18, 3 + distance * 0.45)
        origin.y += direction * speed * (document.isFlipped ? 1 : -1)
        origin.y = min(max(origin.y, document.bounds.minY), max(document.bounds.minY, document.bounds.maxY - clip.bounds.height))
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        scroll.layoutSubtreeIfNeeded()
        updateRange()
    }

    func finish() {
        timer?.invalidate()
        timer = nil
        guard isTracking else { return }
        activeContext = nil
        hasDragged = false
        scrollView = nil
        if var selection = read?(), selection.isDragging {
            selection.finishDrag()
            write?(selection)
        }
    }

    deinit {
        timer?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

struct LibrarySelectionDragHost: NSViewRepresentable {
    let controller: NoteLibraryDragController
    let context: () -> LibrarySelectionDragContext
    let read: () -> NoteLibrarySelection
    let write: (NoteLibrarySelection) -> Void
    let allowed: () -> Bool

    final class Host: NSView {
        var controller: NoteLibraryDragController?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { controller?.attach(to: window) }
    }
    func makeNSView(context: Context) -> Host { let view = Host(); view.controller = controller; return view }
    func updateNSView(_ view: Host, context: Context) {
        controller.configure(context: self.context, read: read, write: write, allowed: allowed)
        controller.attach(to: view.window)
    }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.controller?.attach(to: nil) }
}

struct LibrarySelectionDragHandle: NSViewRepresentable {
    let controller: NoteLibraryDragController
    let id: String
    final class Handle: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { controller.register(view, id: id) }
}
