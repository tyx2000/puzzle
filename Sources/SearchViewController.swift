import AppKit

/// Project-wide content search, grouped by file like Zed: each file is a header
/// row (name + folder) with its matching lines beneath. Clicking a file opens it;
/// clicking a line opens it at that line.
final class SearchViewController: NSViewController {
    var onOpenResult: ((URL, Int) -> Void)?
    var onOpenFile: ((URL) -> Void)?
    /// Files a replace — or undoing one — wrote, for what follows a save:
    /// blame, the Git panel, settings.json.
    var onFilesReplaced: (([URL]) -> Void)?

    private var directory: URL?
    private let searchField = SearchInputView()
    private let summaryLabel = NSTextField(labelWithString: "")
    /// "Undo", after the summary of a replace: takes back every file the last
    /// replace changed, where each file's own ⌘Z would take them one by one —
    /// and cannot at all once a file nobody opened has left memory.
    private let undoReplaceButton = NSButton()
    private var summaryRow: NSStackView!
    /// Fills the empty result area: what this panel searches, and what the
    /// three cryptic toggles above it mean.
    private let placeholderLabel = NSTextField(labelWithString: "")
    private let outline = SearchOutlineView()
    /// The second row: what each match becomes. Closed until the chevron
    /// beside the query opens it, as in the find bar — most searches never
    /// replace, and the panel should not give up a row until asked.
    private let replaceToggle = NSButton()
    private let replaceField = SearchInputView()
    private let replaceAllButton = BadgeButton()
    private let replaceRow = NSView()
    private var summaryBelowQuery: NSLayoutConstraint!
    private var summaryBelowReplace: NSLayoutConstraint!
    /// What the rows on screen were found with. The replacement each row
    /// previews, and the text a replace writes, are worked out with this
    /// rather than with whatever the query field says now.
    private var resultQuery: (query: String, options: SearchOptions)? {
        didSet { resultMatcher = resultQuery.flatMap { SearchMatcher(query: $0.query, options: $0.options) } }
    }
    private var resultMatcher: SearchMatcher?
    /// What the last replace did, said in the summary until the query changes.
    private var replaceReport: String?
    /// The last replace, for the summary's Undo.
    private var lastReplace: [ProjectReplace.FileChange] = []
    /// Writes what a replace changed, by the rule leaving a tab writes by: a
    /// file that changed on disk underneath an edit is not overwritten.
    private let saver = DocumentSaveCoordinator()
    private var searchWork: DispatchWorkItem?
    /// Cancels the query that is already running, which the work item cannot.
    private var searchToken: CancellationToken?
    /// Cancellation alone is not an identity check: an old task can finish
    /// after `searchWork` already points at a newer, non-cancelled task.
    private var searchGeneration = 0

    struct Hit {
        let line: Int
        let preview: String
        let matchRange: NSRange?   // range of the needle inside `preview`
    }
    final class FileGroup {
        let url: URL
        let relative: String
        var hits: [Hit]
        init(url: URL, relative: String, hits: [Hit]) {
            self.url = url; self.relative = relative; self.hits = hits
        }
        var folder: String {
            let dir = (relative as NSString).deletingLastPathComponent
            return dir.isEmpty ? "" : dir
        }
        var name: String { (relative as NSString).lastPathComponent }
    }
    private var groups: [FileGroup] = []
    /// Stands in for a row that has gone away between AppKit asking how many
    /// there are and which one. Never part of the results, so AppKit cannot
    /// walk into it.
    private let staleRow = NSObject()

    func setDirectory(_ url: URL?) {
        guard directory != url else { return }
        directory = url
        replaceReport = nil
        lastReplace = []
        undoReplaceButton.isHidden = true
        cancelSearch()
        groups.removeAll()
        hitRowCache.removeAll()
        if isViewLoaded {
            outline.reloadData()
            summaryLabel.stringValue = ""
            updatePlaceholder(query: "", matches: nil)
        }
    }

