import AppKit

@MainActor
final class KeepAwakeView: NSView {
    private let session = KeepAwake()
    private let heading = label("Keep Awake", size: 17, weight: .semibold)
    private let countdown = label("", size: 32, weight: .medium)
    private let endTime = label("", size: 12, weight: .regular)
    private let stop = NSButton()
    private let displayTitle = label("Keep display on", size: 14, weight: .medium)
    private let detail = label("", size: 12, weight: .regular)
    private let displaySwitch = NSSwitch()
    private let divider = NSBox()
    private let presets = [
        DurationButton(minutes: 15), DurationButton(minutes: 30),
        DurationButton(minutes: 60), DurationButton(minutes: nil)
    ]
    private var ticker: Timer?
    var onActivityChange: ((Bool) -> Void)?
    var active: Bool { session.active }
    var displaySleepSeconds: Int? { session.displaySleepSeconds }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        for button in presets {
            button.target = self
            button.action = #selector(start(_:))
            addSubview(button)
        }
        stop.title = "Stop"
        stop.font = .systemFont(ofSize: 14, weight: .semibold)
        stop.isBordered = false
        stop.contentTintColor = .systemOrange
        stop.wantsLayer = true
        stop.layer?.cornerRadius = 12
        stop.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.16).cgColor
        stop.target = self
        stop.action = #selector(stopSession)
        countdown.font = .monospacedDigitSystemFont(ofSize: 32, weight: .medium)
        endTime.textColor = .secondaryLabelColor
        divider.boxType = .separator
        displaySwitch.setAccessibilityLabel("Keep display on")
        displaySwitch.target = self
        displaySwitch.action = #selector(changeDisplayMode)
        NotificationCenter.default.addObserver(self, selector: #selector(stopSession),
                                               name: NSApplication.willTerminateNotification, object: nil)
        for item in [heading, countdown, endTime, stop, divider, displayTitle, detail, displaySwitch] {
            addSubview(item)
        }
        session.onChange = { [weak self] in
            guard let self else { return }
            self.onActivityChange?(self.active)
            self.update()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = bounds.width
        let gap: CGFloat = 8
        let buttonWidth = floor((width - 20 - gap * 3) / 4)
        heading.frame = CGRect(x: 9, y: 9, width: width - 18, height: 23)
        for (index, button) in presets.enumerated() {
            button.frame = CGRect(x: 10 + CGFloat(index) * (buttonWidth + gap), y: 46,
                                  width: buttonWidth, height: 78)
        }
        countdown.frame = CGRect(x: 9, y: 49, width: width - 130, height: 41)
        endTime.frame = CGRect(x: 10, y: 94, width: width - 130, height: 20)
        stop.frame = CGRect(x: width - 96, y: 63, width: 86, height: 40)
        divider.frame = CGRect(x: 11, y: 142, width: width - 22, height: 1)
        displayTitle.frame = CGRect(x: 9, y: 157, width: width - 80, height: 19)
        detail.frame = CGRect(x: 9, y: 179, width: width - 74, height: 18)
        displaySwitch.frame = CGRect(x: width - 54, y: 163, width: 44, height: 26)
    }

    func show() {
        isHidden = false
        update()
    }

    func hide() {
        isHidden = true
        ticker?.invalidate()
        ticker = nil
    }

    @objc func stopSession(_ sender: Any?) { session.stop() }

    @objc private func start(_ sender: DurationButton) {
        session.start(seconds: sender.minutes.map { TimeInterval($0 * 60) })
    }

    @objc private func changeDisplayMode() {
        session.setDisplayOn(displaySwitch.state == .on)
    }

    private func update() {
        guard !isHidden else { return }
        for button in presets { button.isHidden = active }
        for item in [countdown, endTime, stop] { item.isHidden = !active }
        displaySwitch.state = session.keepsDisplayOn ? .on : .off
        detail.textColor = .secondaryLabelColor
        if let error = session.errorMessage {
            detail.textColor = .systemOrange
            detail.stringValue = error
        } else if let seconds = displaySleepSeconds {
            detail.textColor = .systemOrange
            detail.stringValue = "Display sleeps in \(seconds)s. Switch on to cancel."
        } else if session.keepsDisplayOn {
            detail.stringValue = "The display will stay on during the session."
        } else {
            detail.stringValue = active ? "Wake the display anytime. Your Mac stays awake."
                                        : "The display will sleep 3 seconds after you start."
        }

        ticker?.invalidate()
        ticker = nil
        guard active else { return }
        updateTime()
        if session.remaining != nil {
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateTime() }
            }
        }
    }

    private func updateTime() {
        guard let remaining = session.remaining else {
            countdown.stringValue = "Awake"
            endTime.stringValue = "Until stopped or Lens quits"
            return
        }
        let seconds = Int(ceil(remaining))
        countdown.stringValue = String(format: "%02d:%02d", seconds / 60, seconds % 60)
        let end = Date().addingTimeInterval(remaining)
        endTime.stringValue = "Awake until " + end.formatted(date: .omitted, time: .shortened)
    }
}

private final class DurationButton: NSButton {
    let minutes: Int?

    init(minutes: Int?) {
        self.minutes = minutes
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        let value = minutes.map(String.init) ?? "∞"
        let unit = minutes == nil ? "Until stopped" : "minutes"
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 4
        let text = NSMutableAttributedString(string: value + "\n" + unit, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style
        ])
        text.addAttributes([.font: NSFont.systemFont(ofSize: 23, weight: .medium),
                            .foregroundColor: NSColor.white], range: NSRange(location: 0, length: value.utf16.count))
        attributedTitle = text
        setAccessibilityLabel("Keep awake " + (minutes.map { "for \($0) minutes" } ?? "until stopped"))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
        setHovered(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(hovered ? 0.18 : 0.09).cgColor
    }
}
