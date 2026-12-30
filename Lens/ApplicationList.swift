import AppKit

@MainActor
final class ApplicationList: NSView {
    var onResize: (() -> Void)?
    private(set) var expanded = Set<ApplicationLoad.ID>()
    private var ranked: [ApplicationLoad] = []
    private var visible: [ApplicationLoad] = []
    private var buttons: [ApplicationButton] = []
    private var cpu = false
    private var initial = true
    private let icons = NSCache<NSString, NSImage>()
    private let muted = NSColor(white: 0.66, alpha: 1)
    private let header: CGFloat = 32
    private let line: CGFloat = 26
    private let detailLine: CGFloat = 23
    private(set) var listHeight: CGFloat = 168
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        icons.countLimit = 24
    }

    required init?(coder: NSCoder) { fatalError() }

    func display(_ groups: [ApplicationLoad], cpu: Bool, initial: Bool) {
        self.cpu = cpu
        self.initial = initial
        ranked = groups
        expanded.formIntersection(groups.filter { $0.members.count > 1 }.map(\.id))
        rebuild()
    }

    private func rebuild() {
        // Keep expanded groups under the pointer while other apps change rank.
        let fixed = visible.enumerated().filter { expanded.contains($0.element.id) }
        var next = Array(ranked.filter { !expanded.contains($0.id) }.prefix(5 - fixed.count))
        for (position, old) in fixed {
            guard var updated = ranked.first(where: { $0.id == old.id }) else { continue }
            let order = Dictionary(uniqueKeysWithValues: old.members.enumerated().map { ($0.element.pid, $0.offset) })
            updated.members.sort { order[$0.pid, default: .max] < order[$1.pid, default: .max] }
            next.insert(updated, at: min(position, next.count))
        }
        visible = next
        var index = 0
        var y = header
        func row(_ height: CGFloat) -> ApplicationButton {
            if buttons.count == index {
                let button = ApplicationButton(frame: .zero)
                button.target = self
                button.action = #selector(toggle)
                buttons.append(button)
                addSubview(button)
            }
            let button = buttons[index]
            button.frame = CGRect(x: 6, y: y, width: max(0, bounds.width - 12), height: height)
            index += 1
            y += height
            return button
        }
        for group in visible {
            let open = expanded.contains(group.id)
            let count = group.members.count
            let summary = group.members.prefix(6).map(\.tooltip).joined(separator: "\n")
            let tooltip = summary + (count > 6 ? "\n+ \(count - 6) more processes" : "")
            row(line).configure(id: group.id, name: group.name, value: format(group.value),
                                icon: icon(group), count: count, open: open, tooltip: tooltip)
            if open {
                for child in group.members {
                    row(detailLine).configure(id: nil, name: child.role, value: format(child.value),
                                              pid: child.pid, tooltip: child.tooltip)
                }
            }
        }
        while buttons.count > index { buttons.removeLast().removeFromSuperview() }
        listHeight = max(168, y + 6)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        for button in buttons { button.frame.size.width = max(0, bounds.width - 12) }
    }

    @objc private func toggle(_ sender: ApplicationButton) {
        guard let id = sender.groupID, sender.count > 1 else { return }
        let opening = expanded.insert(id).inserted
        if !opening { expanded.remove(id) }
        let y = sender.frame.minY
        rebuild()
        onResize?()
        if opening {
            let height = min(visibleRect.height, line + CGFloat(sender.count) * detailLine)
            scrollToVisible(CGRect(x: 0, y: y, width: bounds.width, height: height))
        }
    }

    private func format(_ value: Double) -> String {
        if cpu { return String(format: "%.1f%%", value) }
        if value > 0 && value < 1_048_576 { return "<1 MB" }
        if value < 1_073_741_824 { return String(format: "%.0f MB", value / 1_048_576) }
        return String(format: "%.1f GB", value / 1_073_741_824)
    }

    private func icon(_ group: ApplicationLoad) -> NSImage? {
        switch group.id {
        case .app(let path):
            if let cached = icons.object(forKey: path as NSString) { return cached }
            let image = appIcon(path)
            icons.setObject(image, forKey: path as NSString)
            return image
        case .service:
            let symbol: String
            switch group.name {
            case "Virtual Machine": symbol = "desktopcomputer"
            case "Window Server": symbol = "macwindow.on.rectangle"
            case "iCloud", "iCloud Drive": symbol = "icloud"
            case "File Provider": symbol = "folder"
            case "Open & Save Dialogs": symbol = "macwindow"
            case "Background Transfers": symbol = "arrow.up.arrow.down"
            case "Spotlight Index", "Spotlight Worker": symbol = "magnifyingglass"
            case "Notification Center": symbol = "bell"
            default: symbol = group.name.hasPrefix("WebKit") ? "globe" : "gearshape.fill"
            }
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
                .applying(.init(paletteColors: [.lightGray]))
            return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        }
    }

    private func appIcon(_ path: String) -> NSImage {
        // The workspace can return an empty placeholder for a helper's owner.
        // Prefer its declared resource and retain just a small Retina thumbnail.
        var source: NSImage?
        if let bundle = Bundle(path: path) {
            if let file = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
               let url = bundle.url(forResource: (file as NSString).deletingPathExtension, withExtension: "icns") {
                source = NSImage(contentsOf: url)
            }
            if source == nil, let name = bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String {
                source = bundle.image(forResource: name)
            }
        }
        let image = source ?? NSWorkspace.shared.icon(forFile: path)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return image
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: CGRect(x: 0, y: 0, width: 40, height: 40))
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = CGSize(width: 20, height: 20)
        let result = NSImage(size: bitmap.size)
        result.addRepresentation(bitmap)
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.095, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        let title = cpu ? "Top apps & services · 100% per core" : "Top apps & services · Memory footprint"
        drawText(title, x: 14, y: 19, width: bounds.width - 28, size: 13, color: muted, weight: .semibold)
        if visible.isEmpty {
            drawText(initial ? "Measuring…" : "No readings available", x: 14, y: 48,
                     width: bounds.width - 28, size: 13, color: muted)
        }
    }
}