    override func loadView() {
        let container = FlatView()
        container.fillColor = Theme.panelBackground

        searchField.placeholder = "Search project…"
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.onChange = { [weak self] _, _ in self?.queryChanged() }
        searchField.onSubmit = { [weak self] _, _ in self?.queryChanged() }

        replaceToggle.image = Self.disclosureImage(open: false)
        replaceToggle.isBordered = false
        replaceToggle.bezelStyle = .regularSquare
        replaceToggle.contentTintColor = Theme.dimText
        replaceToggle.toolTip = "Replace"
        replaceToggle.setAccessibilityLabel("Toggle replace")
        replaceToggle.target = self
        replaceToggle.action = #selector(toggleReplace)
        replaceToggle.translatesAutoresizingMaskIntoConstraints = false

        replaceField.placeholder = "Replace with…"
        replaceField.showsOptions = false
        replaceField.translatesAutoresizingMaskIntoConstraints = false
        replaceField.onChange = { [weak self] _, _ in self?.replacementChanged() }
        replaceField.onCancel = { [weak self] in self?.setReplaceVisible(false) }

        replaceAllButton.title = "Replace All"
        replaceAllButton.toolTip = "Replace every match in every file listed"
        replaceAllButton.onClick = { [weak self] in self?.replaceEverything() }
        replaceAllButton.translatesAutoresizingMaskIntoConstraints = false
        replaceAllButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        replaceRow.translatesAutoresizingMaskIntoConstraints = false
        replaceRow.isHidden = true
        replaceRow.addSubview(replaceField)
        replaceRow.addSubview(replaceAllButton)

        summaryLabel.font = Theme.uiFont(10.5)
        summaryLabel.textColor = Theme.dimText
        summaryLabel.alignment = .center
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        undoReplaceButton.isBordered = false
        undoReplaceButton.bezelStyle = .regularSquare
        undoReplaceButton.attributedTitle = Self.undoTitle()
        undoReplaceButton.toolTip = "Undo the last replace in every file it changed"
        undoReplaceButton.target = self
        undoReplaceButton.action = #selector(undoLastReplace)
        undoReplaceButton.isHidden = true
        undoReplaceButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        // The two sit together in the middle; a stack collapses the button's
        // room while it is hidden.
        summaryRow = NSStackView(views: [summaryLabel, undoReplaceButton])
        summaryRow.orientation = .horizontal
        summaryRow.spacing = 6
        summaryRow.alignment = .centerY
        summaryRow.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hit"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowSizeStyle = .custom
        outline.backgroundColor = Theme.panelBackground
        outline.indentationPerLevel = 12
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(rowClicked)
        outline.usesAlternatingRowBackgroundColors = false

        let scroll = NSScrollView()
        PuzzleScroller.adopt(scroll)
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.panelBackground
        scroll.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(replaceToggle)
        container.addSubview(searchField)
        container.addSubview(replaceRow)
        placeholderLabel.font = Theme.uiFont(11)
        placeholderLabel.textColor = Theme.dimText
        placeholderLabel.alignment = .center
        placeholderLabel.maximumNumberOfLines = 0
        placeholderLabel.lineBreakMode = .byWordWrapping
        // It wraps to the panel's width rather than setting it: unwrapped, it
        // asks for over 20000pt, which widened the panel and the window with it.
        placeholderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(summaryRow)
        container.addSubview(scroll)
        // Over the results, not under them: the list draws its background,
        // and a hint added before it — "No matches for …" — was drawn over
        // and never seen.
        container.addSubview(placeholderLabel)
        defer { updatePlaceholder(query: "", matches: nil) }
        summaryBelowQuery = summaryRow.topAnchor.constraint(
            equalTo: searchField.bottomAnchor, constant: 6)
        summaryBelowReplace = summaryRow.topAnchor.constraint(
            equalTo: replaceRow.bottomAnchor, constant: 6)
        NSLayoutConstraint.activate([
            replaceToggle.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            replaceToggle.widthAnchor.constraint(equalToConstant: 18),
            // Centred on the query, as the find bar's is.
            replaceToggle.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            searchField.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: replaceToggle.trailingAnchor, constant: 2),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),

            replaceRow.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            replaceRow.leadingAnchor.constraint(equalTo: searchField.leadingAnchor),
            replaceRow.trailingAnchor.constraint(equalTo: searchField.trailingAnchor),
            replaceRow.heightAnchor.constraint(equalToConstant: 30),
            replaceField.leadingAnchor.constraint(equalTo: replaceRow.leadingAnchor),
            replaceField.centerYAnchor.constraint(equalTo: replaceRow.centerYAnchor),
            replaceField.trailingAnchor.constraint(
                equalTo: replaceAllButton.leadingAnchor, constant: -6),
            replaceAllButton.trailingAnchor.constraint(equalTo: replaceRow.trailingAnchor),
            replaceAllButton.centerYAnchor.constraint(equalTo: replaceRow.centerYAnchor),
            replaceAllButton.heightAnchor.constraint(equalToConstant: BadgeButton.height),

            summaryBelowQuery,
            summaryRow.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            summaryRow.leadingAnchor.constraint(
                greaterThanOrEqualTo: container.leadingAnchor, constant: 8),
            summaryRow.trailingAnchor.constraint(
                lessThanOrEqualTo: container.trailingAnchor, constant: -8),
            // The row is as tall as the label alone, so the results do not
            // move down when Undo appears beside it.
            summaryRow.heightAnchor.constraint(equalTo: summaryLabel.heightAnchor),
            undoReplaceButton.heightAnchor.constraint(equalTo: summaryLabel.heightAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: summaryRow.bottomAnchor, constant: 40),
            placeholderLabel.leadingAnchor.constraint(
                equalTo: container.leadingAnchor, constant: 24),
            placeholderLabel.trailingAnchor.constraint(
                equalTo: container.trailingAnchor, constant: -24),

            scroll.topAnchor.constraint(equalTo: summaryRow.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        self.view = container
    }

    func focusSearchField() { searchField.focus() }

    // MARK: - Replace

    private static func disclosureImage(open: Bool) -> NSImage? {
        NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right",
                accessibilityDescription: "Toggle replace")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
    }

    @objc private func toggleReplace() {
        setReplaceVisible(replaceRow.isHidden)
    }

    func setReplaceVisible(_ visible: Bool, focus: Bool = true) {
        guard replaceRow.isHidden == visible else { return }
        replaceRow.isHidden = !visible
        summaryBelowQuery.isActive = !visible
        summaryBelowReplace.isActive = visible
        replaceToggle.image = Self.disclosureImage(open: visible)
        outline.offersRowActions = visible
        refreshRows()
        if focus { visible ? replaceField.focus() : searchField.focus() }
    }

    /// What the rows preview a match turning into: nothing while the replace
    /// row is closed, so a search that is only a search looks as it always has.
    private var shownReplacement: String? {
        replaceRow.isHidden ? nil : replaceField.stringValue
    }

    private func replacementChanged() { refreshRows() }

