import AppKit

private final class StaleTreePlaceholder {}

private enum FileTreeRowLayout {
    /// Keep the original slot width so shrinking the chevron does not shift the
    /// folder icon or title. Only the visible disclosure glyph becomes smaller.
    static let disclosureSlotSize: CGFloat = 12
    static let disclosureSize: CGFloat = 10
    static let iconSize: CGFloat = 14
    static let gap: CGFloat = 4
    static let disclosureX = (disclosureSlotSize - disclosureSize) / 2
    static let iconX = disclosureSlotSize + gap
    static let titleX = iconX + iconSize + gap

    static func centeredRect(x: CGFloat, size: CGFloat, in bounds: NSRect) -> NSRect {
        NSRect(x: x, y: bounds.midY - size / 2, width: size, height: size)
    }
}

private final class FileTreeOutlineView: NSOutlineView, PointerHoverRefreshing {
    private var hoverTrackingArea: NSTrackingArea?
    private(set) var hoverTrackingAreaInstallCountForTesting = 0
    private(set) var hoveredRow = -1
    private lazy var hoverFollower = RowHoverFollower(host: self)

    /// The disclosure symbol is drawn with the file icon and title by the cell,
    /// giving all three elements one coordinate system and one spacing rule.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverTrackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved,
                      .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
        hoverTrackingAreaInstallCountForTesting += 1
    }

    override func mouseEntered(with event: NSEvent) { updateHoveredRow(with: event) }
    override func mouseMoved(with event: NSEvent) { updateHoveredRow(with: event) }
    override func mouseExited(with event: NSEvent) { setHoveredRow(-1) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { setHoveredRow(-1) }
    }

    override func layout() {
        super.layout()
        refreshHoverState()
    }

    func refreshHoverState() {
        guard let window else {
            setHoveredRow(-1)
            return
        }
        hover(at: convert(window.pointerLocation, from: nil))
    }

    private func updateHoveredRow(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
    }

    /// Nothing is lit while a scroller is dragged: the rows it scrolls pass
    /// under the pointer, and each lit in turn as it went. Nor while a divider
    /// is lit, whose band lies over the rows' edge.
    private func hover(at point: NSPoint) {
        setHoveredRow(!PuzzleScroller.isDragging && !DividerGrip.isLit(in: window)
                        && visibleRect.contains(point) ? row(at: point) : -1)
    }

    func setHoveredRowForTesting(_ row: Int) { setHoveredRow(row) }
    var hoverTargetRectForTesting: NSRect? { hoverFollower.targetRect }
    var displayedHoverRectForTesting: NSRect? { hoverFollower.displayedRect }
    var isHoverFlyingForTesting: Bool { hoverFollower.isFlyingForTesting }
    var hoverReduceMotionForTesting: Bool? {
        get { hoverFollower.reduceMotionForTesting }
        set { hoverFollower.reduceMotionForTesting = newValue }
    }
    func advanceHoverForTesting(elapsed: TimeInterval) {
        hoverFollower.advanceForTesting(elapsed: elapsed)
    }

    private func setHoveredRow(_ row: Int) {
        let next = row >= 0 && row < numberOfRows ? row : -1
        // Refresh the geometry even if a reload or scroll kept the same
        // row index under the pointer. A scroll discarded the old band.
        hoverFollower.setTarget(next >= 0 ? rect(ofRow: next) : nil)
        guard next != hoveredRow else { return }
        let previous = hoveredRow
        hoveredRow = next
        if previous >= 0, previous < numberOfRows {
            (rowView(atRow: previous, makeIfNecessary: false) as? TreeRowView)?.isHovered = false
        }
        if next >= 0 {
            (rowView(atRow: next, makeIfNecessary: false) as? TreeRowView)?.isHovered = true
        }
    }

    /// Context menu has been intentionally removed from the file tree.
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// Sidebar showing the project directory as a lazy NSOutlineView tree.
final class FileTreeViewController: NSViewController {
    var onOpenFile: ((URL) -> Void)?

