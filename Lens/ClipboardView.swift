import AppKit

@MainActor
final class ClipboardView: NSView, NSSearchFieldDelegate, NSTableViewDelegate, NSTableViewDataSource {
    private let history: ClipboardHistory
    private let search = NSSearchField()
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let notice = label("", size: 13, weight: .regular)
    private let enable = NSButton()
    private let toggle = NSButton()
    private let clear = NSButton()
    private var entries: [Clip] = []
    private var matches: [Clip] = []
    var onCopy: (() -> Void)?
    override var isFlipped: Bool { true }

    init(history: ClipboardHistory) {
        self.history = history
        super.init(frame: .zero)
        isHidden = true
        search.placeholderString = "Search history"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        notice.alignment = .center
        notice.textColor = .secondaryLabelColor
        notice.maximumNumberOfLines = 3
        notice.lineBreakMode = .byWordWrapping
        enable.title = "Enable History"
        enable.bezelStyle = .rounded
        enable.target = self
        enable.action = #selector(toggleCapture)
        enable.bezelColor = .systemBlue
        for button in [toggle, clear] {
            button.isBordered = false
            button.target = self
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.contentTintColor = .secondaryLabelColor
        }
        toggle.action = #selector(toggleCapture)
        clear.title = "Clear"
        clear.action = #selector(clearMenu)
        let column = NSTableColumn(identifier: .init("Text"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.autoresizingMask = [.width]
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 42
        table.intercellSpacing = .zero
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(copyClicked)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = table
        for item in [search, toggle, clear, scroll, notice, enable] { addSubview(item) }
        history.onChange = { [weak self] in self?.reload() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = bounds.width
        toggle.frame = CGRect(x: width - 130, y: 7, width: 72, height: 26)
        clear.frame = CGRect(x: width - 55, y: 7, width: 52, height: 26)
        search.frame = CGRect(x: 6, y: 7, width: toggle.frame.minX - 12, height: 26)
        scroll.frame = CGRect(x: 0, y: 40, width: width, height: max(0, bounds.height - 40))
        notice.frame = CGRect(x: 8, y: history.configured ? 94 : 51, width: width - 16, height: 54)
        enable.frame = CGRect(x: bounds.midX - 78, y: 112, width: 156, height: 34)
    }

    func show() {
        isHidden = false
        history.captureChange()
        reload()
        focusSearch()
    }

    func hide() {
        guard !isHidden else { return }
        window?.makeFirstResponder(nil)
        isHidden = true
        search.stringValue = ""
        entries.removeAll()
        matches.removeAll()
        table.reloadData()
    }

    private func focusSearch() {
        guard !search.isHidden else { return }
        window?.makeKey()
        window?.makeFirstResponder(search)
    }

    private func reload() {
        guard !isHidden else { return }
        let configured = history.configured
        entries = history.entries()
        enable.isHidden = configured
        search.isHidden = !configured
        toggle.isHidden = !configured
        toggle.title = history.enabled ? "Pause" : "Resume"
        toggle.toolTip = history.enabled ? "Pause clipboard capture" : "Resume clipboard capture"
        clear.isHidden = entries.isEmpty
        needsLayout = true
        filter()
    }

    private func filter() {
        let query = search.stringValue
        matches = query.isEmpty ? entries : entries.filter { $0.text.localizedStandardContains(query) }
        table.reloadData()
        scroll.isHidden = matches.isEmpty
        notice.isHidden = !matches.isEmpty
        if query.isEmpty {
            table.deselectAll(nil)
        } else if !matches.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
        }
        if !matches.isEmpty { table.scrollRowToVisible(0) }
        if !history.configured {
            notice.stringValue = "Keep copied text and links on this Mac for 7 days.\nPinned items stay until you remove them."
        } else if !query.isEmpty {
            notice.stringValue = "No matches"
        } else {
            notice.stringValue = history.enabled ? "Copy text or a link to see it here." : "Capture paused"
        }
        search.placeholderString = history.enabled ? "Search history" : "Search history · Paused"
        if let error = history.errorMessage {
            if matches.isEmpty { notice.stringValue = error }
            search.placeholderString = error
            search.toolTip = error
        } else {
            search.toolTip = "Use ↑ and ↓ to select, then Return to copy"
        }
    }

    @objc private func toggleCapture() {
        history.setEnabled(!history.enabled)
        focusSearch()
    }

    @objc private func clearMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Clear Unpinned", action: #selector(clearRecent), keyEquivalent: "").target = self
        if entries.contains(where: \.pinned) {
            menu.addItem(withTitle: "Clear All Including Pins", action: #selector(clearAll), keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: CGPoint(x: clear.frame.minX, y: clear.frame.maxY), in: self)
    }

    @objc private func clearRecent() { history.modify { try $0.clear(includingPins: false) } }
    @objc private func clearAll() { history.modify { try $0.clear(includingPins: true) } }
    @objc private func copyClicked() { copyRow(table.clickedRow) }

    private func copyRow(_ row: Int) {
        guard matches.indices.contains(row), history.copy(matches[row]) else { return }
        onCopy?()
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            copyRow(table.selectedRow)
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !matches.isEmpty else { return true }
            let delta = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let row = min(max(table.selectedRow + delta, 0), matches.count - 1)
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        case #selector(NSResponder.cancelOperation(_:)):
            if search.stringValue.isEmpty { window?.cancelOperation(nil) }
            else {
                search.stringValue = ""
                filter()
            }
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("ClipRow")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ClipRow ?? ClipRow(frame: .zero)
        let clip = matches[row]
        cell.identifier = identifier
        cell.configure(clip)
        let id = clip.id
        cell.onPin = { [weak history] in history?.modify { try $0.togglePin(id) } }
        cell.onDelete = { [weak history] in history?.modify { try $0.remove(id) } }
        return cell
    }
}

private final class ClipRow: NSTableCellView {
    private let preview = label("", size: 13, weight: .medium)
    private let detail = label("", size: 11, weight: .regular)
    private let pin = NSButton()
    private let remove = NSButton()
    var onPin: (() -> Void)?
    var onDelete: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for item in [preview, detail, pin, remove] { addSubview(item) }
        preview.lineBreakMode = .byTruncatingTail
        detail.textColor = .secondaryLabelColor
        for button in [pin, remove] {
            button.isBordered = false
            button.target = self
        }
        pin.action = #selector(togglePin)
        remove.contentTintColor = .secondaryLabelColor
        remove.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Delete entry")
        remove.toolTip = "Delete entry"
        remove.action = #selector(deleteEntry)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ clip: Clip) {
        let text = String(clip.text.prefix(250)).components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
        preview.stringValue = text.isEmpty ? "…" : text
        let type = text.hasPrefix("https://") || text.hasPrefix("http://") ? "Link" : "Text"
        let today = Calendar.current.isDateInToday(clip.date)
        detail.stringValue = type + "  ·  " + clip.date.formatted(date: today ? .omitted : .abbreviated, time: .shortened)
        pin.toolTip = clip.pinned ? "Unpin" : "Pin"
        pin.image = NSImage(systemSymbolName: clip.pinned ? "pin.fill" : "pin", accessibilityDescription: pin.toolTip)
        pin.contentTintColor = clip.pinned ? .systemYellow : .secondaryLabelColor
        toolTip = "Click to copy"
    }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - 84)
        preview.frame = CGRect(x: 10, y: isFlipped ? 4 : 21, width: width, height: 17)
        detail.frame = CGRect(x: 10, y: isFlipped ? 22 : 5, width: width, height: 15)
        pin.frame = CGRect(x: bounds.width - 65, y: 7, width: 28, height: 28)
        remove.frame = pin.frame.offsetBy(dx: 30, dy: 0)
    }

    @objc private func togglePin() { onPin?() }
    @objc private func deleteEntry() { onDelete?() }
}