@MainActor
private final class ApplicationButton: NSButton {
    private(set) var groupID: ApplicationLoad.ID?
    private(set) var count = 0
    private var icon: NSImage?
    private var name = ""
    private var value = ""
    private var open = false
    private var pid: pid_t?
    private var hovered = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(id: ApplicationLoad.ID?, name: String, value: String, icon: NSImage? = nil,
                   count: Int = 0, open: Bool = false, pid: pid_t? = nil, tooltip: String) {
        groupID = id
        self.name = name
        self.value = value
        self.icon = icon
        self.count = count
        self.open = open
        self.pid = pid
        if toolTip != tooltip { toolTip = tooltip }
        isEnabled = count > 1
        setAccessibilityRole(isEnabled ? .button : .staticText)
        setAccessibilityLabel("\(name), \(value)" + (isEnabled ? ", \(count) processes" : ", \(tooltip)"))
        setAccessibilityExpanded(open)
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let mid = bounds.midY
        let right = bounds.width - 8
        if isEnabled && hovered {
            NSColor(white: 1, alpha: isHighlighted ? 0.12 : 0.065).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        if let pid {
            NSColor(white: 0.27, alpha: 1).setFill()
            CGRect(x: 31, y: 0, width: 1, height: bounds.height).fill()
            drawText(name, x: 46, y: mid, width: right - 201, size: 12, color: .lightGray)
            drawText("PID \(pid)", x: right - 151, y: mid, width: 70, size: 11,
                     color: .secondaryLabelColor, right: true)
        } else {
            if count > 1 {
                let arrow = NSBezierPath()
                let points = open ? [(6,11),(10,15),(14,11)] : [(8,9),(12,13),(8,17)]
                for (i, pair) in points.enumerated() {
                    let point = NSPoint(x: pair.0, y: pair.1)
                    if i == 0 { arrow.move(to: point) } else { arrow.line(to: point) }
                }
                arrow.lineWidth = 1.5
                arrow.lineJoinStyle = .round
                arrow.lineCapStyle = .round
                NSColor.lightGray.setStroke()
                arrow.stroke()
            }
            icon?.draw(in: CGRect(x: 21, y: mid - 10, width: 20, height: 20), from: .zero,
                       operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            drawText(name, x: 47, y: mid, width: right - (count > 1 ? 166 : 130), size: 13, weight: .semibold)
            if count > 1 {
                let x = right - 110
                NSColor(white: 1, alpha: 0.08).setFill()
                NSBezierPath(roundedRect: CGRect(x: x, y: mid - 8, width: 29, height: 16),
                             xRadius: 6, yRadius: 6).fill()
                let text = NSAttributedString(string: String(count), attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.lightGray
                ])
                text.draw(at: CGPoint(x: round(x + (29 - text.size().width) / 2), y: round(mid - text.size().height / 2)))
            }
        }
        drawText(value, x: right - 78, y: mid, width: 78, size: pid == nil ? 14 : 12,
                 color: pid == nil ? .white : .lightGray, weight: pid == nil ? .semibold : .medium, right: true)
    }
}
