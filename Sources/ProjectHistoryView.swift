import AppKit

/// Fixed above the scroll view so the title stays visible while paging through commits.
private final class HistoryHeading: NSView {
    static let title = "Commit History"
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panelBackground.setFill()
        bounds.fill()
        Theme.divider.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        SidebarCellDrawing.image(Theme.symbol("clock.arrow.circlepath", pointSize: 12),
                                 tint: Theme.dimText,
                                 in: NSRect(x: 8, y: bounds.midY - 7, width: 14, height: 14))
        let rect = NSRect(x: 27, y: 0, width: max(0, bounds.width - 35), height: bounds.height)
        let font = Theme.uiFont(12)
        let width = (Self.title as NSString).size(withAttributes: [.font: font]).width
        SidebarCellDrawing.text(width <= rect.width ? Self.title : "History",
                                font: font, color: Theme.foreground, in: rect)
    }
}

/// The current branch's commits, under the changes of the same project.
///
/// One line per commit, its files underneath when it is opened — the rows the
/// Git panel's History tab draws. That tab is the whole repository, every
/// branch on its graph; this is only the branch checked out: HEAD and what is
/// behind it, merged-in work included.
///
/// What is behind it includes the branch it was started from. Where that
/// branch can be told (`GitService.branchBase`), a rule naming it sits above
/// the first of its commits, and its commits are drawn a step back — the
/// branch's own work is what reads.
final class ProjectHistoryViewController: NSViewController {
    /// A file inside a commit was clicked: show that commit's diff for it.
    var onOpenCommitDiff: ((GitService.Commit, GitService.CommitFile, URL) -> Void)?
    /// Open the current working-tree file from the row's trailing button.
    var onOpenFile: ((URL) -> Void)?
    /// The sidebar can hand its shared selection to this commit without
    /// changing what a click does to the commit's expanded files.
    var onSelectCommit: ((String) -> Void)?
    var selectedCommit: String? {
        didSet {
            guard selectedCommit != oldValue else { return }
            if selectedCommit != nil { pendingOpenFileReveal = nil }
            refreshOpenRow()
        }
    }

    /// A commit, or one of its files while the commit is open.
    private enum Row {
        case commit(GitService.Commit)
        case file(GitService.CommitFile, commit: GitService.Commit)
        /// The rule above the first commit the branch was started on.
        case base(String)
    }

    private let heading = HistoryHeading()
    private let table = GitTableView()
    private var directory: URL?
    /// A commit's file whose diff the open tab shows, by the commit's short
    /// hash: bringing its tab forward opens the commit and reveals its row.
    struct OpenFile: Equatable {
        var commit: String
        var path: String
    }
    var openFile: OpenFile? {
        didSet {
            pendingOpenFileReveal = openFile
            if openFile != nil { selectedCommit = nil }
            revealOpenFile()
            refreshOpenRow()
        }
    }
    /// A tab can come forward before its commit or file list has loaded.
    /// Consumed once revealed, so later refreshes preserve manual folding.
    private var pendingOpenFileReveal: OpenFile?
    /// Where the open file's row is, while its commit is open.
    var openRowIndex: Int? { rows.indices.first(where: isOpen) }
    private func isOpen(_ row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        switch rows[row] {
        case .commit(let commit): return selectedCommit == commit.shortHash
        case .file(let file, let commit):
            guard selectedCommit == nil, let openFile else { return false }
            return commit.shortHash == openFile.commit && file.path == openFile.path
        case .base: return false
        }
    }
    var openRowTable: NSTableView { table }

