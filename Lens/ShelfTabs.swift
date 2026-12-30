import AppKit

@MainActor
final class ShelfTabs: NSView {
    enum Tab: Int, CaseIterable {
        case files, clipboard, usage, system, awake
        var rightOfCamera: Bool { self == .system || self == .awake }
    }

    private let highlight = CALayer()
    private let buttons = [
        TabButton(symbol: "tray", name: "Files"),
        TabButton(symbol: "clipboard", name: "Clipboard"),
        TabButton(symbol: "sparkles", name: "Codex usage"),
        TabButton(symbol: "waveform.path.ecg", name: "System"),
        TabButton(symbol: "cup.and.saucer", name: "Keep Awake")
    ]
    private(set) var selection: Tab = .files
    var onChange: (() -> Void)?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 108, height: 32))
        wantsLayer = true
        highlight.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        highlight.cornerRadius = 10
        highlight.cornerCurve = .continuous
        layer?.addSublayer(highlight)
        for tab in Tab.allCases {
            let button = buttons[tab.rawValue]
            button.tag = tab.rawValue
            if !tab.rightOfCamera { button.frame.origin.x = CGFloat(tab.rawValue * 38) }
            button.target = self
            button.action = #selector(selectTab(_:))
            addSubview(button)
        }
        updateSelection(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func position(in width: CGFloat, centerY: CGFloat) {
        frame = CGRect(x: 12, y: centerY - 16, width: width - 62, height: 32)
        let awake = buttons[Tab.awake.rawValue]
        let x = bounds.width - awake.frame.width
        guard awake.frame.minX != x else { return }
        awake.frame.origin.x = x
        buttons[Tab.system.rawValue].frame.origin.x = x - 38
        if selection.rightOfCamera { updateSelection(animated: false) }
    }

    func setAwake(_ active: Bool) {
        let awake = buttons[Tab.awake.rawValue]
        awake.setIcon(active ? "cup.and.saucer.fill" : "cup.and.saucer", name: "Keep Awake")
        awake.contentTintColor = active ? .systemOrange : .white
        awake.indicatingActivity = active
        awake.toolTip = active ? "Keep Awake is active" : "Keep Awake"
    }

    func reset() {
        selection = .files
        updateSelection(animated: false)
    }

    @objc private func selectTab(_ sender: TabButton) {
        guard let tab = Tab(rawValue: sender.tag), selection != tab else { return }
        let crossesNotch = tab.rightOfCamera != selection.rightOfCamera
        selection = tab
        updateSelection(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                        crossesNotch: crossesNotch)
        onChange?()
    }

    private func updateSelection(animated: Bool, crossesNotch: Bool = false) {
        let selected = buttons[selection.rawValue]
        for button in buttons {
            button.setSelected(button === selected, animated: animated)
        }

        let start = highlight.presentation()?.position.x ?? highlight.position.x
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.removeAnimation(forKey: "slide")
        highlight.frame = selected.frame
        if animated && crossesNotch {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.16
            highlight.add(fade, forKey: "slide")
        } else if animated {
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
    var indicatingActivity = false {
        didSet { updateOpacity(animated: false) }
    }

    init(symbol: String, name: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        wantsLayer = true
        title = ""
        isBordered = false
        imagePosition = .imageOnly
        setIcon(symbol, name: name)
        contentTintColor = .white
        toolTip = name
        setAccessibilityLabel(name)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    func setIcon(_ symbol: String, name: String) {
        let config = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(config)
    }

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
        let opacity: CGFloat = selected || indicatingActivity ? 1 : (hovered ? 0.8 : 0.45)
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
