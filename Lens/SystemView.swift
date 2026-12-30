import AppKit

@MainActor
final class SystemView: NSView {
    private let heading = label("System", size: 17, weight: .semibold)
    private let back = NSButton()
    private let monitor = NSButton()
    private let scroll = NSScrollView()
    private let content = SystemCanvas()
    private var page: SystemPage = .overview
    private var offset: CGFloat = 0
    private var sampling: Task<Void, Never>?
    private var sleeping = false
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back to System")
        back.toolTip = "Back to System"
        back.setAccessibilityLabel("Back to System")
        back.target = self
        back.action = #selector(goBack)
        back.isBordered = false
        back.imagePosition = .imageOnly
        back.contentTintColor = .white
        monitor.attributedTitle = NSAttributedString(string: "Activity Monitor ", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: secondary
        ])
        monitor.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        monitor.imagePosition = .imageTrailing
        monitor.contentTintColor = secondary
        monitor.isBordered = false
        monitor.target = self
        monitor.action = #selector(openMonitor)
        monitor.toolTip = "Open Activity Monitor"
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = content
        content.open = { [weak self] page in
            guard let self else { return }
            self.offset = self.scroll.contentView.bounds.minY
            self.navigate(page)
        }
        for item in [back, heading, monitor, scroll] { addSubview(item) }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(screenOff), name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(screenOn), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { sampling?.cancel() }

    override func layout() {
        super.layout()
        let width = bounds.width
        back.frame = CGRect(x: 0, y: 3, width: 32, height: 32)
        heading.frame = CGRect(x: page == .overview ? 9 : 34, y: 8, width: max(0, width - 185), height: 23)
        monitor.frame = CGRect(x: width - 131, y: 5, width: 126, height: 28)
        scroll.frame = CGRect(x: 0, y: 38, width: width, height: max(0, bounds.height - 38))
        content.resize(width: scroll.contentSize.width)
    }

    func show() {
        if !isHidden {
            if sampling == nil { refresh() }
            return
        }
        isHidden = false
        offset = 0
        navigate(.overview)
    }

    func hide() {
        guard !isHidden else { return }
        pause()
        isHidden = true
        content.clear()
    }

    func pause() {
        sampling?.cancel()
        sampling = nil
    }

    @objc private func screenOff() {
        sleeping = true
        pause()
    }

    @objc private func screenOn() {
        sleeping = false
        if !isHidden { refresh() }
    }

    @objc private func goBack() { navigate(.overview) }

    @objc private func openMonitor() {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor")
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func navigate(_ next: SystemPage) {
        page = next
        heading.stringValue = next.rawValue
        back.isHidden = next == .overview
        needsLayout = true
        layoutSubtreeIfNeeded()
        content.clear()
        content.update(SystemReading().content(next))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: next == .overview ? max(0, offset) : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        refresh()
    }

    private func refresh() {
        pause()
        guard !sleeping else { return }
        let sampler = SystemSampler()
        sampling = Task { [weak self, page] in
            while !Task.isCancelled {
                let reading = await sampler.sample(page, keeping: self?.content.expanded ?? [])
                guard !Task.isCancelled, self != nil else { return }
                self?.content.update(reading.content(page))
                let prime = reading.initial && (page == .overview || page == .cpu)
                do { try await Task.sleep(for: prime ? .milliseconds(250) : .seconds(1)) }
                catch { return }
            }
        }
    }
}

private let secondary = NSColor(white: 0.67, alpha: 1)
private let surface = NSColor(white: 0.095, alpha: 1)

@MainActor
private final class SystemCanvas: NSView {
    var open: ((SystemPage) -> Void)?
    private var blocks: [SystemBlock] = []
    private weak var applications: ApplicationList?
    var expanded: Set<ApplicationLoad.ID> { applications?.expanded ?? [] }
    override var isFlipped: Bool { true }

    func clear() {
        applications = nil
        blocks = []
        subviews.forEach { $0.removeFromSuperview() }
    }

    func update(_ new: [SystemBlock]) {
        // Page structure is stable between readings. Keep controls and scrolling
        // intact while numbers change, even with the pointer over a card.
        let create = blocks.isEmpty
        blocks = new
        var index = 0
        for block in new {
            switch block {
            case let .pair(left, right):
                for card in [left, right] {
                    if create {
                        let button = SystemTile(frame: .zero)
                        button.target = self
                        button.action = #selector(selectTile)
                        addSubview(button)
                    }
                    (subviews[index] as? SystemTile)?.display(card)
                    index += 1
                }
            case let .group(title, rows):
                if create { addSubview(SystemGroup(frame: .zero)) }
                (subviews[index] as? SystemGroup)?.display(title, rows)
                index += 1
            case let .applications(groups, cpu, initial):
                if create {
                    let list = ApplicationList(frame: .zero)
                    list.onResize = { [weak self] in
                        guard let self else { return }
                        self.resize(width: self.frame.width)
                    }
                    applications = list
                    addSubview(list)
                }
                applications?.display(groups, cpu: cpu, initial: initial)
                index += 1
            }
        }
        resize(width: frame.width)
    }