    /// Draw the rows again where they are. Their structure has not changed,
    /// so the folding of each file is left as the user set it.
    private func refreshRows() {
        replaceAllButton.isEnabled = !groups.isEmpty
        guard outline.numberOfRows > 0 else { return }
        outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows),
                           columnIndexes: IndexSet(integer: 0))
    }

    /// The text `hit`'s match becomes, worked out on the preview line, so a
    /// regular expression's `$1` shows what it will really write.
    private func previewReplacement(for hit: Hit) -> String? {
        guard let template = shownReplacement, let matcher = resultMatcher,
              let match = matcher.firstMatch(in: hit.preview),
              hit.matchRange == match.range else { return nil }
        return matcher.replacement(for: match, in: hit.preview, template: template)
    }

    /// The query the rows were found with, and the replacement as typed.
    private var replaceRequest: ProjectReplace.Request? {
        guard let resultQuery, let template = shownReplacement else { return nil }
        return ProjectReplace.Request(query: resultQuery.query, options: resultQuery.options,
                                      template: template)
    }

    private func replace(hit: Hit, in group: FileGroup) {
        guard let request = replaceRequest else { return }
        finish(ProjectReplace.replace(line: hit.line, preview: hit.preview, in: group.url,
                                      request, save: write))
    }

    private func replaceAll(in group: FileGroup) {
        guard let request = replaceRequest else { return }
        finish(ProjectReplace.replaceAll(in: [group.url], request, save: write))
    }

    /// Every match in every file listed. Not asked about first: the summary's
    /// Undo takes it back, file by file.
    private func replaceEverything() {
        guard let request = replaceRequest, !groups.isEmpty else { return }
        finish(ProjectReplace.replaceAll(in: groups.map(\.url), request, save: write))
    }

    @objc private func undoLastReplace() {
        let changes = lastReplace
        guard !changes.isEmpty else { return }
        finish(ProjectReplace.undo(changes, save: write), undoing: true)
    }

    private func write(_ document: Document) -> Bool {
        saver.save(document, because: .leaving)
    }

    /// Say what happened, keep what Undo needs, and search again: what is
    /// left is what the replace did not reach.
    private func finish(_ outcome: ProjectReplace.Outcome, undoing: Bool = false) {
        if undoing {
            lastReplace = []
        } else if !outcome.changes.isEmpty {
            lastReplace = outcome.changes
        }
        undoReplaceButton.isHidden = lastReplace.isEmpty
        replaceReport = Self.report(outcome, undoing: undoing)
        summaryLabel.toolTip = Self.skipDetails(outcome)
        if !outcome.touched.isEmpty { onFilesReplaced?(outcome.touched) }
        searchChanged()
    }

    private static func report(_ outcome: ProjectReplace.Outcome, undoing: Bool) -> String {
        let count = outcome.replacements, files = outcome.touched.count
        var parts: [String] = []
        if count > 0 {
            let matches = "\(count) match\(count == 1 ? "" : "es")"
            let where_ = "\(files) file\(files == 1 ? "" : "s")"
            parts.append(undoing ? "Put back \(matches) in \(where_)" : "Replaced \(matches) in \(where_)")
        }
        let stale = outcome.skipped.filter { $0.reason == .changedSinceSearch }.count
        let edited = outcome.skipped.filter { $0.reason == .changedSinceReplace }.count
        let other = outcome.skipped.count - stale - edited
        if stale > 0 {
            parts.append(count == 0 && outcome.skipped.count == 1
                ? "“\(outcome.skipped[0].url.lastPathComponent)” changed since the search"
                : "\(stale) changed since the search")
        }
        if edited > 0 { parts.append("\(edited) edited since, left as is") }
        if other > 0 { parts.append("\(other) skipped") }
        if !outcome.unsaved.isEmpty {
            parts.append("\(outcome.unsaved.count) not saved: changed on disk")
        }
        return parts.isEmpty ? "Nothing to replace" : parts.joined(separator: " · ")
    }

    /// Which files were left alone, and why, for the summary's tooltip.
    private static func skipDetails(_ outcome: ProjectReplace.Outcome) -> String? {
        let lines = outcome.skipped.map { skip -> String in
            let why: String
            switch skip.reason {
            case .notText: why = "not a text file the search reads"
            case .readOnly: why = "read-only here"
            case .changedSinceSearch: why = "changed since the search"
            case .changedSinceReplace: why = "edited since the replace"
            case .notWritten: why = "could not be written"
            }
            return "\(skip.url.lastPathComponent): \(why)"
        } + outcome.unsaved.map { "\($0.lastPathComponent): changed on disk, left unsaved in its tab" }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func undoTitle() -> NSAttributedString {
        NSAttributedString(string: "Undo", attributes: [
            .font: Theme.uiFont(10.5),
            .foregroundColor: Theme.blue,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
    }

    /// A new query or new options: what the summary said about the last
    /// replace no longer describes these rows.
    private func queryChanged() {
        replaceReport = nil
        lastReplace = []
        undoReplaceButton.isHidden = true
        summaryLabel.toolTip = nil
        searchChanged()
    }

    /// The results area explains itself when it has nothing to show: what the
    /// panel does before a query, and what came back after one.
    private func updatePlaceholder(query: String, matches: Int?) {
        guard groups.isEmpty else {
            placeholderLabel.isHidden = true
            return
        }
        if query.isEmpty {
            placeholderLabel.stringValue = "Search every file in this project.\n\n"
                + "Aa  match case      wd  whole word      .*  regular expression"
        } else if let matches, matches == 0 {
            placeholderLabel.stringValue = "No matches for “\(query)”."
        } else if query.count < 2 {
            placeholderLabel.stringValue = "Keep typing — searching starts at two characters."
        } else {
            placeholderLabel.stringValue = ""
        }
        placeholderLabel.isHidden = placeholderLabel.stringValue.isEmpty
    }

    var outlineForTesting: SearchOutlineView { outline }
    var groupsForTesting: [FileGroup] { groups }
    /// A search is waiting out its debounce or running.
    var isSearchingForTesting: Bool { searchWork != nil }
    /// What stops the query in hand, from the moment it is asked for.
    var queryTokenForTesting: CancellationToken? { searchToken }
    var summaryForTesting: String { summaryLabel.stringValue }
    var offersUndoForTesting: Bool { !undoReplaceButton.isHidden }
    func replaceAllForTesting() { replaceEverything() }
    func replaceForTesting(_ group: FileGroup) { replaceAll(in: group) }
    func replaceForTesting(_ hit: Hit, in group: FileGroup) { replace(hit: hit, in: group) }
    func undoReplaceForTesting() { undoLastReplace() }
    func previewReplacementForTesting(_ hit: Hit) -> String? { previewReplacement(for: hit) }
    var isReplaceVisibleForTesting: Bool { !replaceRow.isHidden }
    func setReplacementForTesting(_ text: String) {
        replaceField.stringValue = text
        replacementChanged()
    }
    func setOptionsForTesting(_ options: SearchOptions) {
        searchField.setOptions(options)
    }

    var placeholderTextForTesting: String {
        placeholderLabel.isHidden ? "" : placeholderLabel.stringValue
    }
    /// Whether the hint is drawn over the results list rather than under it.
    var placeholderIsOverResultsForTesting: Bool {
        guard let siblings = placeholderLabel.superview?.subviews,
              let hint = siblings.firstIndex(of: placeholderLabel),
              let list = siblings.firstIndex(where: { $0 is NSScrollView }) else { return false }
        return hint > list
    }

    func refreshFonts() {
        (view as? FlatView)?.fillColor = Theme.panelBackground
        outline.backgroundColor = Theme.panelBackground
        outline.enclosingScrollView?.backgroundColor = Theme.panelBackground
        searchField.refreshFonts()
        replaceField.refreshFonts()
        replaceToggle.contentTintColor = Theme.dimText
        replaceAllButton.needsDisplay = true
        summaryLabel.font = Theme.uiFont(10.5)
        undoReplaceButton.attributedTitle = Self.undoTitle()
        outline.reloadData()
        if outline.numberOfRows > 0 {
            outline.noteHeightOfRows(withIndexesChanged:
                IndexSet(integersIn: 0..<outline.numberOfRows))
        }
    }

    func releaseTransientMemory() {
        cancelSearch()
        groups.removeAll()
        hitRowCache.removeAll()
        if isViewLoaded { outline.reloadData() }
    }

    /// Run a query programmatically (used by the `--search` launch flag).
    func performSearch(_ query: String) {
        searchField.stringValue = query
        queryChanged()
    }

    /// Stop the query in hand, wherever it has got to, and make sure no
    /// answer to it is shown.
    ///
    /// All three, every time. The generation alone only throws the answer
    /// away when it lands; the work item alone only stops a query still
    /// waiting out the debounce; and the token is what stops one that has
    /// started — a project-wide search runs for as long as the tree is big,
    /// on a queue that runs one at a time, so one left going holds up the
    /// next project's first search behind it.
    private func cancelSearch() {
        searchGeneration += 1
        searchWork?.cancel()
        searchWork = nil
        searchToken?.cancel()
        searchToken = nil
    }

    @objc private func searchChanged() {
        let query = searchField.stringValue
        let options = searchField.options
        cancelSearch()
        let generation = searchGeneration
        guard query.count >= 2, let directory else {
            groups = []; hitRowCache.removeAll(); outline.reloadData()
            summaryLabel.stringValue = query.isEmpty ? "" : "Type at least 2 characters"
            updatePlaceholder(query: query, matches: nil)
            return
        }
        // Release the previous result tree before the replacement is built, so
        // two large searches never coexist during the debounce/backend work.
        groups.removeAll()
        hitRowCache.removeAll()
        outline.reloadData()
        // After a replace the panel searches again; what the replace did stays
        // said while it does.
        summaryLabel.stringValue = replaceReport ?? "Searching…"
        updatePlaceholder(query: query, matches: nil)
        // Disk search cannot see edits that have not been saved yet. Snapshot
        // modified buffers on the main thread, then let the worker use those
        // immutable strings instead of stale disk content.
        let bufferSnapshots = Dictionary(uniqueKeysWithValues:
            DocumentStore.shared.modifiedTextSnapshots(in: directory).map { ($0.url, $0.text) })
        let token = CancellationToken()
        searchToken = token
        let work = DispatchWorkItem { [weak self] in
            guard !token.isCancelled else { return }
            let found = Self.search(
                query: query, in: directory, options: options,
                inMemoryFiles: bufferSnapshots, cancellation: token)
            guard !token.isCancelled else { return }
            DispatchQueue.main.async {
                guard let self, self.searchGeneration == generation else { return }
                self.searchWork = nil
                self.hitRowCache.removeAll()   // stale rows from the previous query
                self.groups = found
                self.resultQuery = (query, options)
                self.replaceAllButton.isEnabled = !found.isEmpty
                self.outline.reloadData()
                for g in found { self.outline.expandItem(g) }
                let matches = found.reduce(0) { $0 + $1.hits.count }
                let results = matches == 0
                    ? "No results"
                    : "\(matches) result\(matches == 1 ? "" : "s") in \(found.count) file\(found.count == 1 ? "" : "s")"
                if let report = self.replaceReport {
                    self.summaryLabel.stringValue = matches == 0 ? report : "\(report) · \(matches) left"
                } else {
                    self.summaryLabel.stringValue = results
                }
                self.updatePlaceholder(query: query, matches: matches)
            }
        }
        searchWork = work
        // One search at a time. Two full scans of the same tree cost twice the
        // peak memory and only the newer one's results are ever shown.
        Self.searchQueue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @objc private func rowClicked() {
        let row = outline.clickedRow
        guard row >= 0, let item = outline.item(atRow: row) else { return }
        if let group = item as? FileGroup {
            onOpenFile?(group.url)
        } else if let hit = item as? HitRow {
            onOpenResult?(hit.group.url, hit.hit.line)
        }
    }

    /// Boxed hit so the outline can map a row back to its file.
    final class HitRow {
        let group: FileGroup, hit: Hit
        init(group: FileGroup, hit: Hit) { self.group = group; self.hit = hit }
    }
    private var hitRowCache: [ObjectIdentifier: [HitRow]] = [:]
    private func rows(for group: FileGroup) -> [HitRow] {
        let key = ObjectIdentifier(group)
        if let cached = hitRowCache[key] { return cached }
        let made = group.hits.map { HitRow(group: group, hit: $0) }
        hitRowCache[key] = made
        return made
    }

    // MARK: - Search backends

    /// Serial: the backend work for one query at a time.
    private static let searchQueue = DispatchQueue(label: "app.puzzle.search",
                                                   qos: .userInitiated)

    private static let ripgrepPath: String? = {
        ["/opt/homebrew/bin/rg", "/usr/local/bin/rg", "/usr/bin/rg"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    enum Backend { case ripgrep, native }

    /// Which backend a search uses is normally decided by whether this machine
    /// has ripgrep, which means one of the two goes untested wherever the suite
    /// runs. The regression suite sets this to exercise both.
    static var forcedBackendForTesting: Backend?

    static var installedRipgrepPathForTesting: String? { ripgrepPath }

    static func search(query: String, in directory: URL,
                       options: SearchOptions = SearchOptions(),
                       inMemoryFiles: [URL: String] = [:],
                       cancellation: CancellationToken = .none) -> [FileGroup] {
        guard let matcher = SearchMatcher(query: query, options: options) else { return [] }
        let backend = forcedBackendForTesting ?? (ripgrepPath == nil ? .native : .ripgrep)
        let diskHits: [(String, Int, String)]
        if backend == .ripgrep, let rg = ripgrepPath {
            diskHits = ripgrep(rg: rg, query: query, in: directory, options: options,
                               cancellation: cancellation)
        } else {
            diskHits = nativeSearch(query: query, in: directory, options: options,
                                    cancellation: cancellation)
        }
        guard !cancellation.isCancelled else { return [] }
        let snapshots: [(relative: String, text: String)] = inMemoryFiles.compactMap { url, text in
            relativePath(for: url, in: directory).map { ($0, text) }
        }.sorted { $0.relative < $1.relative }
        let overridden = Set(snapshots.map(\.relative))
        var raw: [(String, Int, String)] = []
        raw.reserveCapacity(min(maxHits, diskHits.count + snapshots.count))
        // Modified files take priority so a saturated disk result set cannot
        // hide a current in-memory match. Their old disk hits are removed even
        // when the edit deleted every occurrence.
        for snapshot in snapshots {
            appendMatches(
                in: snapshot.text, relative: snapshot.relative,
                matcher: matcher, query: query, options: options, to: &raw)
            if raw.count >= maxHits { break }
        }
        if raw.count < maxHits {
            raw.append(contentsOf: diskHits.lazy
                .filter { !overridden.contains($0.0) }
                .prefix(maxHits - raw.count))
        }
        // Preserve file order, group hits.
        var order: [String] = []
        var byFile: [String: FileGroup] = [:]
        for (rel, line, text) in raw {
            let url = directory.appendingPathComponent(rel)
            let range = matcher.firstRange(in: text)
            let hit = Hit(line: line, preview: text,
                          matchRange: range)
            if let g = byFile[rel] {
                g.hits.append(hit)
            } else {
                order.append(rel)
                byFile[rel] = FileGroup(url: url, relative: rel, hits: [hit])
            }
        }
        return order.compactMap { byFile[$0] }
    }

    private static func relativePath(for url: URL, in directory: URL) -> String? {
        let root = directory.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    private static func appendMatches(
        in text: String, relative: String, matcher: SearchMatcher,
        query: String, options: SearchOptions,
        to output: inout [(String, Int, String)]
    ) {
        var line = 0
        var kept = 0
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            line += 1
            // The same two rules the disk backends apply, so a file does not
            // change what it can match by having unsaved edits in it.
            guard rawLine.count <= Self.maxSearchableLineLength else { continue }
            let value = String(rawLine)
            guard matcher.firstRange(in: value) != nil else { continue }
            kept += 1
            guard kept <= Self.maxHitsPerFile else { return }
            output.append((relative, line, searchPreview(value, query: query, options: options)))
            if output.count >= maxHits { return }
        }
    }

    private static func ripgrep(rg: String, query: String, in directory: URL,
                                options: SearchOptions,
                                cancellation: CancellationToken) -> [(String, Int, String)] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: rg)
        // JSON framing keeps paths containing colons or newlines unambiguous.
        // The previous `path:line:text` parser silently discarded valid hits.
        // `--max-columns` does not reach JSON output: ripgrep's JSON printer
        // emits the whole matching line, so a 2 MB minified line arrives as a
        // 2 MB record however narrow the preview is meant to be. Bound what rg
        // will open — the same limit the native backend applies — and bound
        // what this end is willing to hold in the loop below.
        process.arguments = ripgrepArguments(query: query, options: options)
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        // Search errors are represented by no results; leaving an unread stderr
        // pipe here can deadlock on a tree with many permission errors.
        process.standardError = FileHandle.nullDevice
        // Waited on without a run loop, like every other subprocess here.
        let latch = ProcessExitLatch(process)
        do { try process.run() } catch {
            return nativeSearch(query: query, in: directory, options: options,
                                cancellation: cancellation)
        }
        // Cancelling abandons the results; the child has to go with them, or a
        // fast typist leaves a queue of ripgreps chewing through the tree.
        cancellation.whenCancelled { [weak process] in process?.terminate() }

        // Read incrementally and stop once we have enough. `readDataToEndOfFile`
        // buffered ripgrep's ENTIRE output first — a common word in a big repo
        // could be tens of MB of matches we then threw away.
        var out: [(String, Int, String)] = []
        var perFile: [String: Int] = [:]
        var buffer = Data()
        let handle = pipe.fileHandleForReading
        var done = false
        var skippingOversizedRecord = false
        while !done {
            if cancellation.isCancelled { break }
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if skippingOversizedRecord {
                // Drop the rest of the record that went over the limit, then
                // pick the stream back up at the next one.
                guard let nl = buffer.firstIndex(of: 0x0A) else {
                    buffer.removeAll(keepingCapacity: true)
                    continue
                }
                buffer.removeSubrange(buffer.startIndex...nl)
                skippingOversizedRecord = false
            }
            // Consume whole lines; keep the trailing partial line in `buffer`.
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let object = try? JSONSerialization.jsonObject(with: Data(lineData))
                        as? [String: Any],
                      object["type"] as? String == "match",
                      let payload = object["data"] as? [String: Any],
                      var rel = jsonText(payload["path"]),
                      let textValue = jsonText(payload["lines"]),
                      let no = payload["line_number"] as? Int else { continue }
                if rel.hasPrefix("./") { rel.removeFirst(2) }
                // rg's JSON printer emits the whole matching line whatever
                // `--max-columns` says, so the minified-line rule is applied
                // here rather than left to the flag.
                guard textValue.count <= Self.maxSearchableLineLength else { continue }
                // One file may not fill the result list on its own. Counted
                // after the line filter, so the lines that are dropped do not
                // hide the readable ones further down the same file.
                let kept = perFile[rel, default: 0]
                guard kept < Self.maxHitsPerFile else { continue }
                perFile[rel] = kept + 1
                let text = searchPreview(textValue, query: query, options: options)
                out.append((rel, no, text))
                if out.count >= maxHits { done = true; break }
            }
            // One record this large is a hit on a line no preview would show
            // anyway. Holding it would mean the JSON, the Data and the String
            // made from it all at once.
            if buffer.count > Self.maxSearchRecordBytes {
                skippingOversizedRecord = true
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if done { process.terminate() }        // stop ripgrep early
        latch.wait()
        return out
    }

    /// Built apart from the process so the flags are regression-testable: this
    /// machine may have no ripgrep to run them against.
    static func ripgrepArguments(query: String, options: SearchOptions) -> [String] {
        // No `--max-count`: ripgrep would spend that budget on the very lines
        // this end throws away, and a file whose first eighty matches are all
        // minified came back as no results at all. The per-file cap is applied
        // below instead, where a discarded line does not count.
        var args = ["--json",
                    "--max-columns", "1000", "--max-columns-preview",
                    "--max-filesize", "\(maxNativeFileBytes)"]
        for suffix in generatedSuffixes { args += ["--glob", "!*\(suffix)"] }
        if !options.regex { args.append("--fixed-strings") }   // regex is rg's default
        args.append(options.caseSensitive ? "--case-sensitive" : "--ignore-case")
        if options.wholeWord { args.append("--word-regexp") }
        args += ["--", query, "."]
        return args
    }

    private static func jsonText(_ value: Any?) -> String? {
        guard let object = value as? [String: Any] else { return nil }
        if let text = object["text"] as? String { return text }
        if let encoded = object["bytes"] as? String,
           let data = Data(base64Encoded: encoded) {
            return String(decoding: data, as: UTF8.self)
        }
        return nil
    }

    /// Keep a bounded preview while ensuring a late match remains visible.
    static func searchPreview(_ line: String, query: String,
                                      options: SearchOptions) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = trimmed as NSString
        guard source.length > maxPreviewChars else { return trimmed }
        guard let match = SearchMatcher(query: query, options: options)?.firstRange(in: trimmed),
              match.location >= maxPreviewChars else {
            return source.substring(to: maxPreviewChars)
        }
        let requestedStart = max(0, match.location - maxPreviewChars / 3)
        let requestedLength = min(maxPreviewChars - 1, source.length - requestedStart)
        let safe = source.rangeOfComposedCharacterSequences(
            for: NSRange(location: requestedStart, length: requestedLength))
        return "…" + source.substring(with: safe)
    }

    /// Result caps — the panel can't usefully show more than this, and holding
    /// every hit of a common word was the single largest memory spike measured.
    private static let maxHits = 500
    /// So one file cannot fill the list. This used to be ripgrep's
    /// `--max-count`, which counted matches this end never showed.
    static let maxHitsPerFile = 80
    private static let maxPreviewChars = 160
    static let maxNativeFileBytes = 2_000_000
    /// The most one ripgrep JSON record may occupy before it is dropped.
    static let maxSearchRecordBytes = 1_000_000

    /// A hit on a line this long is a hit inside minified or generated output:
    /// no preview can show it, the line number points at nothing a person can
    /// read, and one such file can fill the panel on its own. Dropped from both
    /// backends, so results do not depend on whether ripgrep is installed.
    ///
    /// Deliberately per *line*, not per file: a generated file that also holds
    /// readable lines still answers for those.
    static let maxSearchableLineLength = 1_000

    /// Names that say "generated" without opening the file. Kept short and
    /// literal: `vendor/` and `dist/` are excluded on purpose, since plenty of
    /// projects keep hand-written source in both.
    private static let generatedSuffixes = [
        ".min.js", ".min.mjs", ".min.cjs", ".min.css", ".min.html",
        "-min.js", "-min.css", ".bundle.js", ".chunk.js", ".map",
    ]

    /// True for a file whose name marks it as build output.
    static func isGeneratedArtifact(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return generatedSuffixes.contains { lowered.hasSuffix($0) }
    }

    private static let skipDirs: Set<String> = [".git", "node_modules", ".build", "build",
                                                "DerivedData", ".svn", "Pods", ".obj"]

    /// Check metadata before allocating file contents. Kept separate so the
    /// large-file rejection is directly regression-testable.
    static func shouldLoadForNativeSearch(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let fileSize = values.fileSize else { return false }
        return fileSize < maxNativeFileBytes
    }

    private static func nativeSearch(query: String, in directory: URL,
                                     options: SearchOptions,
                                     cancellation: CancellationToken) -> [(String, Int, String)] {
        var out: [(String, Int, String)] = []
        let fm = FileManager.default
        guard let e = fm.enumerator(at: directory,
                                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                    options: [.skipsHiddenFiles]) else { return [] }
        guard let matcher = SearchMatcher(query: query, options: options) else { return [] }
        // One pool per file: the contents, the split lines and the URL's cached
        // resource values are all released before the next file is read. Without
        // it a whole-project search holds every file it has looked at.
        var finished = false
        while !finished {
            autoreleasepool {
                // Once per file: the unit of work small enough to abandon
                // promptly and large enough that checking costs nothing.
                guard !cancellation.isCancelled else {
                    finished = true
                    return
                }
                guard let url = e.nextObject() as? URL else {
                    finished = true
                    return
                }
                if skipDirs.contains(url.lastPathComponent)
                    || url.lastPathComponent.hasSuffix(".noindex") {
                    e.skipDescendants()
                    return
                }
                guard !isGeneratedArtifact(url.lastPathComponent),
                      shouldLoadForNativeSearch(url),
                      let data = try? Data(contentsOf: url),
                      !data.prefix(1024).contains(0)
                else { return }
                // No file-level minified rule here. It used to skip the whole
                // file, which ripgrep never did: a generated file with one
                // enormous line and ordinary content around it was searchable
                // on a machine with ripgrep and invisible on one without. The
                // per-line rule below is the one both backends apply.
                // Not a string subtraction: the enumerator hands back resolved
                // paths (/private/var/…) while `directory` may still be the
                // symlink (/var/…), and replacing that as a substring left
                // "/private" glued to the front of every result.
                guard let rel = relativePath(for: url, in: directory) else { return }
                var no = 0
                var kept = 0
                for raw in String(decoding: data, as: UTF8.self)
                    .split(separator: "\n", omittingEmptySubsequences: false) {
                    no += 1
                    guard raw.count <= Self.maxSearchableLineLength else { continue }
                    // The same per-file cap the ripgrep backend applies, so the
                    // two answer alike on a file with thousands of matches.
                    guard kept < Self.maxHitsPerFile else { break }
                    if matcher.firstRange(in: String(raw)) != nil {
                        kept += 1
                        out.append((rel, no,
                                    searchPreview(String(raw), query: query, options: options)))
                        if out.count >= maxHits {
                            finished = true
                            return
                        }
                    }
                }
            }
        }
        return out
    }
}

extension SearchViewController: NSOutlineViewDataSource {
    func outlineView(_ ov: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return groups.count }
        if let g = item as? FileGroup { return g.hits.count }
        return 0
    }
    func outlineView(_ ov: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        // A data source must never trap: a search finishing between AppKit
        // asking how many children there are and which one it wants leaves the
        // index pointing past the new results.
        if item == nil {
            return groups.indices.contains(index) ? groups[index] : staleRow
        }
        guard let group = item as? FileGroup else { return staleRow }
        let children = rows(for: group)
        return children.indices.contains(index) ? children[index] : staleRow
    }


    func outlineView(_ ov: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileGroup) != nil
    }
}

extension SearchViewController: NSOutlineViewDelegate {
    /// File rows and the code lines under them are the same kind of row as the
    /// file tree's, so they take the same `tree_line_height` instead of each
    /// measuring its own font.
    func outlineView(_ ov: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        Theme.treeRowHeight()
    }

    /// Flat selection matching the file tree's active row — the system blue
    /// made the result text unreadable.
    func outlineView(_ ov: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("search-row")
        let row = (ov.makeView(withIdentifier: id, owner: self) as? SearchRowView)
            ?? SearchRowView()
        row.identifier = id
        // A reused row may have been the lit one somewhere else in the list.
        row.isHovered = false
        return row
    }

    func outlineView(_ ov: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = makeCell(ov, for: item)
        // A reused cell may have been the lit one somewhere else in the list.
        cell?.isRowHovered = outline.hoveredRow >= 0 && outline.hoveredRow == ov.row(forItem: item)
        return cell
    }

    private func makeCell(_ ov: NSOutlineView, for item: Any) -> SearchActionCell? {
        if let group = item as? FileGroup {
            let id = NSUserInterfaceItemIdentifier("search-group-cell")
            let cell = (ov.makeView(withIdentifier: id, owner: self)
                        as? SearchGroupCell) ?? SearchGroupCell()
            cell.identifier = id
            cell.configure(group: group)
            cell.action = shownReplacement == nil ? nil : SearchRowAction(
                symbol: "rectangle.2.swap", label: "Replace in this file"
            ) { [weak self, weak group] in
                guard let self, let group else { return }
                self.replaceAll(in: group)
            }
            return cell
        }

        guard let row = item as? HitRow else { return nil }
        let id = NSUserInterfaceItemIdentifier("search-hit-cell")
        let cell = (ov.makeView(withIdentifier: id, owner: self)
                    as? SearchHitCell) ?? SearchHitCell()
        cell.identifier = id
        cell.configure(hit: row.hit, replacement: previewReplacement(for: row.hit))
        cell.action = shownReplacement == nil ? nil : SearchRowAction(
            symbol: "arrow.left.arrow.right", label: "Replace"
        ) { [weak self, weak row] in
            guard let self, let row else { return }
            self.replace(hit: row.hit, in: row.group)
        }
        return cell
    }
}

/// The one thing a result row offers while the replace row is open: replace
/// this match, or every match in this file.
struct SearchRowAction {
    let symbol: String
    let label: String
    let perform: () -> Void
}

/// A result row that can carry a `SearchRowAction`, drawn at its trailing edge
/// A search row cell that carries a single hover-only action on its right edge.
class SearchActionCell: DrawnSidebarCell, RowHoverAware {
    static let actionSize: CGFloat = 20
    static let actionInset: CGFloat = 4
    static let actionGlyph: CGFloat = 12
    var action: SearchRowAction? {
        didSet {
            actionLit = false
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    var isRowHovered = false {
        didSet {
            guard isRowHovered != oldValue else { return }
            if !isRowHovered { actionLit = false }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    private var actionLit = false
    private var actionTracking: NSTrackingArea?

    private var showsAction: Bool { isRowHovered && action != nil }

    /// Where the action sits, `.zero` while it is not shown.
    var actionRect: NSRect {
        guard showsAction else { return .zero }
        let size = Self.actionSize
        return NSRect(x: bounds.maxX - Self.actionInset - size,
                      y: ((bounds.height - size) / 2).rounded(), width: size, height: size)
    }

    /// The room the action takes from the row's text, nothing when it is gone.
    var actionWidth: CGFloat {
        showsAction ? Self.actionSize + Self.actionInset : 0
    }

    func drawAction() {
        guard let action, showsAction else { return }
        let box = actionRect
        if actionLit {
            Theme.activeRow.setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        }
        let glyph = Self.actionGlyph
        SidebarCellDrawing.image(
            Theme.symbol(action.symbol, accessibilityDescription: action.label, pointSize: 11),
            tint: actionLit ? Theme.foreground : Theme.dimText,
            in: NSRect(x: box.midX - glyph / 2, y: box.midY - glyph / 2,
                       width: glyph, height: glyph))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let actionTracking { removeTrackingArea(actionTracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        actionTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        setActionLit(actionRect.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) { setActionLit(false) }

    private func setActionLit(_ lit: Bool) {
        guard lit != actionLit else { return }
        actionLit = lit
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if showsAction { addCursorRect(actionRect, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        // Anywhere else is the row's own click, which opens the file.
        guard performAction(at: event.locationInWindow) else { return super.mouseDown(with: event) }
    }

    /// Run the action when `windowPoint` is on it. The list asks this first,
    /// because a click on a row's own views goes to the list, not to them.
    func performAction(at windowPoint: NSPoint) -> Bool {
        guard let action, actionRect.contains(convert(windowPoint, from: nil)) else { return false }
        action.perform()
        return true
    }

    var actionRectForTesting: NSRect { actionRect }
    func setActionLitForTesting(_ lit: Bool) { setActionLit(lit) }
}

private final class SearchGroupCell: SearchActionCell {
    private var icon: SidebarIcon?
    private var name = ""
    private var folder = ""

    func configure(group: SearchViewController.FileGroup) {
        icon = .file(group.url)
        name = group.name
        folder = group.folder
        toolTip = group.relative
        exposeToAccessibility(group.relative)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        SidebarCellDrawing.icon(icon,
                                in: NSRect(x: 2, y: floor((bounds.height - 13) / 2),
                                           width: 13, height: 13))
        SidebarCellDrawing.primaryAndSecondary(
            primary: name, primaryFont: Theme.uiFont(11.5), primaryColor: Theme.foreground,
            secondary: folder, secondaryFont: Theme.uiFont(10), secondaryColor: Theme.dimText,
            in: NSRect(x: 20, y: 0, width: max(0, bounds.width - 24 - actionWidth),
                       height: bounds.height))
        drawAction()
    }
}

final class SearchHitCell: SearchActionCell {
    private var content = NSAttributedString()
    private var highlightRange: NSRange?
    /// Measuring the run costs a TextKit pass, so keep it until the row or the
    /// panel width changes.
    private var cachedHighlight: (width: CGFloat, rect: NSRect)?
    /// What a row previewing a replacement shows at one width: the whole line
    /// when the change fits, or the line from just before the match when it
    /// would be cut off at the end.
    private var previewing: (hit: SearchViewController.Hit, match: NSRange, replacement: String)?
    private var fitted: (width: CGFloat, content: NSAttributedString)?
    /// Characters of the line kept ahead of a match that had to be brought
    /// into view.
    static let leadingContext = 10
    private let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        // A single line fragment draws the gutter and preview on exactly the
        // same baseline. The first tab right-aligns the line number; the second
        // establishes the fixed code column.
        style.tabStops = [
            NSTextTab(textAlignment: .right, location: 32, options: [:]),
            NSTextTab(textAlignment: .left, location: 38, options: [:]),
        ]
        return style.copy() as! NSParagraphStyle
    }()

    /// `replacement` is what the match becomes, when the replace row is open:
    /// the match is struck through and the replacement written after it, so
    /// the row reads as the line will after the replace.
    func configure(hit: SearchViewController.Hit, replacement: String? = nil) {
        let number = String(hit.line)
        highlightRange = nil
        previewing = nil
        fitted = nil
        cachedHighlight = nil
        if let match = hit.matchRange, NSMaxRange(match) <= (hit.preview as NSString).length {
            if let replacement {
                previewing = (hit, match, replacement)
                content = Self.preview(hit, match: match, replacement: replacement,
                                       from: 0, paragraph: paragraph)
            } else {
                content = Self.plain(hit, paragraph: paragraph)
                // The highlight is painted behind the row rather than set as a
                // background attribute: an attribute only covers the glyph box,
                // which left a band of row above and below it. The fill is dark
                // enough for the row's own text colour to stay readable, so the
                // match is not re-inked.
                highlightRange = NSRange(location: Self.prefix(hit).length + match.location,
                                         length: match.length)
            }
        } else {
            content = Self.plain(hit, paragraph: paragraph)
        }
        exposeToAccessibility(replacement.map { "Line \(number): \(hit.preview), replaced with \($0)" }
                              ?? "Line \(number): \(hit.preview)")
        needsDisplay = true
    }

    private static func prefix(_ hit: SearchViewController.Hit) -> NSString {
        "\t\(hit.line)\t" as NSString
    }

    private static func plain(_ hit: SearchViewController.Hit,
                              paragraph: NSParagraphStyle) -> NSMutableAttributedString {
        let number = String(hit.line)
        let attributed = NSMutableAttributedString(
            string: (prefix(hit) as String) + hit.preview,
            attributes: [.font: Theme.uiFont(11),
                         .foregroundColor: Theme.foreground,
                         .paragraphStyle: paragraph])
        attributed.addAttribute(
            .foregroundColor,
            value: Theme.dimText,
            range: NSRange(location: 1, length: (number as NSString).length))
        return attributed
    }

    /// The line from `start` on, with the match struck through and the
    /// replacement after it.
    private static func preview(_ hit: SearchViewController.Hit, match: NSRange,
                                replacement: String, from start: Int,
                                paragraph: NSParagraphStyle) -> NSAttributedString {
        let attributed = plain(hit, paragraph: paragraph)
        let offset = prefix(hit).length
        let matched = NSRange(location: offset + match.location, length: match.length)
        attributed.addAttributes([
            .foregroundColor: Theme.diffRemovedText,
            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            .strikethroughColor: Theme.diffRemovedText,
        ], range: matched)
        attributed.insert(NSAttributedString(string: replacement, attributes: [
            .font: Theme.uiFont(11),
            .foregroundColor: Theme.diffAddedText,
            .paragraphStyle: paragraph,
        ]), at: NSMaxRange(matched))
        if start > 0 {
            attributed.replaceCharacters(in: NSRange(location: offset, length: start), with: "…")
        }
        return attributed
    }

    /// The content to draw at `width`. Only a row previewing a replacement
    /// moves: the line's start gives way when the change would otherwise be
    /// cut off at the end, which in a narrow panel it usually is.
    private func content(fitting width: CGFloat) -> NSAttributedString {
        guard let previewing else { return content }
        if let fitted, fitted.width == width { return fitted.content }
        let changeEnd = Self.prefix(previewing.hit).length + NSMaxRange(previewing.match)
            + (previewing.replacement as NSString).length
        var shown = content
        if let box = Self.box(of: NSRange(location: changeEnd - 1, length: 1), in: content,
                              width: .greatestFiniteMagnitude),
           box.maxX > width, previewing.match.location > Self.leadingContext {
            let line = previewing.hit.preview as NSString
            let start = line.rangeOfComposedCharacterSequence(
                at: previewing.match.location - Self.leadingContext).location
            shown = Self.preview(previewing.hit, match: previewing.match,
                                 replacement: previewing.replacement,
                                 from: start, paragraph: paragraph)
        }
        fitted = (width, shown)
        return shown
    }

    override func draw(_ dirtyRect: NSRect) {
        let textWidth = max(0, bounds.width - 4 - actionWidth)
        let textRect = NSRect(x: 0, y: 0, width: textWidth, height: bounds.height)
        // Gutter number and source text are intentionally one attributed line:
        // tab stops and a shared baseline make vertical drift impossible.
        let shown = content(fitting: textWidth)
        SidebarCellDrawing.attributedText(shown, in: textRect)
        // A rule under the match, the same one the editor draws: nothing is
        // painted over the preview, so the row keeps its own contrast.
        if let box = highlightBox(width: textWidth),
           let line = SidebarCellDrawing.textLineRect(shown, in: textRect) {
            let font = (shown.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
                ?? Theme.uiFont(11)
            let baseline = SidebarCellDrawing.centeredBaseline(for: font, in: textRect)
            let ruleY = min(baseline + Theme.matchUnderlineOffset,
                            min(line.maxY, textRect.maxY) - Theme.matchUnderlineWidth)
            Theme.matchUnderline.setFill()
            NSRect(x: box.minX,
                   y: ruleY,
                   width: box.width,
                   height: Theme.matchUnderlineWidth).fill()
        }
        drawAction()
    }

    var contentForTesting: NSAttributedString { content }
    func highlightBoxForTesting(width: CGFloat) -> NSRect? { highlightBox(width: width) }

    /// Where the matched run sits horizontally. Measured through TextKit because
    /// the line carries tab stops for the gutter, so a substring width would be
    /// wrong.
    private func highlightBox(width: CGFloat) -> NSRect? {
        guard let highlightRange, width > 0 else { return nil }
        if let cachedHighlight, cachedHighlight.width == width { return cachedHighlight.rect }
        guard let rect = Self.box(of: highlightRange, in: content, width: width) else { return nil }
        cachedHighlight = (width, rect)
        return rect
    }

    private static func box(of range: NSRange, in content: NSAttributedString,
                            width: CGFloat) -> NSRect? {
        guard width > 0, NSMaxRange(range) <= content.length else { return nil }
        let storage = NSTextStorage(attributedString: content)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        defer { storage.removeLayoutManager(manager) }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        return rect.width > 0 ? rect : nil
    }
}

/// Proves the highlight is painted, not attached to the glyphs: a background
/// attribute would put the colour inside `content` instead.
struct SearchHitCellProbe {
    var fillsRowHeightForTesting: Bool {
        let cell = SearchHitCell()
        cell.frame = NSRect(x: 0, y: 0, width: 320, height: 40)
        cell.configure(hit: SearchViewController.Hit(
            line: 12, preview: "let value = compute()", matchRange: NSRange(location: 4, length: 5)))
        var attributed = false
        cell.contentForTesting.enumerateAttribute(
            .backgroundColor,
            in: NSRange(location: 0, length: cell.contentForTesting.length)
        ) { value, _, _ in
            if value != nil { attributed = true }
        }
        guard !attributed else { return false }
        guard let box = cell.highlightBoxForTesting(width: 316) else { return false }
        return box.width > 0
    }
}

/// The results list. While the replace row is open, the row under the pointer
/// lights up and its cell shows what can be done to it.
final class SearchOutlineView: NSOutlineView, PointerHoverRefreshing {
    var offersRowActions = false {
        didSet {
            guard offersRowActions != oldValue else { return }
            refreshHoverState()
        }
    }
    private var hoverTrackingArea: NSTrackingArea?
    private(set) var hoveredRow = -1

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverTrackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { updateHoveredRow(with: event) }
    override func mouseMoved(with event: NSEvent) { updateHoveredRow(with: event) }
    override func mouseExited(with event: NSEvent) { setHoveredRow(-1) }

    /// A view-based list keeps a click on a row's own views for itself — it
    /// selects the row — so the cell never hears of a click on its action,
    /// and the row's click opened the file instead. Measured: hit testing in
    /// a key window hands the list the event, not the cell.
    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0,
           let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? SearchActionCell,
           cell.performAction(at: event.locationInWindow) {
            return
        }
        super.mouseDown(with: event)
    }

    override func layout() {
        super.layout()
        refreshHoverState()
    }

    /// Rows come and go under a resting pointer as results arrive.
    func refreshHoverState() {
        guard let window, offersRowActions else {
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
        setHoveredRow(offersRowActions && !PuzzleScroller.isDragging
                        && !DividerGrip.isLit(in: window) && bounds.contains(point)
                        ? row(at: point) : -1)
    }

    func setHoveredRowForTesting(_ row: Int) { setHoveredRow(row) }

    private lazy var hoverFollower = RowHoverFollower(host: self)

    private func setHoveredRow(_ row: Int) {
        let next = row >= 0 && row < numberOfRows ? row : -1
        guard next != hoveredRow else { return }
        let previous = hoveredRow
        hoveredRow = next
        hoverFollower.setTarget(next >= 0 ? rect(ofRow: next) : nil)
        // `previous` may name a row that has gone since: asking for it raises,
        // and this runs from `layout()`, where that is a crash.
        for index in [previous, next] where index >= 0 && index < numberOfRows {
            (rowView(atRow: index, makeIfNecessary: false) as? SearchRowView)?
                .isHovered = index == next
            (view(atColumn: 0, row: index, makeIfNecessary: false) as? RowHoverAware)?
                .isRowHovered = index == next
        }
    }
}

/// Search-result row: flat background, selection uses the same subtle tint as
/// the active file in the tree instead of the system blue highlight.
final class SearchRowView: FlatRowView {
    var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
        }
    }

    override var ground: NSColor {
        if isSelected && selectionHighlightStyle != .none { return Theme.activeRow }
        return isHovered ? Theme.hover : Theme.panelBackground
    }

    override var isEmphasized: Bool {
        get { false }   // don't switch to the emphasized (blue) system look
        set { }
    }
}
