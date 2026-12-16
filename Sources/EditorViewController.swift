import AppKit

/// Each editor column owns its tabs and layout. DocumentStore owns the buffers.
final class EditorViewController: NSViewController, NSSplitViewDelegate {
    var onDocumentSaved: ((URL) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onActiveDocumentChanged: ((URL?) -> Void)?
    var onCaretPositionChanged: ((EditorCaretPosition?) -> Void)?
    var onDocumentMetadataChanged: ((DocumentMetadata?) -> Void)?
    var onTerminalVisibilityChanged: ((Bool) -> Void)?
    var onStepPastDiff: ((URL, _ forward: Bool) -> Void)?
    var onDiffChangeChanged: ((URL, _ index: Int, _ count: Int) -> Void)?
    /// Welcome-screen actions, forwarded to the window controller.
    var onOpenFolder: (() -> Void)?
    var hasProject = false {
        didSet { welcome?.hasProject = hasProject }
    }
    var onOpenRecent: ((URL) -> Void)?
    /// Several recent projects at once, from the start page's tick boxes.
    var onOpenChecked: (([URL]) -> Void)?

    private var pane: EditorPaneViewController!
    private var panes: [EditorPaneViewController] = []
    private let editorSplit = PuzzleSplitView()
    private static let minimumColumnWidth: CGFloat = 240
    private var updatingColumns = false
    private var mouseDownMonitor: Any?
    private var columnDividers: [SplitDividerHandleView] = []
    private var columnDividerConstraints: [NSLayoutConstraint] = []
    private var columnDragStartPosition: CGFloat = 0
    // Only keep a recents list while the editor has no tabs.
    private var welcome: WelcomeView?
    private var tabRowHeight = EditorTabBar.defaultRowHeight
    private var tabLeadingInset: CGFloat = 0
    private var fileHistories: [URL: FileHistoryModel] = [:]
    private static let openingTerminalHeight: CGFloat = 230
    private static let minimumTerminalHeight: CGFloat = 90
    private static let maximumTerminalShare: CGFloat = 0.75
    private let terminalHost = FlatView()
    private let terminalDivider = SplitDividerHandleView()
    private var terminalHeight: NSLayoutConstraint!
    private var preferredTerminalHeight = openingTerminalHeight
    private var terminalDragStartHeight: CGFloat = 0
    private var terminalSessions: [URL: ProjectTerminalView] = [:]
    private(set) var activeTerminal: ProjectTerminalView?

    var currentURL: URL? { pane?.currentURL }
    var openURLs: [URL] { panes.flatMap(\.openURLs) }

    func setTabRowHeight(_ height: CGFloat) {
        tabRowHeight = height
        panes.forEach { $0.setTabRowHeight(height) }
    }

    /// Where the first tab starts: after the traffic lights and the sidebar's
    /// toggle while the sidebar is away, which leaves the editor under them.
    func setTabLeadingInset(_ inset: CGFloat) {
        tabLeadingInset = inset
        updateColumnInsets()
    }

    override func loadView() {
        let container = FlatView()
        container.fillColor = Theme.editorBackground
        terminalHost.translatesAutoresizingMaskIntoConstraints = false
        terminalHost.isHidden = true
        terminalHost.fillColor = Theme.editorBackground
        container.addSubview(terminalHost)
        terminalHeight = terminalHost.heightAnchor.constraint(equalToConstant: 0)
        terminalHeight.priority = .defaultHigh

        editorSplit.isVertical = true
        editorSplit.dividerStyle = .thin
        editorSplit.delegate = self
        editorSplit.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(editorSplit)

        terminalDivider.translatesAutoresizingMaskIntoConstraints = false
        terminalDivider.isHidden = true
        terminalDivider.lineIsVertical = false
        terminalDivider.onDragBegan = { [weak self] in
            guard let self else { return }
            self.terminalDragStartHeight = self.terminalHost.bounds.height
        }
        terminalDivider.onDrag = { [weak self] travel in
            guard let self else { return }
            self.resizeTerminal(to: self.terminalDragStartHeight + travel)
        }
        terminalDivider.onReset = { [weak self] in
            self?.setTerminalHeight(Self.openingTerminalHeight)
        }
        container.addSubview(terminalDivider)

        NSLayoutConstraint.activate([
            editorSplit.topAnchor.constraint(equalTo: container.topAnchor),
            editorSplit.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            editorSplit.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            editorSplit.bottomAnchor.constraint(equalTo: terminalHost.topAnchor),
            terminalHost.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminalHost.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminalHost.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            terminalHost.heightAnchor.constraint(lessThanOrEqualTo: container.heightAnchor,
                                                 multiplier: Self.maximumTerminalShare),
            terminalHeight,
            terminalDivider.centerYAnchor.constraint(equalTo: terminalHost.topAnchor),
            terminalDivider.leadingAnchor.constraint(equalTo: terminalHost.leadingAnchor),
            terminalDivider.trailingAnchor.constraint(equalTo: terminalHost.trailingAnchor),
            terminalDivider.heightAnchor.constraint(equalToConstant: SplitDividerHandleView.hitWidth),
        ])
        self.view = container
        pane = addPane(at: 0)
        pane.isActivePane = true
        updatePlaceholder()
        installMouseDownMonitor()
    }

    deinit {
        removeMouseDownMonitor()
    }

    private func installMouseDownMonitor() {
        guard mouseDownMonitor == nil else { return }
        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            if let self, let window = self.view.window, event.window === window {
                self.activatePane(atWindowPoint: event.locationInWindow)
            }
            return event
        }
    }