    private var outlineView: FileTreeOutlineView!
    private var scrollView: NSScrollView!
    private var root: FileNode?
    /// Relative paths (from root) that git reports as modified/untracked.
    private var dirtyPaths: Set<String> = []
    private var untrackedPaths: Set<String> = []
    /// Directories containing a change, so a collapsed folder still shows that
    /// something under it differs — git reports files, never their folders.
    private var dirtyDirectories: Set<String> = []
    private var untrackedDirectories: Set<String> = []
    /// What Git ignores — files, and folders ignored whole. Drawn dimmed.
    private var ignoredPaths: Set<String> = []
    /// The file open in the active editor pane — gets a persistent background.
    private var activeURL: URL?
    private var treeResyncScheduled = false
    private var pendingExpansions: [ObjectIdentifier: UUID] = [:]
    /// Stands in for a child that has gone away between AppKit asking how many
    /// there are and which one. Never part of the tree, so it cannot recurse.
    private let staleChild = StaleTreePlaceholder()

    override func loadView() {
        outlineView = FileTreeOutlineView()
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.headerView = nil
        outlineView.style = .plain
        outlineView.rowSizeStyle = .custom
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.backgroundColor = Theme.panelBackground
        outlineView.indentationPerLevel = 14
        // Active/hover backgrounds are drawn by TreeRowView. AppKit's native
        // selection layer raced that tracking state and visibly flashed.
        outlineView.selectionHighlightStyle = .none
        outlineView.target = self
        outlineView.doubleAction = #selector(handleDoubleClick)
        outlineView.action = #selector(handleClick)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.autoresizesOutlineColumn = false

        scrollView = NSScrollView()
        PuzzleScroller.adopt(scrollView)
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.panelBackground
        scrollView.scrollerKnobStyle = .light
        self.view = scrollView
    }

    /// Forget the project, for a window that has just closed its last one.
    func clearRoot() {
        forgetStatus()
        pendingExpansions.removeAll()
        root = nil
        outlineView.reloadData()
    }

    func setRoot(_ url: URL) {
        if root?.url.standardizedFileURL != url.standardizedFileURL { forgetStatus() }
        pendingExpansions.removeAll()
        root = FileNode(url: url, isDirectory: true)
        outlineView.reloadData()
        if let root {
            outlineView.expandItem(root)
        }
    }

    /// Refresh from disk, keeping expansion where possible.
    func refresh() {
        pendingExpansions.removeAll()
        root?.invalidate()
        outlineView.reloadData()
    }

