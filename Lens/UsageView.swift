import AppKit

private enum Provider: Int, CaseIterable {
    case codex, claude, antigravity

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .antigravity: return "Antigravity"
        }
    }

    var icon: NSImage? {
        switch self {
        case .codex: return NSImage(named: "chatgptTemplate")
        case .claude:
            return Bundle.main.url(forResource: "claude-logo", withExtension: "svg")
                .flatMap { NSImage(contentsOf: $0) }
        case .antigravity:
            return NSImage(contentsOfFile: "/Applications/Antigravity.app/Contents/Resources/icon.icns")
                ?? NSImage(systemSymbolName: "triangle", accessibilityDescription: nil)
        }
    }
}

private struct UsageSnapshot {
    let limits: [UsageLimit]
    let date: Date
    let source: String

    var needsRefresh: Bool {
        Date().timeIntervalSince(date) >= 300 || limits.contains(where: \.expired)
    }
}

private final class LimitDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class UsageView: NSView {
    private let status = label("", size: 11, weight: .regular)
    private let refresh = NSButton()
    private let connection = NSButton()
    private let message = label("", size: 13, weight: .regular)
    private let detail = label("", size: 12, weight: .regular)
    private let scroll = NSScrollView()
    private let document = LimitDocument()
    private var rows: [UsageRow] = []
    private var buttons: [NSButton] = []
    private let highlight = TabHighlight()
    private var provider = Provider.codex
    private var snapshots: [Provider: UsageSnapshot] = [:]
    private var failures: [Provider: String] = [:]
    private var loading: Set<Provider> = []
    private var lastRequest: [Provider: Date] = [:]
    private var refreshTimer: Timer?
    private var claudeState = ClaudeConnection.State.missing

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        layer?.addSublayer(highlight.layer)
        for item in Provider.allCases {
            let button = NSButton()
            button.isBordered = false
            let icon = item.icon?.copy() as? NSImage
            icon?.size = NSSize(width: 17, height: 17)
            button.image = icon
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.contentTintColor = .white
            button.imageScaling = .scaleProportionallyDown
            button.font = .systemFont(ofSize: 13, weight: .semibold)
            button.title = " " + item.title
            button.tag = item.rawValue
            button.target = self
            button.action = #selector(selectProvider)
            button.wantsLayer = true
            button.setAccessibilityLabel(item.title)
            buttons.append(button)
            addSubview(button)
        }
        updateSelection(animated: false)
        status.lineBreakMode = .byTruncatingTail
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 4
        message.lineBreakMode = .byWordWrapping
        detail.textColor = .secondaryLabelColor
        detail.maximumNumberOfLines = 2
        detail.lineBreakMode = .byWordWrapping
        refresh.isBordered = false
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh limits")
        refresh.target = self
        refresh.action = #selector(refreshNow)
        connection.isBordered = false
        connection.target = self
        connection.action = #selector(toggleConnection)
        connection.font = .systemFont(ofSize: 12, weight: .medium)
        connection.contentTintColor = .systemTeal
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        for item in [status, refresh, message, scroll, connection] { addSubview(item) }
        document.addSubview(detail)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        let available = max(0, w - 58)
        var x: CGFloat = 7
        for (button, ratio) in zip(buttons, [CGFloat(0.26), 0.38, 0.36]) {
            let width = floor(available * ratio)
            button.frame = CGRect(x: x, y: 5, width: width, height: 31)
            x += width + 4
        }
        let selected = buttons[provider.rawValue].frame
        if highlight.layer.frame != selected {
            highlight.move(to: selected, animated: false)
        }
        refresh.frame = CGRect(x: w - 36, y: 5, width: 30, height: 30)
        scroll.frame = CGRect(x: 9, y: 43, width: max(0, w - 18), height: 139)
        let width = scroll.contentSize.width
        for (index, row) in rows.enumerated() {
            row.frame = CGRect(x: 0, y: CGFloat(index) * 71, width: width, height: 66)
        }
        detail.frame = CGRect(x: 0, y: 83, width: width, height: 44)
        document.setFrameSize(CGSize(width: width, height: max(139, CGFloat(rows.count) * 71 - 3)))
        message.frame = CGRect(x: 22, y: connection.isHidden ? 69 : 62, width: max(0, w - 44), height: 72)
        connection.frame = claudeState == .available
            ? CGRect(x: w / 2 - 90, y: 132, width: 180, height: 28)
            : CGRect(x: w - 98, y: 181, width: 93, height: 26)
        let trailing: CGFloat = connection.isHidden ? 20 : 110
        status.frame = CGRect(x: 10, y: 186, width: max(0, w - trailing), height: 18)
    }

    func show() {
        guard isHidden else { return }
        isHidden = false
        check()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func hide() {
        isHidden = true
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    @objc private func selectProvider(_ button: NSButton) {
        guard let next = Provider(rawValue: button.tag), next != provider else { return }
        provider = next
        updateSelection(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        scroll.contentView.scroll(to: .zero)
        check()
    }

    @objc private func refreshNow() { check(force: true) }

    @objc private func toggleConnection() {
        let link = ClaudeConnection()
        do {
            try link.setConnected(claudeState == .available)
            check()
        } catch {
            failures[.claude] = "Couldn’t change the Claude Code status line. Check settings.json."
            render()
        }
    }

    private func check(force: Bool = false) {
        let selected = provider
        guard !loading.contains(selected) else { render(); return }
        if selected == .claude {
            let link = ClaudeConnection()
            claudeState = link.state()
            failures[selected] = nil
            snapshots[selected] = nil
            if claudeState == .connected, let sample = link.latest() {
                snapshots[selected] = UsageSnapshot(limits: sample.rows, date: sample.date, source: "Claude Code")
            }
            render()
            return
        }
        if selected == .antigravity && !force {
            let recent = Date().timeIntervalSince(lastRequest[selected] ?? .distantPast) < 60
            if recent || snapshots[selected]?.needsRefresh == false { render(); return }
        }
        loading.insert(selected)
        render()
        Task { [weak self] in
            if selected == .codex && !force {
                let local = await Task.detached(priority: .utility) { CodexReader.latestSession() }.value
                if let local, let self, local.date > (self.snapshots[selected]?.date ?? .distantPast) {
                    self.snapshots[selected] = UsageSnapshot(limits: local.rows, date: local.date, source: "Local session")
                    self.failures[selected] = nil
                }
            }
            guard let self else { return }
            defer {
                self.loading.remove(selected)
                if !self.isHidden && self.provider == selected { self.render() }
            }
            guard !self.isHidden, self.provider == selected else { return }
            let stale = self.snapshots[selected]?.needsRefresh ?? true
            let since = Date().timeIntervalSince(self.lastRequest[selected] ?? .distantPast)
            guard force || (stale && since >= 60) else { return }
            self.lastRequest[selected] = Date()
            do {
                let limits: [UsageLimit]
                if selected == .codex {
                    limits = try await CodexReader.live().rows
                } else {
                    limits = try await Task.detached(priority: .utility) { try AntigravityReader.read() }.value
                }
                self.snapshots[selected] = UsageSnapshot(limits: limits, date: Date(), source: "Updated")
                self.failures[selected] = nil
            } catch {
                self.failures[selected] = (error as? LocalizedError)?.errorDescription
                    ?? "Couldn’t refresh \(selected.title) limits."
            }
        }
    }

    private var claudeMessage: String {
        switch claudeState {
        case .missing: return "Claude Code isn’t installed.\nInstall it and sign in, then refresh here."
        case .available: return "Connect through Claude Code’s status line in settings.json. Lens keeps your current status line and saves only limits."
        case .connected: return "Waiting for Claude Code limits.\nStart a new Claude Code session and send a message on a supported plan."
        case .unsupported: return "Check your Claude Code status line in settings.json. Lens couldn’t safely update it."
        }
    }

    private func updateSelection(animated: Bool) {
        for button in buttons {
            let active = button.tag == provider.rawValue
            button.setTabOpacity(active ? 1 : 0.65, animated: animated)
            button.setAccessibilitySelected(active)
        }
        highlight.move(to: buttons[provider.rawValue].frame, animated: animated)
    }

    private func render() {
        let busy = loading.contains(provider)
        refresh.isEnabled = !busy
        refresh.toolTip = provider == .claude ? "Read the latest Claude Code status" : "Refresh \(provider.title) limits"
        connection.isHidden = provider != .claude || (claudeState != .available && claudeState != .connected)
        connection.title = claudeState == .available ? "Connect status line" : "Disconnect"
        let sample = snapshots[provider]
        let failure = failures[provider]
        let limits = sample?.limits ?? []
        message.isHidden = !limits.isEmpty
        scroll.isHidden = limits.isEmpty
        if busy {
            message.stringValue = "Checking \(provider.title) limits…"
        } else {
            message.stringValue = failure ?? (provider == .claude ? claudeMessage : "Refresh to check limits.")
        }
        while rows.count > limits.count { rows.removeLast().removeFromSuperview() }
        while rows.count < limits.count {
            let row = UsageRow(frame: .zero)
            document.addSubview(row)
            rows.append(row)
        }
        for (row, limit) in zip(rows, limits) { row.show(limit) }
        detail.isHidden = limits.count != 1 || limits.first?.detail == nil
        detail.stringValue = limits.first?.detail ?? ""
        detail.toolTip = limits.first?.detail
        status.textColor = .secondaryLabelColor
        status.toolTip = failure
        connection.toolTip = claudeState == .available
            ? "Add Lens to the Claude Code status line in your user settings."
            : "Remove Lens from your Claude Code status line and clear its cached limits."
        status.stringValue = ""
        if let sample {
            let time = sample.date.formatted(date: Calendar.current.isDateInToday(sample.date) ? .omitted : .abbreviated,
                                             time: .shortened)
            status.stringValue = busy ? "Refreshing…" : "\(sample.source) · \(time)"
            if failure != nil && !busy {
                status.stringValue = "Refresh failed · Last read \(time)"
                status.textColor = .systemOrange
            }
        }
        needsLayout = true
    }
}

private final class UsageRow: NSView {
    private let title = label("", size: 14, weight: .medium)
    private let amount = label("", size: 14, weight: .semibold)
    private let reset = label("", size: 12, weight: .regular)
    private let track = CALayer()
    private let fill = CALayer()
    private var fraction: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        amount.alignment = .right
        reset.textColor = .secondaryLabelColor
        for item in [title, amount, reset] { addSubview(item) }
        track.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
        track.cornerRadius = 3
        fill.cornerRadius = 3
        layer?.addSublayer(track)
        track.addSublayer(fill)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = bounds.width
        title.frame = CGRect(x: 0, y: 2, width: max(0, width - 125), height: 20)
        amount.frame = CGRect(x: width - 125, y: 2, width: 125, height: 20)
        reset.frame = CGRect(x: 0, y: 45, width: width, height: 18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.frame = CGRect(x: 2, y: 30, width: max(0, width - 4), height: 6)
        fill.frame = CGRect(x: 0, y: 0, width: track.bounds.width * fraction, height: 6)
        CATransaction.commit()
    }

    func show(_ window: UsageLimit) {
        title.stringValue = window.title
        title.lineBreakMode = .byTruncatingTail
        title.toolTip = ([window.title] + [window.detail].compactMap { $0 }).joined(separator: "\n")
        let expired = window.expired
        track.isHidden = expired || window.remaining == nil
        needsLayout = true
        if expired {
            amount.stringValue = "Reset"
            amount.textColor = .secondaryLabelColor
            reset.stringValue = "Waiting for the next usage update."
            return
        }
        if let remaining = window.remaining {
            let color: NSColor = remaining <= 10 ? .systemRed : (remaining <= 25 ? .systemOrange : .systemTeal)
            amount.textColor = color
            amount.stringValue = remaining.formatted(.number.precision(.fractionLength(0...1))) + "% left"
            fill.backgroundColor = color.cgColor
            fraction = remaining / 100
        } else if let count = window.count {
            amount.textColor = count == 0 ? .systemRed : .systemTeal
            amount.stringValue = count.formatted() + " left"
        } else {
            amount.stringValue = "Unavailable"
            amount.textColor = .secondaryLabelColor
        }
        if let date = window.reset {
            let today = Calendar.current.isDateInToday(date)
            let minutes = max(1, Int(ceil(date.timeIntervalSinceNow / 60)))
            let remainingTime: String
            if minutes >= 1440 {
                remainingTime = "\(minutes / 1440)d \(minutes / 60 % 24)h"
            } else if minutes >= 60 {
                remainingTime = "\(minutes / 60)h \(minutes % 60)m"
            } else {
                remainingTime = "\(minutes)m"
            }
            let localTime = date.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
            reset.stringValue = "Resets in \(remainingTime) · \(localTime)"
        } else {
            reset.stringValue = "Reset time unavailable"
        }
    }
}