    /// The rows on screen keep the frame they were made with until told.
    private func refreshOpenRow() {
        table.enumerateAvailableRowViews { view, row in
            (view as? GitRowView)?.isActiveFile = isOpen(row)
        }
    }
    /// What the list was built for: the commit it ends at and where the
    /// upstream sits behind it. Those are what the rows show — the commits
    /// themselves, and the ↑ on the ones not pushed yet — so the log is read
    /// again exactly when one of them moves, and left alone through the saves
    /// and refreshes that move neither.
    /// Nil until a Git refresh has said where the project stands — which is
    /// what the first read waits for.
    private var state: State?
    struct State: Equatable {
        var head = ""
        var ahead = 0
        var hasUpstream = false
        /// The branch checked out. A new branch at the same commit has a
        /// different base, and its copy on a remote is drawn as the remote.
        var branch = ""
    }
    private var commits: [GitService.Commit] = []
    /// Short hashes not yet on the upstream branch — drawn with an ↑, as in
    /// the Git panel.
    private var unpushed: Set<String> = []
    private var expanded: Set<String> = []
    private var files: [String: [GitService.CommitFile]] = [:]
    private var loadingFiles: Set<String> = []
    /// The branch this one was started from, when it can be told.
    private var baseName: String?
    /// Full IDs of the listed commits that came with that branch.
    private var inherited: Set<String> = []
    /// Branches whose base's commits are folded away under the rule, by
    /// project and branch: a choice about that branch's list, kept while
    /// Puzzle runs, in every window.
    private static var foldedBranches: Set<String> = []
    private var foldKey: String? {
        guard let directory, let branch = state?.branch, !branch.isEmpty else { return nil }
        return directory.path + "\n" + branch
    }
    /// The base's commits are folded away under the rule.
    private var isBaseFolded: Bool { foldKey.map(Self.foldedBranches.contains) ?? false }
    private var rows: [Row] = []
    private var loading = false
    /// Said once the log has been read and has nothing, as in a repository
    /// with no commit yet — not while it is still being read.
    private let emptyNote = ProjectChangesViewController.makeEmptyNote("No commits yet")
    /// Something moved while a read was already running. The reply in flight
    /// speaks for the state before it, so another read has to follow — without
    /// this the list sat one commit behind until the next thing moved.
    private var loadAgain = false

    override func loadView() {
        let root = FlatView()
        root.fillColor = Theme.panelBackground

        heading.translatesAutoresizingMaskIntoConstraints = false
        heading.setAccessibilityElement(true)
        heading.setAccessibilityRole(.staticText)
        heading.setAccessibilityLabel(HistoryHeading.title)
        root.addSubview(heading)

        table.headerView = nil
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
        table.onActivateRow = { [weak self] row in self?.act(on: row) }
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("commit"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        let scroll = NSScrollView()
        // No padding above the first commit or below the last: the list runs
        // from the line over it to the panel's foot.
        PuzzleScroller.adopt(scroll)
        scroll.documentView = table
        // Reaching the end asks for the next page.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.panelBackground
        scroll.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(scroll)
        root.addSubview(emptyNote)
        NSLayoutConstraint.activate(ProjectChangesViewController.placeEmptyNote(
            emptyNote, over: scroll, padding: 0))
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            heading.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            heading.heightAnchor.constraint(equalToConstant: ProjectRowView.height),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        finishOpenFileReveal()
    }

    /// Point the list at a project and at where that project stands. Called
    /// with every Git refresh; the log is only re-read when something the
    /// rows show has actually moved — a commit, or a push.
    func setSource(directory: URL?, state: State) {
        guard directory != self.directory || state != self.state else { return }
        prepare(for: directory)
        self.state = state
        refreshEmptyNote()
        // No commit to read from: not a repository.
        guard let directory, !state.head.isEmpty else { return }
        load(directory)
    }

    /// Empty the list for a project whose state is not known yet, without
    /// reading anything: the refresh that follows says where it stands, and
    /// reading now only to read again then cost every project switch a
    /// second `git log`.
    func prepare(for directory: URL?) {
        guard directory != self.directory else { return }
        table.cancelCommitPress()
        self.directory = directory
        state = nil
        // Another project's commits must not sit here while its own load is
        // still running, and its depth is not this one's.
        limit = Self.pageSize
        hasMore = true
        commits = []
        unpushed = []
        expanded = []
        selectedCommit = nil
        openFile = nil
        files = [:]
        loadingFiles = []
        baseName = nil
        inherited = []
        rebuildRows()
    }

    /// A fetch moved a remote-tracking branch. The rows carry the branch
    /// labels of the commits they show, the remote ones included, so it reads
    /// again — though neither HEAD nor what is unpushed moved, which is all
    /// `setSource` watches.
    func remoteRefsMoved(in directory: URL) {
        guard directory == self.directory, let state, !state.head.isEmpty else { return }
        load(directory)
    }

    /// How many times the log has been read, for a test to count them.
    private(set) var loadCountForTesting = 0

    private func load(_ directory: URL) {
        guard !loading else {
            loadAgain = true
            return
        }
        loading = true
        refreshEmptyNote()
        loadCountForTesting += 1
        // Read on the main thread, where it is set; the queue below only uses
        // the number.
        let wanted = limit
        GitService.workQueue.async { [weak self] in
            let log = GitService.log(in: directory, limit: wanted, allBranches: false)
            let pending = GitService.unpushedHashes(in: directory)
            let base = GitService.branchBase(in: directory)
            // Only what is listed is kept, not every commit the branch has.
            let inherited = base.map { base in
                Set(log.map(\.graphID).filter { !base.ownCommits.contains($0) })
            } ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                self.refreshEmptyNote()
                defer {
                    if self.loadAgain, let current = self.directory {
                        self.loadAgain = false
                        self.load(current)
                    }
                }
                guard self.directory == directory else { return }
                self.commits = log
                self.hasMore = log.count >= wanted
                self.unpushed = pending
                self.baseName = base?.name
                self.inherited = inherited
                // A commit that is no longer listed cannot stay open.
                let listed = Set(log.map(\.shortHash))
                self.expanded.formIntersection(listed)
                self.files = self.files.filter { listed.contains($0.key) }
                self.loadingFiles.formIntersection(listed)
                self.rebuildRows()
                self.revealOpenFile()
            }
        }
    }

