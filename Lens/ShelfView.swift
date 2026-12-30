import AppKit

@MainActor
final class ShelfView: NSView {
    weak var controller: ShelfController?
    private let outline = CAShapeLayer()
    private let tray = NSImageView()
    private let count = label("", size: 12, weight: .semibold)
    private let tabs = ShelfTabs()
    private let body = NSView()
    private let clipboard = ClipboardView(history: ClipboardHistory())
    private let message = label("", size: 15, weight: .medium)
    private let symbol = NSImageView()
    private let dropBorder = CAShapeLayer()
    private let list = FileList()
    private let usage = CodexUsageView(frame: .zero)
    private let system = SystemView(frame: .zero)
    private let awake = KeepAwakeView(frame: .zero)
    private var fileCount = 0
    private lazy var more = iconButton("ellipsis", "Lens menu", #selector(showMenu))
    private(set) var trackingMenu = false

    override var isFlipped: Bool { true }
    private var compact = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.mask = outline
        for item in [tray, count, tabs, more, body] { addSubview(item) }
        body.wantsLayer = true
        dropBorder.lineDashPattern = [6, 5]
        dropBorder.lineWidth = 1.5
        dropBorder.strokeColor = NSColor.systemBlue.cgColor
        dropBorder.fillColor = NSColor.systemBlue.withAlphaComponent(0.14).cgColor
        body.layer?.addSublayer(dropBorder)
        tabs.onChange = { [weak self] in self?.controller?.openShelf() }
        for item in [list.scrollView, symbol, message, clipboard, usage, system, awake] { body.addSubview(item) }
        awake.onActivityChange = { [weak self] active in
            self?.tabs.setAwake(active)
            self?.updateTray()
        }
        clipboard.onCopy = { [weak self] in self?.controller?.collapse() }
        message.alignment = .center
        count.alignment = .center
        list.onRemove = { [weak self] file in self?.controller?.remove(file) }
        list.onDragEnded = { [weak self] in self?.controller?.pointerExited() }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateTray() {
        let hasFiles = fileCount > 0
        let symbol = awake.active ? "cup.and.saucer.fill" : (hasFiles ? "tray.full.fill" : "tray")
        tray.image = NSImage(systemSymbolName: symbol,
                             accessibilityDescription: awake.active ? "Keep Awake is active" : "File Shelf")
        tray.contentTintColor = awake.active ? .systemOrange : (hasFiles ? .systemBlue : .lightGray)
        if let seconds = awake.displaySleepSeconds {
            count.stringValue = "\(seconds)s"
            count.textColor = .systemOrange
        } else {
            count.stringValue = hasFiles ? (fileCount > 99 ? "99+" : String(fileCount)) : "⌄"
            count.textColor = .labelColor
        }
    }

    func show(_ state: ShelfController.State, layout: NotchLayout, files: [URL], expanding: Bool) {
        compact = state == .compact
        let dropping = state == .drop
        let width = bounds.width
        let bar = compact ? layout.barHeight : layout.headerHeight
        let center = bar / 2
        updateOutline(layout, expanding: expanding)
        tray.isHidden = !compact
        tray.frame = CGRect(x: 11, y: center - 10, width: 20, height: 20)
        fileCount = files.count
        updateTray()
        count.frame = CGRect(x: width - 39, y: center - 8, width: 32, height: 16)
        count.isHidden = !compact
        if !compact { tabs.position(in: width, centerY: center) }
        tabs.isHidden = compact || dropping
        more.frame = CGRect(x: width - 44, y: center - 16, width: 32, height: 32)
        more.isHidden = compact || dropping
        body.isHidden = compact
        if compact || dropping {
            tabs.reset()
        }
        if tabs.selection != .clipboard { clipboard.hide() }
        if tabs.selection != .usage { usage.hide() }
        if tabs.selection != .system { system.hide() }
        if tabs.selection != .awake { awake.hide() }
        let showingFiles = state == .shelf && tabs.selection == .files
        list.display(showingFiles ? files : [])
        guard !compact else { return }

        body.frame = CGRect(x: 12, y: bar, width: width - 24, height: bounds.height - bar - 12)
        let area = body.bounds
        clipboard.frame = area
        usage.frame = area
        system.frame = area
        awake.frame = area
        if tabs.selection == .clipboard && clipboard.isHidden { clipboard.show() }
        if tabs.selection == .usage && usage.isHidden { usage.show() }
        if tabs.selection == .system { system.show() }
        if tabs.selection == .awake && awake.isHidden { awake.show() }
        list.scrollView.frame = area
        list.scrollView.isHidden = !showingFiles || files.isEmpty
        symbol.isHidden = !dropping && (!showingFiles || !files.isEmpty)
        message.isHidden = symbol.isHidden
        symbol.image = NSImage(systemSymbolName: "tray.and.arrow.down",
                               accessibilityDescription: nil)
        symbol.imageScaling = .scaleProportionallyUpOrDown
        symbol.contentTintColor = dropping ? .systemBlue : .secondaryLabelColor
        let centerY = area.midY
        symbol.frame = CGRect(x: area.midX - 20, y: centerY, width: 40, height: 40)
        message.frame = CGRect(x: 0, y: centerY - 36, width: area.width, height: 22)
        message.stringValue = dropping ? "Drop to add to shelf" : "Drag files here to hold them"
        dropBorder.isHidden = !dropping
        dropBorder.path = CGPath(roundedRect: area.insetBy(dx: 2, dy: 2),
                                 cornerWidth: 16, cornerHeight: 16, transform: nil)
    }

    private func shape(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: rect.origin)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.maxY),
                          control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - radius),
                          control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }

    private func compactShape(_ layout: NotchLayout) -> CGPath {
        let rect = CGRect(x: (bounds.width - layout.compact.width) / 2, y: 0,
                          width: layout.compact.width, height: layout.compact.height)
        return shape(rect, radius: 13)
    }

    private func updateOutline(_ layout: NotchLayout, expanding: Bool) {
        let current = outline.animation(forKey: "resize") == nil ? nil : outline.presentation()?.path
        outline.removeAnimation(forKey: "resize")
        body.layer?.removeAnimation(forKey: "fade")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.frame = bounds
        outline.path = shape(bounds, radius: compact ? 13 : 24)
        CATransaction.commit()
        guard expanding, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        animateOutline(from: current ?? compactShape(layout), opening: true)
    }

    func pauseSystem() { system.pause() }

    func animateCollapse(_ layout: NotchLayout, completion: @escaping () -> Void) {
        pauseSystem()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion()
            return
        }
        let current = outline.presentation()?.path ?? shape(bounds, radius: 24)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(completion)
        outline.path = compactShape(layout)
        animateOutline(from: current, opening: false)
        CATransaction.commit()
    }

    private func animateOutline(from start: CGPath, opening: Bool) {
        let resize = CABasicAnimation(keyPath: "path")
        resize.fromValue = start
        resize.toValue = outline.path
        resize.duration = 0.22
        resize.timingFunction = CAMediaTimingFunction(name: opening ? .easeOut : .easeInEaseOut)
        outline.add(resize, forKey: "resize")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opening ? 0 : body.layer?.presentation()?.opacity ?? 1
        fade.toValue = opening ? 1 : 0
        fade.duration = resize.duration
        body.layer?.add(fade, forKey: "fade")
    }

    override func mouseEntered(with event: NSEvent) { controller?.pointerEntered() }
    override func mouseExited(with event: NSEvent) { controller?.pointerExited() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if compact { controller?.openShelf() }
    }
    override func rightMouseDown(with event: NSEvent) {
        trackingMenu = true
        NSMenu.popUpContextMenu(menuForShelf(), with: event, for: self)
        trackingMenu = false
        controller?.pointerExited()
    }

    private func menuForShelf() -> NSMenu {
        let menu = NSMenu()
        if awake.active {
            menu.addItem(withTitle: "Stop Keep Awake", action: #selector(KeepAwakeView.stopSession),
                         keyEquivalent: "").target = awake
        }
        if !compact {
            if !list.scrollView.isHidden {
                menu.addItem(withTitle: "Clear File Shelf", action: #selector(clearShelf), keyEquivalent: "").target = self
            }
            if tabs.selection == .clipboard { clipboard.addClearActions(to: menu) }
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            menu.addItem(withTitle: "Close Shelf", action: #selector(closeShelf), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Quit Lens", action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q").target = NSApp
        return menu
    }

    @objc private func showMenu() {
        trackingMenu = true
        menuForShelf().popUp(positioning: nil, at: NSPoint(x: more.frame.minX, y: more.frame.maxY), in: self)
        trackingMenu = false
        controller?.pointerExited()
    }
    @objc private func clearShelf() { controller?.clear() }
    @objc private func closeShelf() { controller?.collapse() }

    private func iconButton(_ name: String, _ description: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description)!
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.toolTip = description
        button.contentTintColor = .lightGray
        return button
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource == nil, sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.availableType(from: [.fileURL]) != nil else { return [] }
        controller?.beginDrop()
        return .copy
    }

    override func wantsPeriodicDraggingUpdates() -> Bool { false }
    override func draggingExited(_ sender: NSDraggingInfo?) { controller?.endDrop() }
    override func draggingEnded(_ sender: NSDraggingInfo) { controller?.endDrop() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        guard sender.draggingSource == nil,
              let urls = board.readObjects(forClasses: [NSURL.self],
                                           options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        controller?.accept(urls)
        return true
    }
}

@MainActor
func label(_ text: String, size: CGFloat, weight: NSFont.Weight) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.lineBreakMode = .byTruncatingMiddle
    return field
}
