import AppKit

@MainActor
final class CodexUsageView: NSView {
    private let logo = NSImageView()
    private let heading = label("Codex", size: 17, weight: .semibold)
    private let status = label("", size: 12, weight: .regular)
    private let refresh = NSButton()
    private let rows = [UsageRow(frame: .zero), UsageRow(frame: .zero)]
    private let message = label("", size: 13, weight: .regular)
    private var snapshot: CodexUsage?
    private var failure: String?
    private var loading = false
    private var lastRequest = Date.distantPast
    private var refreshTimer: Timer?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        logo.image = NSImage(named: "chatgptTemplate")
        logo.contentTintColor = .white
        logo.setAccessibilityLabel("ChatGPT")
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 3
        message.lineBreakMode = .byWordWrapping
        refresh.isBordered = false
        refresh.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh Codex limits")
        refresh.toolTip = "Request live limits from Codex"
        refresh.target = self
        refresh.action = #selector(requestLive)
        for item in [logo, heading, status, refresh, message] { addSubview(item) }
        for row in rows { addSubview(row) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        logo.frame = CGRect(x: 11, y: 10, width: 18, height: 18)
        heading.frame = CGRect(x: logo.frame.maxX + 5, y: 9, width: 70, height: 23)
        refresh.frame = CGRect(x: bounds.width - 35, y: 5, width: 30, height: 30)
        status.frame = CGRect(x: heading.frame.maxX, y: 12,
                              width: max(0, refresh.frame.minX - heading.frame.maxX - 7), height: 17)
        message.frame = CGRect(x: 10, y: 94, width: max(0, bounds.width - 20), height: 65)
        for (index, row) in rows.enumerated() {
            row.frame = CGRect(x: 9, y: 47 + CGFloat(index) * 80, width: max(0, bounds.width - 18), height: 72)
        }
    }

    func show() {
        isHidden = false
        load()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.load() }
        }
    }

    func hide() {
        isHidden = true
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func load() {
        guard !loading else { return }
        loading = true
        render()
        Task {
            let local = await Task.detached(priority: .utility) { CodexReader.latestSession() }.value
            if let local, local.date > (snapshot?.date ?? .distantPast) {
                snapshot = local
                failure = nil
            }
            loading = false
            guard !isHidden else { return }
            if snapshot?.needsRefresh != false && Date().timeIntervalSince(lastRequest) >= 60 {
                requestLive()
            } else {
                render()
            }
        }
    }

    @objc private func requestLive() {
        guard !loading else { return }
        loading = true
        lastRequest = Date()
        failure = nil
        render()
        Task {
            do {
                snapshot = try await CodexReader.live()
            } catch {
                failure = (error as? CodexReader.Failure ?? .unavailable).localizedDescription
            }
            loading = false
            render()
        }
    }

    private func render() {
        refresh.isEnabled = !loading
        message.isHidden = snapshot != nil
        for row in rows { row.isHidden = true }
        status.textColor = .secondaryLabelColor
        status.toolTip = nil
        guard let snapshot else {
            status.stringValue = ""
            message.stringValue = loading ? "Checking Codex limits…" : failure ?? "Refresh to check limits."
            return
        }
        let date = snapshot.date
        let time = date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated,
                                  time: .shortened)
        let source = snapshot.isLive ? "Updated" : "Local session"
        status.stringValue = "\(source) · \(time)"
        if loading {
            status.stringValue = "Refreshing…"
        } else if let failure {
            status.stringValue = "Refresh failed · Last read \(time)"
            status.toolTip = failure
            status.textColor = .systemOrange
        }

        let limits = snapshot.limits
        let windows = [(limits.primary, "Primary"), (limits.secondary, "Secondary")]
        var index = 0
        for (window, name) in windows {
            guard let window else { continue }
            rows[index].isHidden = false
            rows[index].show(window, name: name)
            index += 1
        }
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
        title.frame = CGRect(x: 0, y: 2, width: width / 2, height: 20)
        amount.frame = CGRect(x: width / 2, y: 2, width: width / 2, height: 20)
        reset.frame = CGRect(x: 0, y: 45, width: width, height: 18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.frame = CGRect(x: 2, y: 30, width: max(0, width - 4), height: 6)
        fill.frame = CGRect(x: 0, y: 0, width: track.bounds.width * fraction, height: 6)
        CATransaction.commit()
    }

    func show(_ window: CodexUsage.Window, name: String) {
        title.stringValue = window.title(fallback: name) + " limit"
        let expired = window.reset.map { $0 <= Date() } ?? false
        track.isHidden = expired
        needsLayout = true
        if expired {
            amount.stringValue = "Awaiting update"
            amount.textColor = .secondaryLabelColor
            reset.stringValue = "This window has reset. Refresh for current usage."
            return
        }
        let remaining = window.remaining
        let color: NSColor = remaining <= 10 ? .systemRed : (remaining <= 25 ? .systemOrange : .systemTeal)
        amount.textColor = color
        amount.stringValue = remaining.formatted(.number.precision(.fractionLength(0...1))) + "% left"
        fill.backgroundColor = color.cgColor
        fraction = remaining / 100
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