    /// Refresh only directories touched by external filesystem events. Existing
    /// nodes keep their identity, so expanded folders and hover state survive.
    func refresh(changedURLs: [URL]) {
        guard let root, !changedURLs.isEmpty else { return }

        let rootPath = root.url.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var affected: [FileNode] = []
        var seen = Set<ObjectIdentifier>()
        for changedURL in changedURLs {
            let changed = changedURL.standardizedFileURL
            guard changed.path == rootPath || changed.path.hasPrefix(rootPrefix) else { continue }
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: changed.path,
                                                        isDirectory: &isDirectory)
            var candidate = exists && isDirectory.boolValue
                ? changed : changed.deletingLastPathComponent()
            while candidate.path == rootPath || candidate.path.hasPrefix(rootPrefix) {
                if let node = node(for: candidate), node.isDirectory {
                    let id = ObjectIdentifier(node)
                    if seen.insert(id).inserted { affected.append(node) }
                    break
                }
                guard candidate.path != rootPath else { break }
                candidate.deleteLastPathComponent()
            }
        }
        guard !affected.isEmpty else { return }
        // A change during a read invalidates that snapshot, not the user's click.
        let loaded = affected.filter { node in
            if pendingExpansions[ObjectIdentifier(node)] != nil {
                loadAndExpand(node)
                return false
            }
            return node.hasLoadedChildren
        }
        loaded.forEach { $0.refreshChildren() }
        loaded.forEach { reloadChildren(of: $0) }
        refreshActiveRowBackgrounds()
    }

    /// Where the active file's row is, while the tree lists it.
    var openRowIndex: Int? { activeURL.flatMap(row(for:)) }
    var openRowTable: NSTableView { outlineView }

    /// Row index currently painted as the active file (nil if none on screen).
    var activeHighlightedRow: Int? {
        var found: Int?
        outlineView.enumerateAvailableRowViews { view, index in
            if (view as? TreeRowView)?.isActiveFile == true { found = index }
        }
        return found
    }
    var activeURLForTesting: URL? { activeURL }
    func activeStateForTesting(at row: Int) -> Bool? {
        (outlineView.rowView(atRow: row, makeIfNecessary: true) as? TreeRowView)?.isActiveFile
    }

    /// Reload a node's children. The project's own folder is not a row, so
    /// AppKit cannot be asked to reload it — reloading the outline is what
    /// refreshes the top level.
    private func reloadChildren(of node: FileNode) {
        if node === root {
            outlineView.reloadData()
        } else {
            outlineView.reloadItem(node, reloadChildren: true)
        }
    }

    func row(for url: URL) -> Int? {
        let target = url.standardizedFileURL
        for index in 0..<outlineView.numberOfRows {
            if let node = outlineView.item(atRow: index) as? FileNode,
               node.url.standardizedFileURL == target {
                return index
            }
        }
        return nil
    }

    // MARK: - Regression-test surface

    var rowPitchForTesting: CGFloat {
        _ = view
        return Theme.treeRowHeight() + outlineView.intercellSpacing.height
    }
    var rowCountForTesting: Int { outlineView.numberOfRows }
    var outlineViewForTesting: NSOutlineView { outlineView }
    var verticalScrollerForTesting: NSScroller? { outlineView.enclosingScrollView?.verticalScroller }
    func nodeForTesting(at row: Int) -> FileNode? { outlineView.item(atRow: row) as? FileNode }
    func expandRowForTesting(_ row: Int) {
        guard let item = outlineView.item(atRow: row) else { return }
        outlineView.expandItem(item)
    }
    func toggleRowForTesting(_ row: Int) {
        guard let node = nodeForTesting(at: row), node.isDirectory else { return }
        toggleDirectory(node)
    }
    var pendingExpansionCountForTesting: Int { pendingExpansions.count }
    func statusColorForTesting(at row: Int) -> NSColor? {
        guard let node = outlineView.item(atRow: row) as? FileNode else { return nil }
        return statusColor(for: node)
    }
    var automaticallyAdjustsInsetsForTesting: Bool {
        scrollView?.automaticallyAdjustsContentInsets ?? true
    }
    var hoverTrackingAreaInstallCountForTesting: Int {
        outlineView.updateTrackingAreas()
        return outlineView.hoverTrackingAreaInstallCountForTesting
    }
    var hoveredRowForTesting: Int { outlineView.hoveredRow }
    func setHoveredRowForTesting(_ row: Int) { outlineView.setHoveredRowForTesting(row) }
    var hoverTargetRectForTesting: NSRect? { outlineView.hoverTargetRectForTesting }
    var displayedHoverRectForTesting: NSRect? { outlineView.displayedHoverRectForTesting }
    var isHoverFlyingForTesting: Bool { outlineView.isHoverFlyingForTesting }
    var hoverReduceMotionForTesting: Bool? {
        get { outlineView.hoverReduceMotionForTesting }
        set { outlineView.hoverReduceMotionForTesting = newValue }
    }
    func advanceHoverForTesting(elapsed: TimeInterval) {
        outlineView.advanceHoverForTesting(elapsed: elapsed)
    }
    var firstRowTopInsetInWindowForTesting: CGFloat? {
        guard outlineView.numberOfRows > 0, let window = view.window else { return nil }
        outlineView.layoutSubtreeIfNeeded()
        let rect = outlineView.convert(outlineView.rect(ofRow: 0), to: nil)
        return window.frame.height - rect.maxY
    }
    func titleColorForTesting(at url: URL) -> NSColor? {
        guard let row = row(for: url) else { return nil }
        return (outlineView.view(atColumn: 0, row: row,
                                 makeIfNecessary: true) as? FileTreeCell)?.titleColorForTesting
    }

    /// Redraw after a theme / settings change.
    func refreshAppearance() {
        scrollView.backgroundColor = Theme.panelBackground
        outlineView.backgroundColor = Theme.panelBackground
        if outlineView.numberOfRows > 0 {
            outlineView.noteHeightOfRows(withIndexesChanged:
                IndexSet(integersIn: 0..<outlineView.numberOfRows))
        }
        outlineView.reloadData()
        refreshActiveRowBackgrounds()
    }

    func setStatus(modified: Set<String>, untracked: Set<String>,
                   ignored: Set<String> = []) {
        dirtyPaths = modified
        untrackedPaths = untracked
        ignoredPaths = ignored
        dirtyDirectories = Self.ancestors(of: modified)
        untrackedDirectories = Self.ancestors(of: untracked)
        outlineView.reloadData()
    }

    private func forgetStatus() {
        dirtyPaths = []
        untrackedPaths = []
        dirtyDirectories = []
        untrackedDirectories = []
        ignoredPaths = []
    }

    private static func ancestors(of paths: Set<String>) -> Set<String> {
        var out: Set<String> = []
        for path in paths {
            var components = path.split(separator: "/").map(String.init)
            guard components.count > 1 else { continue }
            components.removeLast()
            var prefix = ""
            for component in components {
                prefix = prefix.isEmpty ? component : prefix + "/" + component
                out.insert(prefix)
            }
        }
        return out
    }

    private func statusColor(for node: FileNode) -> NSColor? {
        guard let path = relativePath(for: node) else { return nil }
        if node.isDirectory {
            if untrackedDirectories.contains(path) { return Theme.green }
            if dirtyDirectories.contains(path) { return Theme.yellow }
            return nil
        }
        if untrackedPaths.contains(path) { return Theme.green }
        if dirtyPaths.contains(path) { return Theme.yellow }
        return nil
    }

    private func statusBadge(for node: FileNode) -> (letter: String, color: NSColor)? {
        guard !node.isDirectory, let path = relativePath(for: node) else { return nil }
        if untrackedPaths.contains(path) { return ("A", Theme.green) }
        if dirtyPaths.contains(path) { return ("M", Theme.yellow) }
        return nil
    }

    private func isIgnored(_ node: FileNode) -> Bool {
        guard !ignoredPaths.isEmpty, let path = relativePath(for: node) else { return false }
        if ignoredPaths.contains(path) { return true }
        var prefix = Substring(path)
        while let slash = prefix.lastIndex(of: "/") {
            prefix = prefix[..<slash]
            if ignoredPaths.contains(String(prefix)) { return true }
        }
        return false
    }

    private func titleColor(for node: FileNode) -> NSColor {
        statusColor(for: node) ?? (isIgnored(node) ? Theme.dimText : Theme.foreground)
    }

    func isIgnoredForTesting(at row: Int) -> Bool {
        guard let node = outlineView.item(atRow: row) as? FileNode else { return false }
        return isIgnored(node)
    }
    func titleColorForTesting(at row: Int) -> NSColor? {
        guard let node = outlineView.item(atRow: row) as? FileNode else { return nil }
        return titleColor(for: node)
    }

    func clearSelectedFile() {
        let previousURL = activeURL
        activeURL = nil
        refreshActiveFilePresentation(previousURL: previousURL)
    }

    func selectFile(_ url: URL) {
        let previousURL = activeURL
        activeURL = url.standardizedFileURL
        defer { refreshActiveFilePresentation(previousURL: previousURL) }
        guard let root else { return }
        let rootPath = root.url.standardizedFileURL.path
        let target = url.standardizedFileURL
        let prefix = rootPath + "/"
        guard target.path.hasPrefix(prefix) else { refreshActiveRowBackgrounds(); return }
        _ = revealAndSelect(target, below: root, rootPath: rootPath)
    }

    @discardableResult
    private func revealAndSelect(_ url: URL, below root: FileNode,
                                 rootPath: String) -> Bool {
        outlineView.expandItem(root)
        var current = root
        let relative = url.path.dropFirst(rootPath.count)
        for comp in relative.split(separator: "/") {
            let name = String(comp)
            var child = current.children.first(where: { $0.name == name })
            if child == nil {
                current.refreshChildren()
                reloadChildren(of: current)
                child = current.children.first(where: { $0.name == name })
            }
            guard let child else { return false }
            if child.isDirectory { outlineView.expandItem(child) }
            current = child
        }
        let row = outlineView.row(forItem: current)
        guard row >= 0 else { return false }
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        refreshActiveRowBackgrounds()
        outlineView.scrollRowToVisible(row)
        return true
    }

    private func refreshActiveFilePresentation(previousURL: URL?) {
        var rows = IndexSet()
        if let previousURL, let row = row(for: previousURL) { rows.insert(row) }
        if let activeURL, let row = row(for: activeURL) { rows.insert(row) }
        if !rows.isEmpty {
            outlineView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        }
        refreshActiveRowBackgrounds()
    }

    private func refreshActiveRowBackgrounds() {
        outlineView.enumerateAvailableRowViews { view, rowIndex in
            guard let rowView = view as? TreeRowView else { return }
            let node = self.outlineView.item(atRow: rowIndex) as? FileNode
            let isActive = node != nil
                && node!.url.standardizedFileURL == self.activeURL
            if rowView.isActiveFile != isActive {
                rowView.isActiveFile = isActive
            }
            rowView.needsDisplay = true
        }
    }

    private func relativePath(for node: FileNode) -> String? {
        guard let root else { return nil }
        let rootPath = root.url.path
        let nodePath = node.url.path
        guard nodePath.hasPrefix(rootPath) else { return nil }
        var rel = String(nodePath.dropFirst(rootPath.count))
        if rel.hasPrefix("/") { rel.removeFirst() }
        return rel
    }

    private func node(for url: URL) -> FileNode? {
        guard let root else { return nil }
        let rootPath = root.url.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == rootPath { return root }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        var current = root
        for component in path.dropFirst(prefix.count).split(separator: "/") {
            guard let child = current.loadedChild(named: String(component)) else {
                return nil
            }
            current = child
        }
        return current
    }

    private func toggleDirectory(_ node: FileNode) {
        if pendingExpansions.removeValue(forKey: ObjectIdentifier(node)) != nil {
            updateFolderIcon(node, expanded: false)
        } else if outlineView.isItemExpanded(node) {
            outlineView.collapseItem(node)
        } else if node.hasLoadedChildren {
            outlineView.expandItem(node)
        } else {
            loadAndExpand(node)
        }
    }

    private func loadAndExpand(_ node: FileNode) {
        let id = ObjectIdentifier(node)
        let token = UUID()
        pendingExpansions[id] = token
        updateFolderIcon(node, expanded: true)
        let directory = node.url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let entries = FileNode.readEntries(of: directory)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pendingExpansions[id] == token else { return }
                self.pendingExpansions[id] = nil
                guard self.outlineView.row(forItem: node) >= 0 else { return }
                node.installChildren(entries)
                self.outlineView.expandItem(node)
            }
        }
    }

    @objc private func handleDoubleClick() {
        guard let node = outlineView.item(atRow: outlineView.clickedRow) as? FileNode else { return }
        if node.isDirectory {
            toggleDirectory(node)
        } else {
            onOpenFile?(node.url)
        }
    }

    @objc private func handleClick() {
        guard let node = outlineView.item(atRow: outlineView.clickedRow) as? FileNode else { return }
        if node.isDirectory {
            toggleDirectory(node)
        } else {
            onOpenFile?(node.url)
        }
    }
}

