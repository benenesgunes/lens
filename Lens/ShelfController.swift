import AppKit

private final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func cancelOperation(_ sender: Any?) {
        (contentView as? ShelfView)?.controller?.collapse()
    }
}

@MainActor
final class ShelfController {
    enum State { case compact, shelf, drop }

    private let panel = NotchPanel(contentRect: .zero,
                                   styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
    private let view = ShelfView(frame: .zero)
    private var layout: NotchLayout?
    private var state: State = .compact
    private var shelf = FileShelf()
    private var monitor: Any?
    private var lastDragChange: Int?
    private var pendingHover: DispatchWorkItem?
    private var pendingDismissal: DispatchWorkItem?
    private var pendingResize: DispatchWorkItem?

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = view
        view.controller = self

        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            self?.handleExternalEvent(event)
        }
    }

    func updateScreen() {
        pendingHover?.cancel()
        pendingResize?.cancel()
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? screens.first else {
            layout = nil
            view.pauseSystem()
            panel.orderOut(nil)
            return
        }
        layout = NotchLayout(screen: screen.frame, inset: screen.safeAreaInsets.top,
                             left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
        render()
    }

    // The compact panel only covers the notch. Use drag events to expand its
    // actual hit area without placing a transparent window over other apps.
    private func handleExternalEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            if state != .compact { collapse() }
            lastDragChange = NSPasteboard(name: .drag).changeCount
        case .leftMouseDragged:
            guard let layout else { return }
            let pointer = NSEvent.mouseLocation
            if state == .drop && !layout.expanded.contains(pointer) {
                collapse()
                return
            }
            guard state == .compact, layout.approach.contains(pointer) else { return }
            let board = NSPasteboard(name: .drag)
            guard board.changeCount != lastDragChange else { return }
            lastDragChange = board.changeCount
            if board.availableType(from: [.fileURL]) != nil { beginDrop() }
        case .leftMouseUp:
            if state == .drop { endDrop() }
        default:
            break
        }
    }

    func pointerEntered() {
        guard state == .compact, NSEvent.pressedMouseButtons == 0 else { return }
        pendingHover?.cancel()
        let hover = DispatchWorkItem { [weak self] in
            guard let self, self.state == .compact, let layout = self.layout,
                  NSEvent.pressedMouseButtons == 0,
                  NSMouseInRect(NSEvent.mouseLocation, layout.compact, false) else { return }
            self.openShelf()
        }
        pendingHover = hover
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200), execute: hover)
    }

    func pointerExited() {
        pendingHover?.cancel()
        guard state == .shelf, !view.trackingMenu, !panel.frame.contains(NSEvent.mouseLocation) else { return }
        collapse()
    }

    func beginDrop() {
        pendingHover?.cancel()
        pendingDismissal?.cancel()
        guard state != .drop else { return }
        let expanding = state == .compact
        state = .drop
        render(expanding: expanding)
    }

    func endDrop() {
        guard state == .drop else { return }
        pendingDismissal?.cancel()
        // Allow AppKit to finish a drop or re-enter during a window resize.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .drop else { return }
            if self.panel.frame.contains(NSEvent.mouseLocation) {
                self.openShelf()
            } else {
                self.collapse()
            }
        }
        pendingDismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    func accept(_ urls: [URL]) {
        shelf.add(urls)
        openShelf()
    }

    func openShelf() {
        pendingHover?.cancel()
        let expanding = state == .compact
        state = .shelf
        render(expanding: expanding)
    }

    func collapse() {
        guard state != .compact, let layout else { return }
        lastDragChange = nil
        state = .compact
        if panel.isKeyWindow {
            panel.makeFirstResponder(nil)
            panel.resignKey()
        }
        // Keep the expanded drawing surface until the closing animation ends.
        // Re-entering the shelf cancels this resize and reverses the animation.
        let resize = DispatchWorkItem { [weak self] in
            self?.render()
        }
        pendingResize = resize
        view.animateCollapse(layout) { resize.perform() }
    }

    func remove(_ file: URL) {
        shelf.remove(file)
        render()
    }

    func clear() {
        shelf.clear()
        collapse()
    }

    private func render(expanding: Bool = false) {
        guard let layout else { return }
        pendingResize?.cancel()
        pendingResize = nil
        let frame = state == .compact ? layout.compact : layout.expanded
        panel.setFrame(frame, display: false)
        view.show(state, layout: layout, files: shelf.files, expanding: expanding)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}