    /// Read in pages: a project's history is unbounded, and a list that holds
    /// the first forty commits and stops has no way to say so. Another page is
    /// read when the reader reaches the end of this one.
    static var pageSize = 200
    private var limit = pageSize
    /// False once Git has fewer commits left than the page asked for.
    private var hasMore = true

    /// Another page once the end of this one is in view. Re-read from the top
    /// rather than appended: one `git log` for the deeper list is simpler than
    /// stitching pages together, and it cannot disagree with itself.
    @objc private func scrolled() {
        // Folded, the list ends at the rule: what a deeper page would bring
        // is the base's, and would only be folded away too.
        guard hasMore, !loading, let directory, !(isBaseFolded && !inherited.isEmpty),
              let clip = table.enclosingScrollView?.contentView else { return }
        let remaining = table.bounds.height - clip.bounds.maxY
        guard remaining < clip.bounds.height else { return }
        limit += Self.pageSize
        load(directory)
    }

    private func rebuildRows() {
        var built: [Row] = []
        var ruled = false
        let folded = isBaseFolded
        for commit in commits {
            // Topological order puts the branch's own commits first, but a
            // merge from the base can bring its commits up among them: the
            // rule goes above the first, and each one is drawn back on its own
            // — or, folded, left out on its own.
            let isInherited = baseName != nil && inherited.contains(commit.graphID)
            if isInherited, !ruled, let baseName {
                built.append(.base(baseName))
                ruled = true
            }
            if isInherited && folded { continue }
            built.append(.commit(commit))
            guard expanded.contains(commit.shortHash) else { continue }
            for file in files[commit.shortHash] ?? [] {
                built.append(.file(file, commit: commit))
            }
        }
        rows = built
        refreshEmptyNote()
        guard isViewLoaded else { return }
        table.reloadData()
    }

    /// Up once a project's state is known and its log read with nothing in
    /// it; down while anything is still being read.
    private func refreshEmptyNote() {
        emptyNote.isHidden = state == nil || loading || !rows.isEmpty
    }
    var showsEmptyNoteForTesting: Bool {
        _ = view
        return !emptyNote.isHidden
    }

    private func isUnpushed(_ shortHash: String) -> Bool {
        // `git log` and `rev-list` can abbreviate to different lengths, so
        // match on prefix rather than requiring the strings to be equal.
        unpushed.contains { $0.hasPrefix(shortHash) || shortHash.hasPrefix($0) }
    }

    @objc private func rowClicked() { act(on: table.clickedRow) }

    private func act(on row: Int) {
        guard let directory, rows.indices.contains(row) else { return }
        switch rows[row] {
        case .commit(let commit):
            if let onSelectCommit {
                onSelectCommit(commit.shortHash)
            } else {
                let from = selectionRect()
                openFile = nil
                selectedCommit = commit.shortHash
                table.layoutSubtreeIfNeeded()
                let target = openRowIndex
                RowFrameFlight.fly(in: view, from: from, to: selectionRect(),
                                   landingOn: target.flatMap {
                    table.rowView(atRow: $0, makeIfNecessary: false) as? FlatRowView
                })
            }
            toggle(commit, in: directory)
        case .file(let file, let commit):
            onOpenCommitDiff?(commit, file, directory)
        case .base:
            toggleBaseFold()
        }
    }

    private func selectionRect() -> NSRect? {
        guard let index = openRowIndex else { return nil }
        return table.convert(FlatRowView.frameRect(in: table.rect(ofRow: index)), to: view)
    }