extension FileTreeViewController: NSOutlineViewDataSource {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = (item as? FileNode) ?? root, node.isDirectory else { return 0 }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = (item as? FileNode) ?? root else { return staleChild }
        guard node.children.indices.contains(index) else {
            scheduleTreeResync()
            return staleChild
        }
        return node.children[index]
    }

    private func scheduleTreeResync() {
        guard !treeResyncScheduled else { return }
        treeResyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.treeResyncScheduled = false
            guard self.isViewLoaded else { return }
            self.outlineView.reloadData()
            self.refreshActiveRowBackgrounds()
        }
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.isDirectory ?? false
    }
}

extension FileTreeViewController: NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell: FileTreeCell
        if let reused = outlineView.makeView(withIdentifier: id, owner: self) as? FileTreeCell {
            cell = reused
        } else {
            cell = FileTreeCell()
            cell.identifier = id
        }

        let expanded = node.isDirectory && (outlineView.isItemExpanded(node)
            || pendingExpansions[ObjectIdentifier(node)] != nil)
        let icon: SidebarIcon = node.isDirectory
            ? .folder(node.url, expanded: expanded) : .file(node.url)
        let disclosure = node.isDirectory
            ? Theme.symbol(expanded ? "chevron.down" : "chevron.right", pointSize: 9)
            : nil
        let badge = statusBadge(for: node)
        cell.configure(title: node.name, disclosure: disclosure,
                       icon: icon,
                       titleColor: titleColor(for: node), dimmed: isIgnored(node),
                       statusLetter: badge?.letter, statusBadgeColor: badge?.color)
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        Theme.treeRowHeight()
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        pendingExpansions[ObjectIdentifier(node)] = nil
        updateFolderIcon(node, expanded: true)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        updateFolderIcon(node, expanded: false)
        // Let AppKit finish removing rows before discarding their backing nodes.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.outlineView.isItemExpanded(node) else { return }
            node.releaseChildren()
        }
    }

    // Rows entering the viewport get their own active state from rowViewForItem.
    // Only the folder's two glyphs change on the row that stays in place.
    private func updateFolderIcon(_ node: FileNode, expanded: Bool) {
        let row = outlineView.row(forItem: node)
        guard row >= 0,
              let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileTreeCell
        else { return }
        cell.updateFolderIcon(node.url, expanded: expanded)
    }

    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        (rowView as? TreeRowView)?.guideXs = guideXs(forRow: row)
    }

    private func guideXs(forRow row: Int) -> [CGFloat] {
        let level = outlineView.level(forRow: row)
        guard level > 0 else { return [] }
        let indent = outlineView.indentationPerLevel
        let origin = outlineView.frameOfCell(atColumn: 0, row: row).minX - CGFloat(level) * indent
        let chevron = FileTreeRowLayout.disclosureX + FileTreeRowLayout.disclosureSize / 2
        return (0..<level).map { origin + CGFloat($0) * indent + chevron }
    }

    func chevronCentreForTesting(row: Int) -> CGFloat {
        outlineView.frameOfCell(atColumn: 0, row: row).minX
            + FileTreeRowLayout.disclosureX + FileTreeRowLayout.disclosureSize / 2
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("tree-row")
        let row = (outlineView.makeView(withIdentifier: id, owner: self) as? TreeRowView)
            ?? TreeRowView()
        row.identifier = id
        row.isActiveFile = (item as? FileNode)?.url.standardizedFileURL == activeURL
        row.isHovered = self.outlineView.hoveredRow == outlineView.row(forItem: item)
        return row
    }

    static func iconName(for ext: String) -> String {
        switch ext.lowercased() {
        case "json", "yaml", "yml": return "curlybraces"
        case "ts", "tsx", "js", "jsx", "mjs", "cjs": return "chevron.left.forwardslash.chevron.right"
        case "sh", "bash", "zsh": return "terminal"
        case "md", "markdown": return "doc.richtext"
        case "swift": return "swift"
        case "png", "jpg", "jpeg", "gif", "svg": return "photo"
        default: return "doc.text"
        }
    }
}