    func resize(width: CGFloat) {
        var y: CGFloat = 0
        var index = 0
        let half = max(0, floor((width - 28) / 2))
        for block in blocks {
            switch block {
            case .pair:
                for column in 0...1 {
                    let x = 10 + CGFloat(column) * (half + 8)
                    subviews[index].frame = CGRect(x: x, y: y, width: half, height: 80)
                    index += 1
                }
                y += 88
            case let .group(title, rows):
                let height = CGFloat(rows.count) * SystemBlock.rowHeight(title) + 12 + (title.isEmpty ? 0 : 26)
                subviews[index].frame = CGRect(x: 10, y: y, width: max(0, width - 20), height: height)
                y += height + 8
                index += 1
            case .applications:
                let height = applications?.listHeight ?? 0
                applications?.frame = CGRect(x: 10, y: y, width: max(0, width - 20), height: height)
                y += height + 8
                index += 1
            }
        }
        let size = NSSize(width: width, height: max(0, y - 6))
        if frame.size != size { setFrameSize(size) }
    }

    @objc private func selectTile(_ sender: SystemTile) {
        if let page = sender.card?.page { open?(page) }
    }
}

@MainActor
func drawText(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat,
                      size: CGFloat, color: NSColor = .white, weight: NSFont.Weight = .medium,
                      right: Bool = false) {
    let style = NSMutableParagraphStyle()
    style.alignment = right ? .right : .left
    style.lineBreakMode = .byTruncatingTail
    let font = right ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                     : NSFont.systemFont(ofSize: size, weight: weight)
    let height = ceil(font.ascender - font.descender + font.leading) + 1
    let rect = CGRect(x: x, y: round(y - height / 2), width: max(0, width), height: height)
    (text as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
}

@MainActor
private func meter(_ rect: CGRect, fill: Double, color: NSColor) {
    let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
    NSColor(white: 0.205, alpha: 1).setFill()
    path.fill()
    var bar = rect
    bar.size.width *= min(1, max(0, fill))
    color.setFill()
    NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
}

@MainActor
private final class SystemTile: NSButton {
    private(set) var card: SystemCard?
    private var hovered = false
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    func display(_ value: SystemCard) {
        guard value != card else { return }
        if card == nil {
            isEnabled = value.page != nil
            setAccessibilityRole(isEnabled ? .button : .staticText)
            toolTip = value.page.map { "Show \($0.rawValue) details" }
        }
        card = value
        setAccessibilityLabel("\(value.title), \(value.value), \(value.caption)")
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let card else { return }
        let background = isHighlighted ? 0.21 : 0.15
        (isEnabled && hovered ? NSColor(white: background, alpha: 1) : surface).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        let w = bounds.width - 26
        if let icon = card.icon {
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
                .applying(.init(paletteColors: [card.accent]))
            let symbol = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            symbol?.draw(in: NSRect(x: 13, y: 11, width: 14, height: 14), from: .zero,
                         operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            drawText(card.title, x: 33, y: 18, width: w - 20, size: 13, color: secondary)
            // Optically center the larger value between the title and the smaller caption.
            drawText(card.value, x: 13, y: bounds.midY + 1, width: w, size: 16, weight: .semibold)
        } else {
            let nameWidth: CGFloat = card.title == "Memory" ? 53 : 49
            drawText(card.title, x: 13, y: 19, width: nameWidth, size: 13, color: secondary)
            drawText(card.value, x: 13 + nameWidth, y: 19, width: w - nameWidth,
                     size: w < 165 ? 14 : 15, weight: .semibold, right: true)
            meter(CGRect(x: 13, y: 39, width: w, height: 5), fill: card.fill ?? 0, color: card.accent)
        }
        drawText(card.caption, x: 13, y: 62, width: w, size: 11, color: secondary)
    }
}

@MainActor
private final class SystemGroup: NSView {
    private var title = ""
    private var rows: [SystemRow] = []
    override var isFlipped: Bool { true }

    func display(_ title: String, _ rows: [SystemRow]) {
        guard title != self.title || rows != self.rows else { return }
        self.title = title
        self.rows = rows
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(([title] + rows.map { $0.label + " " + $0.value }).joined(separator: ", "))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        surface.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        let w = bounds.width - 28
        if !title.isEmpty {
            drawText(title, x: 14, y: 21, width: w, size: 13, color: secondary, weight: .semibold)
        }
        let line = SystemBlock.rowHeight(title)
        for (i, row) in rows.enumerated() {
            let y = (CGFloat(i) + 0.5) * line + (title.isEmpty ? 6 : 32)
            let right: CGFloat = row.percent == nil ? (title.isEmpty ? 146 : 98) : 56
            let labelWidth = row.percent == nil ? w - right - 4 : 140
            drawText(row.label, x: 14, y: y, width: labelWidth, size: 13)
            if let percent = row.percent {
                meter(CGRect(x: 162, y: y - 2, width: max(0, w - 210), height: 5),
                      fill: percent / 100, color: row.color ?? .systemBlue)
            }
            drawText(row.value, x: 14 + w - right, y: y, width: right, size: 14,
                     color: row.percent == nil ? (row.color ?? .white) : .white, weight: .semibold, right: true)
            if i > 0 {
                NSColor(white: 1, alpha: 0.075).setFill()
                NSRect(x: 14, y: y - line / 2, width: w, height: 1).fill()
            }
        }
    }
}