    /// The rule folds the base's commits away, and brings them back.
    private func toggleBaseFold() {
        guard let foldKey else { return }
        if Self.foldedBranches.remove(foldKey) == nil { Self.foldedBranches.insert(foldKey) }
        if isBaseFolded, let target = pendingOpenFileReveal,
           commits.contains(where: { $0.shortHash == target.commit && inherited.contains($0.graphID) }) {
            pendingOpenFileReveal = nil
        }
        rebuildRows()
        // Unfolded at the end of what is read, the next page may be due.
        if !isBaseFolded { scrolled() }
    }

    private func toggle(_ commit: GitService.Commit, in directory: URL) {
        let hash = commit.shortHash
        if expanded.contains(hash) {
            expanded.remove(hash)
            if pendingOpenFileReveal?.commit == hash { pendingOpenFileReveal = nil }
            rebuildRows()
            return
        }
        expand(commit, in: directory)
    }

    /// Reveal only the tab's containing commit, leaving every other commit's
    /// expansion state alone. A folded base is another ancestor to open.
    private func revealOpenFile() {
        guard let target = pendingOpenFileReveal, target == openFile,
              let directory, let commit = commits.first(where: { $0.shortHash == target.commit })
        else { return }
        if inherited.contains(commit.graphID), isBaseFolded, let foldKey {
            Self.foldedBranches.remove(foldKey)
            rebuildRows()
        }
        expand(commit, in: directory)
        finishOpenFileReveal()
    }

    private func finishOpenFileReveal() {
        guard isViewLoaded, let target = pendingOpenFileReveal, target == openFile,
              selectedCommit == nil, expanded.contains(target.commit), let row = openRowIndex
        else { return }
        pendingOpenFileReveal = nil
        table.enclosingScrollView?.layoutSubtreeIfNeeded()
        table.scrollRowToVisible(row)
        refreshOpenRow()
    }

    private func expand(_ commit: GitService.Commit, in directory: URL) {
        let hash = commit.shortHash
        let inserted = expanded.insert(hash).inserted
        if inserted { rebuildRows() }
        if files[hash] != nil {
            finishOpenFileReveal()
            return
        }
        // An already-loading commit need not spawn a second `git show`.
        guard loadingFiles.insert(hash).inserted else { return }
        // `git show` on a large commit is not instant.
        GitService.workQueue.async { [weak self] in
            let found = GitService.files(inCommit: hash, in: directory)
            DispatchQueue.main.async {
                guard let self, self.directory == directory else { return }
                self.loadingFiles.remove(hash)
                guard self.commits.contains(where: { $0.shortHash == hash }) else { return }
                self.files[hash] = found
                guard self.expanded.contains(hash) else { return }
                self.rebuildRows()
                self.finishOpenFileReveal()
            }
        }
    }

    func refreshFonts() {
        guard isViewLoaded else { return }
        heading.needsDisplay = true
        (view as? FlatView)?.fillColor = Theme.panelBackground
        table.backgroundColor = Theme.panelBackground
        table.enclosingScrollView?.backgroundColor = Theme.panelBackground
        emptyNote.font = Theme.uiFont(11)
        table.reloadData()
    }

    // MARK: - Regression-test surface

    var headingForTesting: NSView { heading }