    private func removeMouseDownMonitor() {
        if let monitor = mouseDownMonitor {
            NSEvent.removeMonitor(monitor)
            mouseDownMonitor = nil
        }
    }

    @discardableResult
    func activatePane(atWindowPoint point: NSPoint) -> Bool {
        guard panes.count > 1, let contentView = view.window?.contentView else {
            return false
        }
        let hitPoint = contentView.superview?.convert(point, from: nil) ?? point
        guard let hitView = contentView.hitTest(hitPoint) else { return false }
        guard let target = panes.first(where: { !$0.view.isHidden && hitView.isDescendant(of: $0.view) }) else {
            return false
        }
        if target !== pane {
            setActivePane(target)
        }
        return true
    }

    /// Read-only access for the test harnesses.
    var activePaneForTesting: EditorPaneViewController? { pane }
    var panesForTesting: [EditorPaneViewController] { panes }
    func clickSettingsGearForTesting() { onOpenSettings?() }

    // MARK: - The pane

    /// Project root, forwarded to the pane so inline blame knows which repo to
    /// ask.
    var repositoryRoot: URL? {
        didSet {
            panes.forEach { $0.repositoryRoot = repositoryRoot }
            if oldValue != repositoryRoot { hideTerminal() }
        }
    }

    // MARK: - Terminal