private final class FileTreeCell: DrawnSidebarCell {
    private var title = ""
    private var disclosure: NSImage?
    private var icon: SidebarIcon?
    private var titleColor = NSColor.clear
    private var dimmed = false
    private var statusLetter: String?
    private var statusBadgeColor: NSColor?
    var titleColorForTesting: NSColor { titleColor }

    func updateFolderIcon(_ url: URL, expanded: Bool) {
        disclosure = Theme.symbol(expanded ? "chevron.down" : "chevron.right", pointSize: 9)
        icon = .folder(url, expanded: expanded)
        needsDisplay = true
    }

    func configure(title: String, disclosure: NSImage?,
                   icon: SidebarIcon?,
                   titleColor: NSColor, dimmed: Bool = false,
                   statusLetter: String? = nil,
                   statusBadgeColor: NSColor? = nil) {
        self.title = title
        self.disclosure = disclosure
        self.icon = icon
        self.titleColor = titleColor
        self.dimmed = dimmed
        self.statusLetter = statusLetter
        self.statusBadgeColor = statusBadgeColor
        toolTip = title
        exposeToAccessibility(title)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let font = Theme.uiFont(12)
        let baseline = SidebarCellDrawing.centeredBaseline(for: font, in: bounds)
        SidebarCellDrawing.image(disclosure, tint: Theme.dimText,
                                 in: FileTreeRowLayout.centeredRect(
                                    x: FileTreeRowLayout.disclosureX,
                                    size: FileTreeRowLayout.disclosureSize,
                                    in: bounds))
        SidebarCellDrawing.icon(icon,
                                in: FileTreeRowLayout.centeredRect(
                                    x: FileTreeRowLayout.iconX,
                                    size: FileTreeRowLayout.iconSize,
                                    in: bounds),
                                opacity: dimmed ? 0.45 : 1)
        let badgeRoom: CGFloat = statusLetter != nil ? 18 : 5
        let titleStart = FileTreeRowLayout.titleX
        SidebarCellDrawing.text(title, font: font, color: titleColor,
                                baseline: baseline,
                                in: NSRect(x: titleStart, y: 0,
                                           width: max(0, bounds.width - titleStart - badgeRoom),
                                           height: bounds.height),
                                lineBreak: .byTruncatingMiddle)
        if let statusLetter, let statusBadgeColor {
            let badgeFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
            SidebarCellDrawing.text(statusLetter, font: badgeFont, color: statusBadgeColor,
                                    baseline: baseline,
                                    in: NSRect(x: bounds.width - 18, y: 0, width: 12, height: bounds.height),
                                    alignment: .right)
        }
    }
}