    var rowCountForTesting: Int {
        _ = view
        return table.numberOfRows
    }
    var commitSubjectsForTesting: [String] {
        rows.compactMap { if case .commit(let c) = $0 { return c.subject } else { return nil } }
    }
    /// The commits drawn with the ↑ that says they are not pushed yet.
    var unpushedSubjectsForTesting: [String] {
        rows.compactMap {
            guard case .commit(let commit) = $0,
                  isUnpushed(commit.shortHash) else { return nil }
            return commit.subject
        }
    }
    /// The branch named on the rule, and the commits drawn back under it.
    var baseNameForTesting: String? {
        rows.lazy.compactMap { if case .base(let name) = $0 { return name } else { return nil } }
            .first
    }
    var isBaseFoldedForTesting: Bool { isBaseFolded }
    /// A key pressed in the list, and the row the keys have lit.
    func pressKeyForTesting(_ keyCode: UInt16) { table.pressKeyForTesting(keyCode) }
    var litRowForTesting: Int { table.hoveredRow }
    func refreshHoverForTesting() { table.refreshHoverState() }
    static func unfoldAllForTesting() { foldedBranches.removeAll() }
    var inheritedSubjectsForTesting: [String] {
        rows.compactMap {
            guard case .commit(let commit) = $0, inherited.contains(commit.graphID) else {
                return nil
            }
            return commit.subject
        }
    }
    /// Every row as the reader meets it: a commit's subject, a file's path,
    /// or the rule as `— base`.
    var rowOutlineForTesting: [String] {
        rows.map {
            switch $0 {
            case .commit(let commit): return commit.subject
            case .file(let file, _): return file.path
            case .base(let name): return "— \(name)"
            }
        }
    }
    var fileRowsForTesting: [String] {
        rows.compactMap { if case .file(let f, _) = $0 { return f.path } else { return nil } }
    }
    /// The subject a row draws, which is what the reader picks it out by.
    func rowSubjectForTesting(_ row: Int) -> String? {
        _ = view
        return (tableView(table, viewFor: nil, row: row) as? GitCommitCell)?.subjectForTesting
    }
    /// The cell a row builds, as it is drawn.
    func rowCellForTesting(_ row: Int) -> GitCommitCell? {
        _ = view
        return tableView(table, viewFor: nil, row: row) as? GitCommitCell
    }
    func baseCellForTesting(_ row: Int) -> GitBranchBaseCell? {
        _ = view
        return tableView(table, viewFor: nil, row: row) as? GitBranchBaseCell
    }
    func fileCellForTesting(_ row: Int) -> GitHistoryFileCell? {
        _ = view
        table.layoutSubtreeIfNeeded()
        guard row >= 0, row < table.numberOfRows else { return nil }
        return table.view(atColumn: 0, row: row, makeIfNecessary: true) as? GitHistoryFileCell
    }
    /// How deep the list has read so far.
    var limitForTesting: Int { limit }
    /// Put the end of the list in view, the way scrolling to the bottom does.
    func scrollToEndForTesting() {
        _ = view
        table.enclosingScrollView?.layoutSubtreeIfNeeded()
        table.scrollToEndOfDocument(nil)
        scrolled()
    }
    /// The room a row is given.
    func rowHeightForTesting(_ row: Int) -> CGFloat {
        _ = view
        return tableView(table, heightOfRow: row)
    }
    /// A click on a row, through the same path a real one takes.
    func clickRowForTesting(_ row: Int) { act(on: row) }
    /// The row as the list draws it, laid out and ready to be rendered.
    func rowViewForTesting(_ row: Int) -> GitRowView? {
        _ = view
        table.layoutSubtreeIfNeeded()
        guard row >= 0, row < table.numberOfRows else { return nil }
        return table.rowView(atRow: row, makeIfNecessary: true) as? GitRowView
    }
    func setHoveredRowForTesting(_ row: Int) {
        _ = view
        table.setHoveredRowForTesting(row)
    }
    /// Wait for a load already in flight, the way a test has to.
    func settleForTesting(timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while loading || loadAgain || commits.isEmpty, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }
}

extension ProjectHistoryViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        // One line a row, commits and their files alike: message, name and
        // time fit the column without the id.
        Theme.treeRowHeight()
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("project-history-row")
        let view = (tableView.makeView(withIdentifier: id, owner: self) as? GitRowView)
            ?? GitRowView()
        view.identifier = id
        // A recycled row must not bring the pointer, or the stripe, of the
        // place it was last used — nor, from the rule, its inertness.
        // The rule is not read across as a row; it lights under the pointer
        // like one, since a click folds the base.
        view.isHovered = table.hoveredRow == row
        view.isActiveFile = isOpen(row)
        if rows.indices.contains(row), case .base = rows[row] {
            view.isStriped = false
        } else {
            view.isStriped = row % 2 == 1
        }
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .commit(let commit):
            let id = NSUserInterfaceItemIdentifier("project-history-commit")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GitCommitCell)
                ?? GitCommitCell()
            cell.identifier = id
            cell.configure(commit: commit, pending: isUnpushed(commit.shortHash),
                           showsID: false, inherited: inherited.contains(commit.graphID),
                           currentBranch: state?.branch)
            return cell
        case .base(let name):
            let id = NSUserInterfaceItemIdentifier("project-history-base")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GitBranchBaseCell)
                ?? GitBranchBaseCell()
            cell.identifier = id
            cell.configure(base: name, folded: isBaseFolded)
            return cell
        case .file(let file, _):
            let id = NSUserInterfaceItemIdentifier("project-history-file")
            let cell = (tableView.makeView(withIdentifier: id, owner: self)
                        as? GitHistoryFileCell) ?? GitHistoryFileCell()
            cell.identifier = id
            let directory = self.directory
            cell.configure(file: file, directory: directory) { [weak self] url in
                guard let self, self.directory == directory else { return }
                self.onOpenFile?(url)
            }
            cell.isRowHovered = table.hoveredRow == row
            return cell
        }
    }
}
