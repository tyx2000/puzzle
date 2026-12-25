import AppKit

/// The changed files of one project, listed beside its file tree, under a line
/// to commit them from.
///
/// The Git panel shows the same list with everything that surrounds committing;
/// this is the list with the two actions that matter most — commit, push — in
/// the half of the Projects panel the branch name heads. Clicking a row opens
/// that file's diff, as it does there, and ⌘↩ / ⇧⌘↩ in the message do what they
/// do in the panel's own box.
final class ProjectChangesViewController: NSViewController {
    /// Room below the last row, and at both ends of the history list. Changes
    /// start directly under the commit strip; the other edges keep their room
    /// inside the scrolling, so the rows pass through it.
    static let listPadding: CGFloat = 6

    /// A pale line where the first row would be, in this list and the
    /// history under it, when there is nothing to list — so an empty list
    /// does not read as one still loading.
    static func makeEmptyNote(_ text: String) -> NSTextField {
        let note = NSTextField(labelWithString: text)
        note.font = Theme.uiFont(11)
        note.textColor = Theme.dimText
        note.isHidden = true
        note.translatesAutoresizingMaskIntoConstraints = false
        return note
    }

    /// The note's place: across the middle of the first row's slot, which
    /// starts `padding` down the list.
    static func placeEmptyNote(_ note: NSTextField, over scroll: NSScrollView,
                               padding: CGFloat = listPadding) -> [NSLayoutConstraint] {
        [note.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
         note.centerYAnchor.constraint(equalTo: scroll.topAnchor,
                                       constant: padding + Theme.treeRowHeight() / 2)]
    }

    /// Said once the project's changes have been read and there are none.
    private let emptyNote = makeEmptyNote("No changes")
    /// A changed file was clicked: show its diff.
    var onOpenDiff: ((GitService.Status.Entry, URL) -> Void)?
    /// The open button on a row: the file itself, not its diff.
    var onOpenFile: ((URL) -> Void)?
    /// Asks before a discard, so a test can answer without a sheet. Returns
    /// whether to go ahead; the default puts the Git panel's own warning up.
    var confirmDiscard: ((GitService.Status.Entry, Bool) -> Bool)?
    /// A commit or a push ran in `directory`, whether or not it worked:
    /// whatever shows that repository's state has to read it again.
    var onChanged: ((URL) -> Void)?

    private let table = GitTableView()
    private(set) var entries: [GitService.Status.Entry] = []
    private var directory: URL?
    /// The path whose working-tree diff the open tab shows: its row is
    /// framed, and brought into view when the tab comes forward.
    var openPath: String? {
        didSet {
            guard openPath != oldValue else { return }
            refreshOpenRow()
            if let row = openRowIndex { table.scrollRowToVisible(row) }
        }
    }
    /// Where the open diff's row is, while it is listed.
    var openRowIndex: Int? {
        openPath.flatMap { path in entries.firstIndex { $0.path == path } }
    }
    var openRowTable: NSTableView { table }
    /// Where the branch stands against its remote. `nil` until the refresh
    /// that follows a project switch says, and Push stays off until then.
    private var remote: (ahead: Int, hasUpstream: Bool)?
    /// A message typed for one project stays with that project. Without this
    /// a half-written message followed the switch to another project and was
    /// one ⌘↩ away from committing that project's changes under it.
    private var drafts: [URL: String] = [:]
    /// The commit or push running now, and the project it runs in — which is
    /// not the one on screen once the user has moved on.
    private var operation: (id: UUID, directory: URL, locksMessage: Bool)?

    private let commitBar = ProjectCommitBar()

