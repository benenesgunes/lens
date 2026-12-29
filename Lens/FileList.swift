import AppKit
import UniformTypeIdentifiers

@MainActor
final class FileList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scrollView = NSScrollView()
    private let table = NSTableView()
    private var files: [URL] = []
    var onRemove: ((URL) -> Void)?
    var onDragEnded: (() -> Void)?

    override init() {
        super.init()
        let column = NSTableColumn(identifier: .init("File"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 50
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.allowsMultipleSelection = true
        table.verticalMotionCanBeginDrag = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        table.target = self
        table.doubleAction = #selector(reveal)
        table.dataSource = self
        table.delegate = self
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = table
        table.autoresizingMask = [.width]
    }

    func display(_ files: [URL]) {
        guard self.files != files else { return }
        self.files = files
        table.deselectAll(nil)
        table.reloadData()
        if !files.isEmpty { table.scrollRowToVisible(0) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { files.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("FileRow")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? FileRow ?? FileRow(frame: .zero)
        cell.identifier = id
        let file = files[row]
        cell.configure(file) { [weak self] in self?.onRemove?(file) }
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        files[row] as NSURL
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragEnded?()
    }

    @objc private func reveal() {
        guard files.indices.contains(table.clickedRow) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([files[table.clickedRow]])
    }
}

private final class FileRow: NSTableCellView {
    private let icon = NSImageView()
    private let name = label("", size: 13, weight: .medium)
    private let location = label("", size: 11, weight: .regular)
    private let remove = NSButton()
    private var onRemove: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for item in [icon, name, location, remove] { addSubview(item) }
        location.textColor = .secondaryLabelColor
        remove.isBordered = false
        remove.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Remove from shelf")
        remove.contentTintColor = .secondaryLabelColor
        remove.target = self
        remove.action = #selector(removeItem)
        remove.toolTip = "Remove from shelf"
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ file: URL, remove: @escaping () -> Void) {
        name.stringValue = file.lastPathComponent
        location.stringValue = file.deletingLastPathComponent().lastPathComponent
        toolTip = file.path
        let type = file.hasDirectoryPath ? UTType.folder : UTType(filenameExtension: file.pathExtension) ?? .data
        icon.image = NSWorkspace.shared.icon(for: type)
        onRemove = remove
    }

    override func layout() {
        super.layout()
        let textWidth = max(0, bounds.width - 92)
        icon.frame = CGRect(x: 8, y: bounds.midY - 16, width: 32, height: 32)
        name.frame = CGRect(x: 50, y: isFlipped ? 7 : 25, width: textWidth, height: 18)
        location.frame = CGRect(x: 50, y: isFlipped ? 26 : 8, width: textWidth, height: 16)
        remove.frame = CGRect(x: bounds.width - 32, y: bounds.midY - 12, width: 24, height: 24)
    }

    @objc private func removeItem() { onRemove?() }
}