/// Tree row, framed for the file open in the active pane.
final class TreeRowView: FlatRowView {
    var isActiveFile = false {
        didSet { showsFrame = isActiveFile }
    }
    var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    /// Indent guides: a line under the chevron of each folder the row sits
    /// inside, so an open folder's contents hang from its arrow. Positions are
    /// in the row's coordinates, the outline's.
    var guideXs: [CGFloat] = [] {
        didSet { if guideXs != oldValue { needsLayout = true } }
    }
    /// One thin flat view per guide: a layer colour like the row's own, so a
    /// guide costs no bitmap, and it repaints with the theme like the row.
    private var guides: [FlatView] = []
    static var guideColour: NSColor {
        Theme.indentGuide
    }

    override func layout() {
        super.layout()
        while guides.count < guideXs.count {
            let guide = FlatView()
            guide.fillColor = Self.guideColour
            addSubview(guide, positioned: .below, relativeTo: nil)
            guides.append(guide)
        }
        while guides.count > guideXs.count { guides.removeLast().removeFromSuperview() }
        for (guide, x) in zip(guides, guideXs) {
            guide.frame = NSRect(x: floor(x), y: 0, width: 1, height: bounds.height)
        }
    }

    var guideFramesForTesting: [NSRect] {
        layoutSubtreeIfNeeded()
        return guides.map(\.frame)
    }

    override var isHoverHighlighted: Bool { isHovered }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