    func toggleTerminal() {
        guard let directory = repositoryRoot else { return }
        if activeTerminal != nil {
            hideTerminal(restoreFocus: true)
            return
        }
        _ = view
        let runningSession = terminalSessions[directory].flatMap { $0.process.running ? $0 : nil }
        let terminal = runningSession ?? ProjectTerminalView(directory: directory)
        terminalSessions[directory] = terminal
        terminal.onExit = { [weak self] exiting in
            guard self?.terminalSessions[exiting.directory] === exiting else { return }
            self?.closeTerminal(for: exiting.directory)
        }
        terminalHost.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.topAnchor.constraint(equalTo: terminalHost.topAnchor, constant: 2),
            terminal.leadingAnchor.constraint(equalTo: terminalHost.leadingAnchor, constant: 8),
            terminal.trailingAnchor.constraint(equalTo: terminalHost.trailingAnchor),
            terminal.bottomAnchor.constraint(equalTo: terminalHost.bottomAnchor, constant: -2),
        ])
        activeTerminal = terminal
        terminalHost.isHidden = false
        terminalDivider.isHidden = false
        setTerminalHeight(preferredTerminalHeight)
        if runningSession == nil { terminal.startShell() }
        view.window?.makeFirstResponder(terminal)
        onTerminalVisibilityChanged?(true)
    }

    private func resizeTerminal(to height: CGFloat) {
        let maximum = view.bounds.height * Self.maximumTerminalShare
        setTerminalHeight(min(max(Self.minimumTerminalHeight, height.rounded()), maximum))
    }

    private func setTerminalHeight(_ height: CGFloat) {
        guard activeTerminal != nil else { return }
        preferredTerminalHeight = height
        terminalHeight.constant = height
        view.layoutSubtreeIfNeeded()
    }

    private func hideTerminal(restoreFocus: Bool = false) {
        guard let terminal = activeTerminal else { return }
        let terminalHadFocus = view.window?.firstResponder === terminal
        activeTerminal = nil
        terminal.removeFromSuperview()
        terminalHost.isHidden = true
        terminalDivider.isHidden = true
        terminalHeight.constant = 0
        if restoreFocus, terminalHadFocus, pane?.currentURL != nil { pane.focusTextArea() }
        onTerminalVisibilityChanged?(false)
    }

    func closeTerminal(for directory: URL) {
        guard let terminal = terminalSessions.removeValue(forKey: directory) else { return }
        if activeTerminal === terminal { hideTerminal(restoreFocus: true) }
        terminal.stopShell()
    }

    /// Blame is keyed by file and line; a commit or checkout invalidates it.
    func refreshGitLineChanges() { panes.forEach { $0.refreshGitLineChanges() } }

    /// Redraw the tabs' saved and unsaved marks after a write made elsewhere.
    func reloadTabs() { panes.forEach { $0.reloadTabs() } }

    func invalidateBlame(for url: URL? = nil) {
        panes.forEach { $0.invalidateBlame(for: url) }
    }

    private func addPane(at index: Int) -> EditorPaneViewController {
        let pane = EditorPaneViewController()
        pane.setTabRowHeight(tabRowHeight)
        pane.repositoryRoot = repositoryRoot
        pane.fileHistoryProvider = { [weak self] url in self?.fileHistories[url] }
        pane.onEditorFocus = { [weak self, weak pane] in
            if let pane { self?.setActivePane(pane) }
        }
        pane.onDocumentSaved = { [weak self] url in
            guard let self else { return }
            self.reloadTabs()
            self.onDocumentSaved?(url)
        }
        pane.onDocumentEdited = { [weak self] in
            self?.reloadTabs()
        }
        pane.onSharedBufferEdited = { [weak self, weak pane] document in
            guard let self else { return }
            for column in self.panes where column !== pane { column.sharedBufferDidEdit(document) }
        }
        pane.onActiveDocumentChanged = { [weak self, weak pane] url in
            guard let self, let pane else { return }
            if self.pane === pane { self.onActiveDocumentChanged?(url) }
            self.updatePlaceholder()
        }
        pane.onCaretPositionChanged = { [weak self, weak pane] position in
            guard let self, let pane, self.pane === pane else { return }
            self.onCaretPositionChanged?(position)
        }
        pane.onDocumentMetadataChanged = { [weak self, weak pane] metadata in
            guard let self, let pane, self.pane === pane else { return }
            self.onDocumentMetadataChanged?(metadata)
        }
        pane.onStepPastDiff = { [weak self, weak pane] url, forward in
            guard let self, let pane else { return }
            self.setActivePane(pane)
            self.onStepPastDiff?(url, forward)
        }
        pane.onDiffChangeChanged = { [weak self, weak pane] url, index, count in
            guard let self, let pane, self.pane === pane else { return }
            self.onDiffChangeChanged?(url, index, count)
        }
        pane.onEmptied = { [weak self] emptied in
            guard let self else { return }
            if !self.updatingColumns && self.panes.count > 1 { self.removePane(emptied) }
            self.updatePlaceholder()
        }
        pane.onTabOpened = { [weak pane] url in
            guard let pane else { return }
            DocumentStore.shared.registerOpen(url, owner: pane)
        }
        pane.onTabClosed = { [weak self, weak pane] url in
            guard let pane else { return }
            DocumentStore.shared.unregisterOpen(url, owner: pane)
            if let self, !self.openURLs.contains(url) { self.fileHistories.removeValue(forKey: url) }
        }
        pane.canSplitRight = { [weak self] url in
            self?.canSplit(url) ?? false
        }
        pane.onSplitRight = { [weak self, weak pane] url in
            guard let pane else { return }
            self?.splitEditor(from: pane, url: url)
        }
        addChild(pane)
        panes.insert(pane, at: index)
        editorSplit.insertArrangedSubview(pane.view, at: index)
        updateColumnInsets()
        rebuildColumnDividers()
        return pane
    }

    private func setActivePane(_ next: EditorPaneViewController) {
        guard pane !== next, panes.contains(next) else { return }
        pane?.autosaveIfNeeded()
        pane?.isActivePane = false
        pane = next
        next.isActivePane = true
        onActiveDocumentChanged?(next.currentURL)
        next.publishStatus()
    }

    private func updateColumnInsets() {
        for (index, pane) in panes.enumerated() {
            pane.setTabLeadingInset(index == 0 ? tabLeadingInset : 0)
            pane.setColumnAppearance(isRightmost: index == panes.count - 1,
                                     showsFocus: panes.count > 1)
        }
    }

    private func removePane(_ removed: EditorPaneViewController) {
        guard panes.count > 1, let index = panes.firstIndex(of: removed) else { return }
        let wasActive = pane === removed
        removed.prepareForClose()
        panes.remove(at: index)
        editorSplit.removeArrangedSubview(removed.view)
        removed.view.removeFromSuperview()
        removed.removeFromParent()
        if wasActive {
            let next = panes[min(index, panes.count - 1)]
            setActivePane(next)
            next.focusTextArea()
        }
        updateColumnInsets()
        rebuildColumnDividers()
        balanceColumnWidths()
    }

    private var hasRoomForAnotherColumn: Bool {
        editorSplit.bounds.width >= CGFloat(panes.count + 1) * Self.minimumColumnWidth
            + CGFloat(panes.count) * editorSplit.dividerThickness
    }

    private func canSplit(_ url: URL?) -> Bool {
        url?.isFileURL == true && hasRoomForAnotherColumn
    }

    var canSplitEditor: Bool { canSplit(pane?.currentURL) }

    var hasMultipleColumns: Bool { panes.count > 1 }

    func splitEditor() {
        guard let source = pane, let url = source.currentURL else { return }
        splitEditor(from: source, url: url)
    }

    // A context click can target a background tab. Leave the original column
    // intact and carry that tab's saved selection into its new view.
    private func splitEditor(from source: EditorPaneViewController, url: URL) {
        guard canSplit(url), source.openURLs.contains(url),
              let index = panes.firstIndex(of: source) else { return }
        let sourceTab = source.tabSession()
        let newPane = addPane(at: index + 1)
        view.layoutSubtreeIfNeeded()
        balanceColumnWidths()
        editorSplit.layoutSubtreeIfNeeded()
        newPane.restore(.init(urls: [url], activeURL: url, selections: sourceTab.selections,
                              wrapsCode: sourceTab.wrapsCode), restoringColumnSettings: true) { _ in true }
        setActivePane(newPane)
        newPane.focusTextArea()
    }

    private func balanceColumnWidths() {
        guard panes.count > 1 else {
            editorSplit.adjustSubviews()
            return
        }
        let divider = editorSplit.dividerThickness
        let dividerSpace = CGFloat(panes.count - 1) * divider
        let total = editorSplit.bounds.width
        guard total > dividerSpace else {
            editorSplit.adjustSubviews()
            return
        }
        let slot = floor((total - dividerSpace) / CGFloat(panes.count))
        var x: CGFloat = 0
        for (index, column) in panes.enumerated() {
            let width = index == panes.count - 1 ? max(0, total - x) : slot
            column.view.frame = NSRect(x: x, y: 0, width: width, height: editorSplit.bounds.height)
            x += width + divider
        }
        editorSplit.adjustSubviews()
        for index in 0..<(panes.count - 1) {
            let position = CGFloat(index + 1) * slot + CGFloat(index) * divider
            editorSplit.setPosition(position, ofDividerAt: index)
        }
    }

    func stepColumn(by offset: Int) {
        guard panes.count > 1, let pane, let index = panes.firstIndex(of: pane) else { return }
        let next = panes[(index + offset + panes.count) % panes.count]
        setActivePane(next)
        next.focusTextArea()
    }

    /// Move the column's tabs before removing its layout and ownership.
    func mergeActiveColumn() {
        guard let source = pane, panes.count > 1, let index = panes.firstIndex(of: source) else { return }
        let destination = panes[index > 0 ? index - 1 : 1]
        let session = source.tabSession()
        destination.restore(session) { _ in true }
        if let url = session.activeURL, let tab = destination.openURLs.firstIndex(of: url) {
            if destination.currentURL != url { destination.activate(index: tab) }
        }
        setActivePane(destination)
        removePane(source)
        destination.focusTextArea()
    }

    var columnDividersForTesting: [SplitDividerHandleView] { columnDividers }

    /// Matches the sidebar's `SplitDividerHandleView`: a wide invisible hit
    /// band over each column seam with hover lighting, resize cursor, and
    /// double-click to equalize widths.
    private func rebuildColumnDividers() {
        NSLayoutConstraint.deactivate(columnDividerConstraints)
        columnDividerConstraints.removeAll()
        columnDividers.forEach { $0.removeFromSuperview() }
        columnDividers.removeAll()

        guard isViewLoaded, panes.count > 1 else { return }
        let visible = !editorSplit.isHidden
        for dividerIndex in 0..<(panes.count - 1) {
            let handle = SplitDividerHandleView()
            handle.translatesAutoresizingMaskIntoConstraints = false
            handle.lineIsVertical = true
            handle.dividerThickness = editorSplit.dividerThickness
            handle.isHidden = !visible
            handle.onDragBegan = { [weak self] in
                guard let self, self.panes.indices.contains(dividerIndex) else { return }
                self.columnDragStartPosition = self.panes[dividerIndex].view.frame.maxX
            }
            handle.onDrag = { [weak self] deltaX in
                guard let self else { return }
                self.resizeColumnDivider(at: dividerIndex, to: self.columnDragStartPosition + deltaX)
            }
            handle.onReset = { [weak self] in
                self?.balanceColumnWidths()
            }
            view.addSubview(handle, positioned: .above, relativeTo: editorSplit)
            let leadingPane = panes[dividerIndex].view
            columnDividerConstraints.append(contentsOf: [
                handle.centerXAnchor.constraint(equalTo: leadingPane.trailingAnchor),
                handle.topAnchor.constraint(equalTo: editorSplit.topAnchor),
                handle.bottomAnchor.constraint(equalTo: editorSplit.bottomAnchor),
                handle.widthAnchor.constraint(equalToConstant: SplitDividerHandleView.hitWidth),
            ])
            columnDividers.append(handle)
        }
        NSLayoutConstraint.activate(columnDividerConstraints)
    }

    func resizeColumnDivider(at dividerIndex: Int, to proposed: CGFloat) {
        guard dividerIndex >= 0, dividerIndex + 1 < panes.count else { return }
        let clamped = splitView(editorSplit, constrainSplitPosition: proposed, ofSubviewAt: dividerIndex)
        editorSplit.setPosition(clamped, ofDividerAt: dividerIndex)
        editorSplit.layoutSubtreeIfNeeded()
    }

    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposed: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        let left = splitView.arrangedSubviews[dividerIndex].frame
        let right = splitView.arrangedSubviews[dividerIndex + 1].frame
        let available = right.maxX - left.minX - splitView.dividerThickness
        let minimum = min(Self.minimumColumnWidth, max(0, available / 2))
        return min(max(proposed, left.minX + minimum), right.maxX - splitView.dividerThickness - minimum)
    }

    /// The `SplitDividerHandleView` overlaid on each seam owns hit-testing and
    /// hover lighting, matching `PuzzleSplitViewController`'s sidebar divider.
    func splitView(_ splitView: NSSplitView, effectiveRect proposed: NSRect,
                   forDrawnRect drawn: NSRect, ofDividerAt index: Int) -> NSRect {
        NSRect(x: drawn.midX, y: drawn.midY, width: 0, height: 0)
    }

    /// Confirm all modified documents before a window close.
    func confirmClose() -> Bool {
        var seen = Set<URL>()
        var discards: [Document] = []
        for pane in panes {
            let urls = pane.openURLs.filter { seen.insert($0).inserted }
            guard pane.confirmClose(urls: urls, onDiscard: { discards.append($0) }) else { return false }
        }
        discards.forEach { $0.isModified = false }
        return true
    }

    /// Detach the pane's layout manager — called after confirmClose().
    func detachAllPanes() {
        removeMouseDownMonitor()
        hideTerminal()
        for directory in Array(terminalSessions.keys) { closeTerminal(for: directory) }
        panes.forEach { $0.prepareForClose() }
    }

    func releaseTransientMemory() {
        panes.forEach { $0.releaseTransientMemory() }
    }

    /// The start page came up, or went away. The window hides the sidebar
    /// while it is showing: with no project there is nothing in the panel.
    ///
    /// Subscribing delivers the state immediately. The view is loaded while the
    /// window is still being assembled, so the first change happens before the
    /// window has anything wired to hear it; without this the panel stayed up
    /// on the very start page the callback exists for.
    var onWelcomeVisibilityChanged: ((Bool) -> Void)? {
        didSet {
            reportedWelcome = showsWelcome
            onWelcomeVisibilityChanged?(showsWelcome)
        }
    }
    /// Last value handed to that callback, so it only fires on a change.
    private var reportedWelcome: Bool?

    private var hasOpenFiles: Bool { panes.contains { !$0.openURLs.isEmpty } }
    var showsWelcome: Bool { !hasOpenFiles }

    private func updatePlaceholder() {
        let hasOpenFiles = self.hasOpenFiles
        updateWelcome()
        // Reported from the condition rather than from whether the view has
        // been built: the page is created one turn late on purpose, and the
        // sidebar must not flash in and out across that turn.
        if reportedWelcome != showsWelcome {
            reportedWelcome = showsWelcome
            onWelcomeVisibilityChanged?(showsWelcome)
        }
        // The pane (and its blank text view) must not cover the welcome screen.
        if editorSplit.isHidden == hasOpenFiles {
            if hasOpenFiles {
                // Coming back from the start page: fade in rather than
                // appearing whole under a page that is fading out.
                editorSplit.alphaValue = 0
                editorSplit.isHidden = false
                Self.fade(editorSplit, to: 1)
            } else {
                editorSplit.isHidden = true
            }
        }
        columnDividers.forEach { $0.isHidden = !hasOpenFiles }
    }

    /// How long the editor area takes to change what it is showing. Short
    /// enough to read as the view settling rather than as a transition being
    /// performed at you.
    static let crossfadeDuration: TimeInterval = 0.14

    static func fade(_ view: NSView, to alpha: CGFloat,
                     then finish: (() -> Void)? = nil) {
        // Off screen there is no run loop to carry the animation, and the view
        // would sit at whatever alpha it started from — for the start page,
        // built one turn after it is asked for, that meant a page faded to
        // nothing and left there.
        guard view.window != nil else {
            view.alphaValue = alpha
            finish?()
            return
        }
        // Composited rather than redrawn, so nothing behind it has to repaint
        // in step and no stale pixels are left where it used to be.
        view.wantsLayer = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = crossfadeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            view.animator().alphaValue = alpha
        } completionHandler: { finish?() }
    }

    private var welcomePending = false

    private func updateWelcome() {
        guard showsWelcome else {
            guard let leaving = welcome else { return }
            welcome = nil
            // Faded out and then removed, so opening a project does not snap
            // the page away under the file that is arriving.
            Self.fade(leaving, to: 0) { leaving.removeFromSuperview() }
            return
        }
        guard welcome == nil, isViewLoaded, !welcomePending else { return }
        // Project switches briefly close all tabs before restoring the next set.
        welcomePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.welcomePending = false
            self.makeWelcomeIfStillWanted()
        }
    }

    private func makeWelcomeIfStillWanted() {
        guard welcome == nil, showsWelcome else { return }
        let welcome = WelcomeView()
        welcome.translatesAutoresizingMaskIntoConstraints = false
        welcome.onOpenFolder = { [weak self] in self?.onOpenFolder?() }
        welcome.onOpenRecent = { [weak self] url in self?.onOpenRecent?(url) }
        welcome.onOpenChecked = { [weak self] urls in self?.onOpenChecked?(urls) }
        welcome.hasProject = hasProject
        welcome.alphaValue = 0
        view.addSubview(welcome, positioned: .below, relativeTo: terminalDivider)
        NSLayoutConstraint.activate([
            welcome.topAnchor.constraint(equalTo: view.topAnchor),
            welcome.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            welcome.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            welcome.bottomAnchor.constraint(equalTo: terminalHost.topAnchor),
        ])
        // After the constraints, and after a layout pass: a view still at zero
        // size when the fade starts has nothing to fade, and the page appeared
        // without one.
        view.layoutSubtreeIfNeeded()
        Self.fade(welcome, to: 1)
        self.welcome = welcome
    }

    var welcomeShownForTesting: Bool { welcome?.superview != nil }

    func stepTab(by offset: Int) { pane?.stepTab(by: offset) }
    /// Every tab, as a project switch requires. False when one would not
    /// close — the user kept a file whose disk version changed under an edit.
    @discardableResult
    func closeAllTabs(reopenable: Bool = true) -> Bool {
        guard confirmClose() else { return false }
        updatingColumns = true
        for column in panes { column.closeConfirmedTabs(reopenable: reopenable) }
        for column in panes where column !== pane { removePane(column) }
        updatingColumns = false
        updatePlaceholder()
        return true
    }

    /// What a project switch keeps of the editor: the columns' tabs, and the
    /// model behind each file-history tab among them. A diff tab is rebuilt
    /// from its URL; a history tab's URL names no query to rebuild it from.
    struct TabSession {
        var columns: [EditorPaneViewController.TabSession] = []
        var activeColumn = 0
        var histories: [URL: FileHistoryModel] = [:]
        var isEmpty: Bool { columns.allSatisfy(\.isEmpty) }
    }

    func tabSession() -> TabSession {
        let open = Set(openURLs)
        return TabSession(columns: panes.map { $0.tabSession() },
                          activeColumn: pane.flatMap { panes.firstIndex(of: $0) } ?? 0,
                          histories: fileHistories.filter { open.contains($0.key) })
    }

    /// Put back the tabs a project had when the window left it. A file
    /// deleted since stays closed; a diff reads Git again, so it shows the
    /// change as it is now — what clicking its row again would show.
    func restoreTabs(_ session: TabSession) {
        guard isViewLoaded, !session.isEmpty else { return }
        let editorHadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: editorSplit) == true
        for (url, model) in session.histories where fileHistories[url] == nil {
            fileHistories[url] = model
            DocumentStore.shared.setVirtualDocument(url: url, text: "",
                                                    displayName: model.displayName,
                                                    rebuildable: false)
        }
        updatingColumns = true
        while panes.count < session.columns.count {
            _ = addPane(at: panes.count)
        }
        view.layoutSubtreeIfNeeded()
        balanceColumnWidths()
        editorSplit.layoutSubtreeIfNeeded()
        for (index, tabs) in session.columns.enumerated() {
            panes[index].restore(tabs, restoringColumnSettings: true) { url in
                if url.isFileURL { return FileManager.default.fileExists(atPath: url.path) }
                return url.scheme == DocumentStore.diffScheme || DocumentStore.shared.cachedDocument(for: url) != nil
            }
        }
        if panes.indices.contains(session.activeColumn) { setActivePane(panes[session.activeColumn]) }
        let countBeforePrune = panes.count
        for column in panes where column.openURLs.isEmpty && panes.count > 1 { removePane(column) }
        updatingColumns = false
        if panes.count != countBeforePrune { balanceColumnWidths() }
        updatePlaceholder()
        if editorHadFocus { pane?.focusTextArea() }
    }

    @discardableResult
    func reopenLastClosedTab() -> Bool {
        let reopened = pane?.reopenLastClosedTab() ?? false
        updatePlaceholder()
        return reopened
    }

    /// Close the current tab. False when there was none to close.
    @discardableResult
    func closeActiveTab() -> Bool {
        guard let pane, let index = pane.activeTabIndex else { return false }
        pane.close(index: index)
        return true
    }

    // MARK: - Forwarded to the pane

    func open(url: URL, replacingContent: Bool = false, atLastChange: Bool = false) {
        pane?.open(url: url, replacingContent: replacingContent, atLastChange: atLastChange)
        updatePlaceholder()
    }

    func showFileHistory(_ model: FileHistoryModel) {
        fileHistories[model.tabURL] = model
        // A tiny virtual document gives the existing tab/document lifecycle a
        // stable identity; the pane replaces its text area with FileHistoryView.
        DocumentStore.shared.setVirtualDocument(
            url: model.tabURL, text: "", displayName: model.displayName, rebuildable: false)
        open(url: model.tabURL, replacingContent: true)
    }

    func canMutatePath(_ base: URL) -> Bool {
        let path = base.standardizedFileURL.path
        let prefix = path.hasSuffix("/") ? path : path + "/"
        for url in openURLs {
            let candidate = url.standardizedFileURL.path
            guard candidate == path || candidate.hasPrefix(prefix) else { continue }
            if DocumentStore.shared.cachedDocument(for: url)?.isModified == true {
                return false
            }
        }
        return true
    }

    func pathRenamed(from oldURL: URL, to newURL: URL) {
        panes.forEach { $0.pathRenamed(from: oldURL, to: newURL) }
        onActiveDocumentChanged?(pane?.currentURL)
    }

    func pathDeleted(_ url: URL) {
        panes.forEach { $0.pathDeleted(url) }
        updatePlaceholder()
        onActiveDocumentChanged?(pane?.currentURL)
    }
    func save() { pane?.save() }
    func newUntitledFile() { pane?.newUntitledFile(); updatePlaceholder() }
    func saveAs() { pane?.saveAs() }
    @discardableResult func revertCurrentDocument() -> Bool { pane?.revertCurrentDocument() ?? false }
    func toggleReadOnly() {
        guard let pane, let document = pane.currentDocument else { return }
        pane.toggleReadOnly()
        for column in panes where column !== pane { column.refreshReadOnly(for: document) }
    }
    @discardableResult func reopenWithEncoding(_ encoding: String.Encoding) -> Bool {
        pane?.reopenWithEncoding(encoding) ?? false
    }
    func convertLineEnding(to target: Document.LineEnding) { pane?.convertLineEnding(to: target) }
    func setLanguageSpec(_ spec: SyntaxHighlighter.LanguageSpec?) {
        guard let pane, let document = pane.currentDocument else { return }
        pane.setLanguageSpec(spec)
        for column in panes where column !== pane { column.refreshLanguage(for: document) }
    }
    func goToDefinition() { pane?.goToDefinition() }
    func goToMatchingBracket() { pane?.goToMatchingBracket() }
    func goBack() { pane?.goBack() }
    func goForward() { pane?.goForward() }
    var hasVisibleTextEditor: Bool { pane?.isEditingTextWithoutIME == true }
    var isTerminalFocused: Bool { activeTerminal != nil && view.window?.firstResponder === activeTerminal }
    var canGoBack: Bool { pane?.canGoBack == true }
    var canGoForward: Bool { pane?.canGoForward == true }
    var wrapsCode: Bool { pane?.wrapsCode == true }
    var canWrapCode: Bool { pane?.canWrapCode == true }
    func toggleCodeWrapping() { pane?.toggleCodeWrapping() }
    /// Show the in-file find bar, optionally pre-filled.
    func showFindBar(seed: String? = nil, replacing: Bool = false) {
        pane?.showFindBar(seed: seed, replacing: replacing)
    }
    func jumpToLine(_ line: Int, column: Int? = nil, in url: URL? = nil) {
        pane?.jumpToLine(line, column: column, in: url)
    }

    /// Whether there is a document to act on (⌘L has nothing to do without).
    var hasOpenDocument: Bool { pane?.currentURL != nil }
    var activeDocument: Document? { pane?.currentDocument }
    var zoomablePreview: PDFPreviewView? { pane?.zoomablePreview }

    /// Re-apply font / line-height settings.
    func refreshDisplay() {
        panes.forEach { $0.refreshDisplay() }
        editorSplit.needsDisplay = true
        columnDividers.forEach { $0.needsDisplay = true }
        welcome?.refreshFonts()
        terminalHost.fillColor = Theme.editorBackground
        terminalDivider.needsDisplay = true
        terminalSessions.values.forEach { $0.refreshAppearance() }
    }
}
