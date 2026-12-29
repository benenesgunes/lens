import AppKit

@MainActor
final class ShelfTabs: NSView {
    private let highlight = CALayer()
    private let files = TabButton(symbol: "tray", name: "Files")
    private let clipboard = TabButton(symbol: "clipboard", name: "Clipboard")
    private(set) var showingClipboard = false
    var onChange: (() -> Void)?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 70, height: 32))
        wantsLayer = true
        highlight.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        highlight.cornerRadius = 10
        highlight.cornerCurve = .continuous
        layer?.addSublayer(highlight)
        clipboard.frame.origin.x = bounds.width - clipboard.frame.width
        for button in [files, clipboard] {
            button.target = self
            button.action = #selector(selectTab(_:))
            addSubview(button)
        }
        updateSelection(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func reset() {
        showingClipboard = false
        updateSelection(animated: false)
    }

    @objc private func selectTab(_ sender: TabButton) {
        let showClipboard = sender === clipboard
        guard showingClipboard != showClipboard else { return }
        showingClipboard = showClipboard
        updateSelection(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        onChange?()
    }

    private func updateSelection(animated: Bool) {
        let selected = showingClipboard ? clipboard : files
        files.setSelected(!showingClipboard, animated: animated)
        clipboard.setSelected(showingClipboard, animated: animated)

        let start = highlight.presentation()?.position.x ?? highlight.position.x
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.removeAnimation(forKey: "slide")
        highlight.frame = selected.frame
        if animated {
            let slide = CABasicAnimation(keyPath: "position.x")
            slide.fromValue = start
            slide.toValue = highlight.position.x
            slide.duration = 0.20
            slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            highlight.add(slide, forKey: "slide")
        }
        CATransaction.commit()
    }
}

private final class TabButton: NSButton {
    private var selected = false
    private var hovered = false

    init(symbol: String, name: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        wantsLayer = true
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(config)
        contentTintColor = .white
        toolTip = name
        setAccessibilityLabel(name)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSelected(_ value: Bool, animated: Bool) {
        selected = value
        setAccessibilitySelected(value)
        if !animated { hovered = false }
        updateOpacity(animated: animated)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateOpacity(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateOpacity(animated: true)
    }

    private func updateOpacity(animated: Bool) {
        let opacity: CGFloat = selected ? 1 : (hovered ? 0.8 : 0.45)
        let start = layer?.presentation()?.opacity ?? Float(alphaValue)
        layer?.removeAnimation(forKey: "tint")
        alphaValue = opacity
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = start
        fade.toValue = opacity
        fade.duration = 0.12
        layer?.add(fade, forKey: "tint")
    }
}