    private var message: String {
        commitBar.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// The Git panel's rule: something changed, and something said about it.
    private var commitIsPossible: Bool { !entries.isEmpty && !message.isEmpty }
    /// Something waiting to go up, or a branch with nowhere to go yet — pushing
    /// is what sets its upstream.
    private var pushIsPossible: Bool {
        guard let remote else { return false }
        return remote.ahead > 0 || !remote.hasUpstream
    }

    override func loadView() {
        let root = FlatView()
        root.fillColor = Theme.panelBackground

        table.headerView = nil
        // `.automatic` insets the first row by 10pt, which would set this list
        // below the tree beside it; both start at the row under the heading.
        table.style = .plain
        table.rowSizeStyle = .custom
        table.backgroundColor = Theme.panelBackground
        table.gridStyleMask = []
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.usesAlternatingRowBackgroundColors = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.onActivateRow = { [weak self] row in self?.activate(row: row) }
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("change"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        let scroll = NSScrollView()
        PuzzleScroller.adopt(scroll)
        // The first changed file touches the commit strip; only the foot of
        // this list is padded.
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0,
                                            bottom: Self.listPadding, right: 0)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.panelBackground
        scroll.translatesAutoresizingMaskIntoConstraints = false

        commitBar.field.onTextChange = { [weak self] in self?.refreshButtons() }
        commitBar.field.onCommitShortcut = { [weak self] in self?.commitAction() }
        commitBar.field.onPushShortcut = { [weak self] in self?.pushAction() }
        commitBar.commitButton.onClick = { [weak self] in self?.commitAction() }
        commitBar.pushButton.onClick = { [weak self] in self?.pushAction() }
        commitBar.field.stringValue = directory.flatMap { drafts[$0] } ?? ""
        commitBar.translatesAutoresizingMaskIntoConstraints = false

        // The commit line is the column's only strip: its top is level with
        // the tree's first row beside it, and the list starts under it.
        root.addSubview(commitBar)
        root.addSubview(scroll)
        root.addSubview(emptyNote)
        NSLayoutConstraint.activate(Self.placeEmptyNote(emptyNote, over: scroll, padding: 0))
        NSLayoutConstraint.activate([
            commitBar.topAnchor.constraint(equalTo: root.topAnchor),
            commitBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            commitBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            commitBar.heightAnchor.constraint(equalToConstant: ProjectCommitBar.height),
            scroll.topAnchor.constraint(equalTo: commitBar.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        refreshButtons()
        refreshEmptyNote()
    }

    /// The project's changes, as the window's own Git refresh found them, and
    /// where its branch stands against the remote. Leaving `remote` out means
    /// not known yet.
    func setEntries(_ entries: [GitService.Status.Entry], in directory: URL?,
                    ahead: Int? = nil, hasUpstream: Bool = false) {
        let remote = ahead.map { (ahead: $0, hasUpstream: hasUpstream) }
        let remoteChanged = self.remote?.ahead != remote?.ahead
            || self.remote?.hasUpstream != remote?.hasUpstream
        self.remote = remote
        guard self.entries != entries || self.directory != directory else {
            if remoteChanged, isViewLoaded { refreshButtons() }
            return
        }
        if self.directory != directory { switchDraft(from: self.directory, to: directory) }
        self.entries = entries
        self.directory = directory
        guard isViewLoaded else { return }
        table.reloadData()
        refreshButtons()
        refreshEmptyNote()
    }

    /// Up for a repository read with nothing changed; not before it is read.
    private func refreshEmptyNote() {
        emptyNote.isHidden = directory == nil || !entries.isEmpty
    }
    var showsEmptyNoteForTesting: Bool {
        _ = view
        return !emptyNote.isHidden
    }

    /// Put away what was typed for the project leaving, and bring back what
    /// was typed for the one arriving.
    private func switchDraft(from old: URL?, to new: URL?) {
        guard isViewLoaded else { return }
        let field = commitBar.field
        if let old {
            drafts[old] = field.stringValue.isEmpty ? nil : field.stringValue
        }
        // A field still being typed in keeps the field editor's copy of the
        // text; setting the value underneath it would not reach the screen.
        if field.currentEditor() != nil { field.abortEditing() }
        field.stringValue = new.flatMap { drafts[$0] } ?? ""
    }

    @objc private func rowClicked() { activate(row: table.clickedRow) }

    /// A click on a row, or Return on the row the keys lit.
    private func activate(row: Int) {
        guard let directory, entries.indices.contains(row) else { return }
        onOpenDiff?(entries[row], directory)
    }

    func refreshFonts() {
        guard isViewLoaded else { return }
        commitBar.refreshAppearance()
        emptyNote.font = Theme.uiFont(11)
        table.reloadData()
    }

    // MARK: - Commit and push

    private func refreshButtons() {
        guard isViewLoaded else { return }
        let idle = operation == nil
        commitBar.commitButton.isEnabled = idle && commitIsPossible
        commitBar.commitButton.toolTip = GitPanelViewController.commitHint(
            possible: commitIsPossible, hasChanges: !entries.isEmpty)
        commitBar.pushButton.isEnabled = idle && pushIsPossible
        commitBar.pushButton.badge = (remote?.ahead ?? 0) > 0 ? "\(remote!.ahead)" : ""
        commitBar.pushButton.toolTip = GitPanelViewController.pushHint(ahead: remote?.ahead ?? 0)
        commitBar.needsLayout = true
    }

    /// ⌘↩ and the Commit button: the same rule for both, and a beep for a
    /// shortcut the disabled button would not have taken either.
    private func commitAction() {
        guard let directory, operation == nil, commitIsPossible else {
            NSSound.beep()
            return
        }
        let message = self.message
        let id = begin("Committing", in: directory, locksMessage: true)
        GitService.operationQueue.async { [weak self] in
            let result = GitService.commit(message, in: directory)
            DispatchQueue.main.async {
                guard let self, self.operation?.id == id else { return }
                if result.code == 0 {
                    // The message has been used; it is nobody's draft now.
                    self.drafts[directory] = nil
                    if self.directory == directory { self.commitBar.field.stringValue = "" }
                }
                self.finish(id)
                self.onChanged?(directory)
                if result.code != 0 {
                    self.presentError(title: "Commit failed",
                                      message: result.err.isEmpty ? result.out : result.err)
                }
            }
        }
    }

    /// ⇧⌘↩ and the Push button.
    private func pushAction() {
        guard let directory, operation == nil, pushIsPossible else {
            NSSound.beep()
            return
        }
        let id = begin("Pushing", in: directory, locksMessage: false)
        GitService.operationQueue.async { [weak self] in
            let result = GitService.push(in: directory)
            DispatchQueue.main.async {
                guard let self, self.operation?.id == id else { return }
                self.finish(id)
                self.onChanged?(directory)
                if !result.ok {
                    self.presentError(title: "Push failed", message: result.message)
                }
            }
        }
    }

    /// Put one file back the way it was committed. Confirmed first, then run
    /// on the queue every other Git command here runs on.
    private func discard(_ entry: GitService.Status.Entry, in directory: URL) {
        guard operation == nil else {
            NSSound.beep()
            return
        }
        let removesFile = GitService.discardRemovesFile(entry, in: directory)
        let confirm = confirmDiscard ?? { entry, removesFile in
            Self.discardWarning(for: entry, in: directory, removesFile: removesFile).runModal()
                == .alertFirstButtonReturn
        }
        guard confirm(entry, removesFile) else { return }
        let id = begin("Discarding changes", in: directory, locksMessage: false)
        GitService.operationQueue.async { [weak self] in
            let result = GitService.discard(entry, in: directory)
            DispatchQueue.main.async {
                guard let self, self.operation?.id == id else { return }
                self.finish(id)
                self.onChanged?(directory)
                if !result.ok {
                    self.presentError(title: "Discard changes failed", message: result.message)
                }
            }
        }
    }

    /// The Git panel's own warning, word for word: the same act, asked about
    /// the same way wherever it is started from.
    static func discardWarning(for entry: GitService.Status.Entry, in directory: URL,
                               removesFile: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard changes to “\(entry.path)”?"
        var affected = "File:\n\(directory.appendingPathComponent(entry.path).path)"
        if entry.code.contains("R"), let originalPath = entry.originalPath {
            affected += "\nOriginal path:\n\(directory.appendingPathComponent(originalPath).path)"
        }
        alert.informativeText = "\(affected)\n\n\(GitService.discardConsequence(removesFile: removesFile))"
        alert.addButton(withTitle: "Discard Changes")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    private func begin(_ label: String, in directory: URL, locksMessage: Bool) -> UUID {
        let id = UUID()
        operation = (id, directory, locksMessage)
        // A commit takes the message as it stands; a push leaves it alone.
        if locksMessage { commitBar.field.isEditable = false }
        commitBar.progress.start(label: label)
        refreshButtons()
        return id
    }

    private func finish(_ id: UUID) {
        guard let operation, operation.id == id else { return }
        self.operation = nil
        if operation.locksMessage { commitBar.field.isEditable = true }
        commitBar.progress.stop()
        refreshButtons()
    }

    private func presentError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let window = view.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Regression-test surface

    var entriesForTesting: [GitService.Status.Entry] { entries }
    var commitBarForTesting: ProjectCommitBar {
        _ = view
        return commitBar
    }
    var isBusyForTesting: Bool { operation != nil }
    /// The cell of a row as it stands in the list — the one the pointer is
    /// over, not a fresh copy of it.
    func cellForTesting(_ row: Int) -> GitChangeCell? {
        _ = view
        table.layoutSubtreeIfNeeded()
        guard row >= 0, row < table.numberOfRows else { return nil }
        return table.view(atColumn: 0, row: row, makeIfNecessary: true) as? GitChangeCell
    }
    var hoveredRowForTesting: Int {
        _ = view
        return table.hoveredRow
    }
    /// A click at a point in a row's cell, delivered to the list, where a
    /// real one in a key window arrives.
    func clickListForTesting(atCell row: Int, point: NSPoint) {
        guard let cell = cellForTesting(row), let window = view.window,
              let event = NSEvent.mouseEvent(
                with: .leftMouseDown, location: cell.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        // The list tracks the button until it comes up.
        if let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: event.locationInWindow, modifierFlags: [],
            timestamp: event.timestamp, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0) {
            NSApp.postEvent(up, atStart: false)
        }
        table.mouseDown(with: event)
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true)
    }
    func setHoveredRowForTesting(_ row: Int) {
        _ = view
        table.layoutSubtreeIfNeeded()
        table.setHoveredRowForTesting(row)
    }
    /// Where the commit line starts, measured from the window's top like the
    /// first row below.
    var commitBarTopInsetInWindowForTesting: CGFloat? {
        _ = view
        guard let window = view.window else { return nil }
        let rect = commitBar.convert(commitBar.bounds, to: nil)
        return window.frame.height - rect.maxY
    }
    var rowCountForTesting: Int {
        _ = view
        return table.numberOfRows
    }
    /// Where the first row starts, measured from the window's top, so it can
    /// be held level with the tree in the column beside it.
    var firstRowTopInsetInWindowForTesting: CGFloat? {
        _ = view
        guard table.numberOfRows > 0, let window = view.window else { return nil }
        table.layoutSubtreeIfNeeded()
        let rect = table.convert(table.rect(ofRow: 0), to: nil)
        return window.frame.height - rect.maxY
    }
    /// The name a row draws, which is what the reader picks it out by.
    func rowNameForTesting(_ row: Int) -> String? {
        _ = view
        return (tableView(table, viewFor: nil, row: row) as? GitChangeCell)?.nameForTesting
    }
    /// A click on a row, through the same path a real one takes.
    func clickRowForTesting(_ row: Int) {
        guard let directory, entries.indices.contains(row) else { return }
        onOpenDiff?(entries[row], directory)
    }
}

extension ProjectChangesViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        // The same unit the tree beside it uses, so the two columns line up.
        Theme.treeRowHeight()
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("project-change-row")
        let view = (tableView.makeView(withIdentifier: id, owner: self) as? GitRowView)
            ?? GitRowView()
        view.identifier = id
        view.isActiveFile = isOpen(row)
        return view
    }

    /// The rows on screen keep the frame they were made with until told.
    private func refreshOpenRow() {
        table.enumerateAvailableRowViews { view, row in
            (view as? GitRowView)?.isActiveFile = isOpen(row)
        }
    }
    private func isOpen(_ row: Int) -> Bool {
        openPath != nil && entries.indices.contains(row) && entries[row].path == openPath
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("project-change-cell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GitChangeCell)
            ?? GitChangeCell()
        cell.identifier = id
        let entry = entries[row]
        cell.configure(entry: entry)
        // The same two errands the Git panel's list offers, on the same
        // terms: at the end of the row, and only under the pointer.
        cell.isRowHovered = table.hoveredRow == row
        if let directory {
            cell.onDiscard = { [weak self] in self?.discard(entry, in: directory) }
            cell.onOpenFile = { [weak self] in
                self?.onOpenFile?(directory.appendingPathComponent(entry.path))
            }
        } else {
            // A recycled row must not offer another project's file.
            cell.onDiscard = nil
            cell.onOpenFile = nil
        }
        return cell
    }
}

/// The strip over a project's changes: a one-line message, then Commit and
/// Push. Laid out by hand so a column dragged narrower than the two buttons
/// squeezes the message to nothing rather than breaking a constraint.
final class ProjectCommitBar: NSView {
    /// The height of a project row, so the strip reads as one more of them.
    static let height: CGFloat = 32
    static let inset: CGFloat = 6
    static let gap: CGFloat = 6

    let field = CommitLineField()
    let commitButton = BadgeButton()
    let pushButton = BadgeButton()
    /// The Git panel's progress band, along the strip's lower edge.
    let progress = GitProgressShimmerView()
    private let box = CommitLineBox()
    private let actionDivider = FlatView()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Keep the animated band inside the Changes region even while the
        // project-column divider is moving and the child is being relaid out.
        clipsToBounds = true
        box.addSubview(field)
        commitButton.title = "Commit"
        pushButton.title = "Push"
        commitButton.style = .plain
        pushButton.style = .plain
        progress.isHidden = true
        [box, actionDivider, commitButton, pushButton, progress].forEach(addSubview)
        refreshAppearance()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func refreshAppearance() {
        actionDivider.fillColor = Theme.divider
        field.refreshAppearance()
        commitButton.invalidateIntrinsicContentSize()
        pushButton.invalidateIntrinsicContentSize()
        needsDisplay = true
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.activeTab.setFill()
        bounds.fill()
        Theme.divider.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        let height = BadgeButton.height
        let top = ((bounds.height - height) / 2).rounded()
        // Right to left: Push at the edge, Commit before it, the message in
        // whatever is left — from the region's left edge, top to bottom.
        var x = bounds.width - Self.inset
        for button in [pushButton, commitButton] {
            let width = button.intrinsicContentSize.width
            x -= width
            button.frame = NSRect(x: x, y: top, width: width, height: height)
            x -= Self.gap
        }
        box.frame = NSRect(x: 0, y: 1, width: max(0, x - 1), height: max(0, bounds.height - 2))
        actionDivider.isHidden = box.frame.width == 0
        actionDivider.frame = NSRect(x: box.frame.maxX, y: 1, width: 1, height: box.frame.height)
        progress.frame = NSRect(x: 0, y: bounds.height - 3, width: bounds.width, height: 2)
    }

    var actionDividerForTesting: NSView { actionDivider }
    var messageBoxFrameForTesting: NSRect { box.frame }
    var messageBoxForTesting: NSView { box }
    var progressFrameForTesting: NSRect { progress.frame }
    var clipsProgressForTesting: Bool { clipsToBounds && progress.clipsToBounds }
}

/// The editable part of the strip, up to the divider before Commit.
final class CommitLineBox: NSView {
    /// Where the text starts, the same distance in as the Git panel's box sets
    /// its own (a 4pt inset and the text view's 5pt line padding); the field
    /// editor adds its 2pt to this.
    static let textInset: CGFloat = 7

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard let field = subviews.first else { return }
        // The field fills the box and its cell centres the line: a field sized
        // to its own fitting height is a point shorter than Monaco's line, and
        // AppKit then sets the placeholder lower than the typed text.
        let padding = Self.textInset
        field.frame = NSRect(x: padding, y: 0,
                             width: max(0, bounds.width - padding * 2), height: bounds.height)
    }

    override func mouseDown(with event: NSEvent) {
        // The padding around the text is part of the box: a click there
        // starts typing, as a click on the text would.
        guard let field = subviews.first as? NSTextField else { return }
        window?.makeFirstResponder(field)
    }
}

/// The one-line commit message. The Git panel's box is a text view and hears
/// ⌘↩ in its own `keyDown`; a field's keys go to the window's shared field
/// editor instead, so this one takes them as key equivalents — and only while
/// it is the field being typed in.
final class CommitLineField: NSTextField, NSTextFieldDelegate {
    var onCommitShortcut: (() -> Void)?
    var onPushShortcut: (() -> Void)?
    var onTextChange: (() -> Void)?

    static let placeholder = "Commit message"

    override class var cellClass: AnyClass? {
        get { CenteredTextFieldCell.self }
        set { }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        lineBreakMode = .byClipping
        cell?.usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        setAccessibilityLabel(Self.placeholder)
        delegate = self
        refreshAppearance()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func refreshAppearance() {
        font = Theme.uiFont(11)
        textColor = Theme.foreground
        needsDisplay = true
    }

    /// The hint drawn in the empty field. AppKit's own placeholder sits at the
    /// top of the frame while the field is idle and lower than the typed text
    /// while it is focused; drawn here, it sits where the first character
    /// will, in both.
    private var placeholderText: NSAttributedString {
        NSAttributedString(string: Self.placeholder, attributes: [
            .font: font ?? Theme.uiFont(11), .foregroundColor: Theme.dimText,
        ])
    }

    // Input methods update the field editor before the field sends textDidChange.
    // Redraw the entire hint even when only the first marked glyph changed.
    private var showsPlaceholder: Bool {
        guard let editor = currentEditor() as? NSTextView else { return stringValue.isEmpty }
        return !editor.hasMarkedText() && editor.string.isEmpty
    }

    deinit {
        stopObservingEditor()
    }

    fileprivate func observeEditor(_ editor: NSText) {
        stopObservingEditor()
        guard let storage = (editor as? NSTextView)?.textStorage else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(editorDidEdit(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: storage)
    }

    private func stopObservingEditor() {
        NotificationCenter.default.removeObserver(
            self, name: NSTextStorage.didProcessEditingNotification, object: nil)
    }

    @objc private func editorDidEdit(_ notification: Notification) {
        guard currentEditor() != nil else {
            stopObservingEditor()
            return
        }
        needsDisplay = true
    }

    @discardableResult
    override func abortEditing() -> Bool {
        stopObservingEditor()
        return super.abortEditing()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopObservingEditor() }
    }

    override func textDidEndEditing(_ notification: Notification) {
        stopObservingEditor()
        super.textDidEndEditing(notification)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder, let cell else { return }
        let line = cell.titleRect(forBounds: bounds)
        // The field editor sets its text in from the line's edge by its
        // container's padding.
        let padding = (currentEditor() as? NSTextView)?.textContainer?.lineFragmentPadding
            ?? CenteredTextFieldCell.textPadding
        placeholderText.draw(with: line.insetBy(dx: padding, dy: 0),
                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    var drawsPlaceholderForTesting: Bool { showsPlaceholder }
    /// Where the field editor sits, and the line the text is set on, both in
    /// the field's coordinates — nil when nobody is typing.
    var editorLineForTesting: (editor: NSRect, line: NSRect)? {
        guard let editor = currentEditor(), let cell else { return nil }
        return (editor.convert(editor.bounds, to: self), cell.titleRect(forBounds: bounds))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard currentEditor() != nil, let shortcut = CommitShortcut(event) else {
            return super.performKeyEquivalent(with: event)
        }
        perform(shortcut)
        return true
    }

    /// A window that is not key is never offered key equivalents, and the
    /// field editor, having no binding for ⌘↩, turns it into `noop:` — so the
    /// shortcut is picked up there too rather than lost to a beep.
    func control(_ control: NSControl, textView: NSTextView,
                 doCommandBy selector: Selector) -> Bool {
        guard selector == Selector(("noop:")),
              let event = NSApp.currentEvent, let shortcut = CommitShortcut(event) else {
            return false
        }
        perform(shortcut)
        return true
    }

    private func perform(_ shortcut: CommitShortcut) {
        switch shortcut {
        case .commit: onCommitShortcut?()
        case .push: onPushShortcut?()
        }
    }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        // The hint goes with the first character and comes back with the last.
        needsDisplay = true
        onTextChange?()
    }

    /// Setting the text in code — clearing it after a commit, bringing back
    /// another project's draft — is not an edit, so AppKit says nothing. The
    /// buttons still have to hear about it.
    override var stringValue: String {
        didSet {
            needsDisplay = true
            onTextChange?()
        }
    }
}

/// A text cell that sets its one line in the middle of its frame — typing,
/// selecting and at rest alike — where AppKit's own starts at the top.
final class CenteredTextFieldCell: NSTextFieldCell {
    /// Where the field editor starts its text inside the line, which is where
    /// the text at rest (and the placeholder) must start too.
    static let textPadding: CGFloat = 2

    /// At rest the cell draws the text itself, in the line `titleRect` gives:
    /// AppKit's own drawing ignores it and set a draft at the top of the box.
    /// While typing, the field editor draws it, and the cell draws nothing.
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard (controlView as? NSTextField)?.currentEditor() == nil, !stringValue.isEmpty else {
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        NSAttributedString(string: stringValue, attributes: [
            .font: font ?? Theme.uiFont(11),
            .foregroundColor: textColor ?? Theme.foreground,
            .paragraphStyle: paragraph,
        ]).draw(with: titleRect(forBounds: cellFrame).insetBy(dx: Self.textPadding, dy: 0),
                options: [.usesLineFragmentOrigin])
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        centred(super.titleRect(forBounds: rect), in: rect)
    }

    /// What AppKit lays the field editor out in again when the field changes
    /// size while it is being typed in — the box narrowing as Push gains its
    /// count after a commit, or the column being dragged. Left alone, that
    /// put the caret at the top of the strip, above the text's line.
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        centred(super.drawingRect(forBounds: rect), in: rect)
    }

    private func centred(_ natural: NSRect, in rect: NSRect) -> NSRect {
        let resolvedFont = font ?? Theme.uiFont(11)
        let height = min(natural.height,
                         max(cellSize(forBounds: rect).height,
                             ceil(SidebarCellDrawing.lineHeight(for: resolvedFont))))
        let baseline = SidebarCellDrawing.centeredBaseline(for: resolvedFont, in: natural)
        let idealY = ((baseline - SidebarCellDrawing.baselineOffset(for: resolvedFont)) * 2).rounded() / 2
        let y = min(max(natural.minY, idealY), max(natural.minY, natural.maxY - height))
        return NSRect(x: natural.minX, y: y, width: natural.width, height: height)
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                       delegate: Any?, event: NSEvent?) {
        (controlView as? CommitLineField)?.observeEditor(textObj)
        super.edit(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj,
                   delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText,
                         delegate: Any?, start selStart: Int, length selLength: Int) {
        (controlView as? CommitLineField)?.observeEditor(textObj)
        super.select(withFrame: titleRect(forBounds: rect), in: controlView, editor: textObj,
                     delegate: delegate, start: selStart, length: selLength)
    }
}
