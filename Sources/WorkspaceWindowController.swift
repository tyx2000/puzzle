import AppKit

/// One editor window: its own project folder, sidebar, tabs and editor panes.
/// Several of these can exist at once (⌘N).
///
/// Menu items use `target: nil`, so AppKit routes each action down the responder
/// chain to the *key* window's controller — that's what makes the menus act on
/// whichever window is frontmost.
final class WorkspaceWindowController: NSWindowController, NSWindowDelegate {
    let sidebar = SidebarViewController()
    let editor = EditorViewController()
    private let resizeHandles = WindowResizeHandleView()
    private var root: RootViewController!
    var rootForTesting: RootViewController { root }
    private(set) var projectURL: URL?
    private var gitRepositoryMonitor: GitRepositoryMonitor?
    private var workspaceFileMonitor: WorkspaceFileMonitor?
    private let gitSummaryQueue = DispatchQueue(
        label: "app.puzzle.workspace-git-summary", qos: .utility)
    private var gitRefreshGeneration = 0
    private var gitSummaryRefreshInFlight = false
    private var gitSummaryRefreshAgain = false
    private var gitSummaryDirectory: URL?
    /// The generation the refresh in flight was started under. Clearing the
    /// project moves `gitRefreshGeneration` on, which means that refresh's
    /// result will be thrown away when it lands.
    private var gitSummaryGeneration = 0
    /// ⌘P's panel and the file list behind it.
    private var palette: PalettePanel?
    private var isQuickOpenActive = false
    private var quickOpenIndex: [String] = []
    private var quickOpenIndexInFlight = false
    private var quickOpenIndexGeneration = 0
    private var quickOpenIndexIdleWork: DispatchWorkItem?
    static var quickOpenIndexIdleTimeout: TimeInterval = 60
    /// One replaceable Git preview buffer per window. Giving every path/commit a
    /// permanent synthetic URL made an inspection session grow without bound.
    private let diffPreviewID = UUID().uuidString
    private var isSteppingPastDiff = false
    private var diffStepPrefetches: [Bool: DiffStepPrefetch] = [:]
    private var diffPrefetchGeneration = 0
    private var waitingPrefetchGeneration: Int?
    private(set) var trafficLightTopInset = (EditorTabBar.defaultRowHeight - 14) / 2
    private(set) var trafficLightHeight: CGFloat = 14

    /// Called when the window closes, so the app can drop its reference.
    var onClose: ((WorkspaceWindowController) -> Void)?

    /// Initial outer-window frame: full usable display height, two-thirds of
    /// its usable width, centered. `visibleFrame` respects the menu bar and
    /// whichever edge currently contains the Dock.
    static func defaultWindowFrame(in visibleFrame: NSRect) -> NSRect {
        let width = floor(visibleFrame.width * 2 / 3)
        return NSRect(
            x: floor(visibleFrame.midX - width / 2),
            y: visibleFrame.minY,
            width: width,
            height: visibleFrame.height)
    }

    init() {
        let root = RootViewController(sidebar: sidebar, editor: editor)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init(window: window)
        self.root = root

        window.title = "Puzzle"
        // Puzzle only draws SDR sRGB colours. On wide-gamut/HDR displays the
        // default can otherwise promote large backing surfaces to 16-bit float.
        window.colorSpace = .sRGB
        // Do not retain both old and new full-size surfaces throughout a live
        // resize; redraw from the view tree instead.
        window.preservesContentDuringLiveResize = false
        // Zed-style header: full-size content with the tabs beside the traffic
        // lights, transparent flat titlebar, no toolbar.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.barBackground
        window.contentViewController = root
        resizeHandles.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(resizeHandles, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            resizeHandles.topAnchor.constraint(equalTo: root.view.topAnchor),
            resizeHandles.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
            resizeHandles.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
            resizeHandles.bottomAnchor.constraint(equalTo: root.view.bottomAnchor),
        ])
        window.delegate = self
        window.isReleasedWhenClosed = false

        if let visibleFrame = NSScreen.main?.visibleFrame
            ?? NSScreen.screens.first?.visibleFrame {
            window.setFrame(Self.defaultWindowFrame(in: visibleFrame), display: false)
        } else {
            // Defensive fallback for the brief startup state where AppKit has
            // not published any displays yet.
            window.setContentSize(NSSize(width: 1080, height: 720))
            window.center()
        }

        wire()
        DispatchQueue.main.async { [weak self] in self?.updateTitlebarGeometry() }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func wire() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(applicationDidBecomeActive(_:)),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        sidebar.onSelectProjectRow = { [weak self] index in
            guard let self, self.projects.indices.contains(index) else { return }
            let wanted = self.projects[index]
            // Clicking the project already showing collapses it: the tree
            // folds away and the start page comes back, which is where the
            // other projects are chosen from.
            if self.projectURL == wanted {
                self.deactivateProject()
            } else {
                self.activateProject(wanted)
            }
        }
        sidebar.onPullProjectRow = { [weak self] index in
            guard let self, self.projects.indices.contains(index) else { return }
            self.pullProject(self.projects[index])
        }
        sidebar.onCloseProjectRow = { [weak self] index in
            guard let self, self.projects.indices.contains(index) else { return }
            self.closeProject(self.projects[index])
        }
        onProjectsChanged = { [weak self] in self?.refreshProjectTabs() }
        sidebar.fileTree.onOpenFile = { [weak self] url in self?.editor.open(url: url) }
        sidebar.fileTree.onGitHistory = { [weak self] url in self?.showFileHistory(for: url) }
        sidebar.fileTree.onFileSystemChanged = { [weak self] in
            self?.sidebar.refreshGitPanelIfLoaded()
            self?.refreshGit(requireFollowUp: true)
        }
        sidebar.fileTree.canMutatePath = { [weak self] url in
            self?.editor.canMutatePath(url) ?? true
        }
        sidebar.fileTree.onPathRenamed = { [weak self] oldURL, newURL in
            self?.editor.pathRenamed(from: oldURL, to: newURL)
        }
        sidebar.fileTree.onPathDeleted = { [weak self] url in
            self?.editor.pathDeleted(url)
        }
        sidebar.onSearchResult = { [weak self] url, line in
            self?.editor.jumpToLine(line, in: url)
        }
        sidebar.onSearchFile = { [weak self] url in self?.editor.open(url: url) }
        sidebar.onGitFile = { [weak self] url in self?.editor.open(url: url) }
        sidebar.onGitDiff = { [weak self] entry, directory in
            self?.showDiff(for: entry, in: directory)
        }
        editor.onStepPastDiff = { [weak self] url, forward in
            self?.stepPastDiff(url, forward: forward)
        }
        editor.onDiffChangeChanged = { [weak self] url, index, count in
            self?.prefetchDiffNeighbors(from: url, index: index, count: count)
        }
        sidebar.onGitCommitDiff = { [weak self] commit, file, directory in
            self?.showCommitDiff(commit: commit, file: file, in: directory)
        }
        sidebar.onGitChanged = { [weak self] directory in
            guard let self else { return }
            // Finished where the user still is: everything Git-derived reads
            // again. Finished in a project they have left: its row is all
            // that shows it, and it reads again.
            if directory == self.projectURL {
                self.gitChanged()
            } else {
                self.refreshProjectSummaries(all: true)
            }
        }
        sidebar.onProjectGitChanged = { [weak self] directory in
            guard let self else { return }
            self.gitChanged()
            // The Git panel did not run this one, so it has not read it yet.
            self.sidebar.refreshGitPanelIfLoaded()
            // Finished after the user moved to another project: the row of the
            // one it ran in still counts the changes it committed.
            if directory != self.projectURL { self.refreshProjectSummaries(all: true) }
        }
        // The name goes back to the list it was chosen from.
        sidebar.projectTitle.onProjectClick = { [weak self] in self?.sidebar.showFiles() }
        // The branch in the title band opens the project's Git panel. (The
        // branch on a project row only says which branch it is.)
        sidebar.projectTitle.onBranchClick = { [weak self] in self?.sidebar.showGit() }
        let status = root.statusBar
        for (button, action) in [(status.openButton, #selector(openFolder(_:))),
                                 (status.searchButton, #selector(toggleProjectSearch(_:))),
                                 (status.terminalButton, #selector(toggleProjectTerminal(_:)))] {
            button.target = self
            button.action = action
        }
        sidebar.onPanelChanged = { [weak status] panel in
            status?.searchButton.isOn = panel == .search
            status?.searchButton.setAccessibilityHelp(panel == .search ? "Back to Projects" : "Search Project")
        }
        editor.onCaretPositionChanged = { [weak status] position in
            status?.showCaret(position)
            status?.showSymbol(position?.currentSymbol)
        }
        editor.onDocumentMetadataChanged = { [weak status] meta in status?.showMetadata(meta) }
        status.gitBranchButton.target = self
        status.gitBranchButton.action = #selector(showGit(_:))
        status.filePathButton.target = self
        status.filePathButton.action = #selector(revealActiveFileInTree(_:))
        status.filePathButton.contextMenu = { [weak self] in self?.statusBarFilePathMenu() }
        status.symbolButton.target = self
        status.symbolButton.action = #selector(goToSymbol(_:))
        status.wrapButton.target = self
        status.wrapButton.action = #selector(toggleCodeWrapping(_:))
        status.readOnlyButton.target = self
        status.readOnlyButton.action = #selector(toggleReadOnly(_:))
        status.encodingButton.target = self
        status.encodingButton.action = #selector(showEncodingMenu(_:))
        status.lineEndingButton.target = self
        status.lineEndingButton.action = #selector(toggleLineEnding(_:))
        status.languageButton.target = self
        status.languageButton.action = #selector(showLanguageMenu(_:))
        editor.onTerminalVisibilityChanged = { [weak status] visible in status?.terminalButton.isOn = visible }
        editor.onOpenFolder = { [weak self] in self?.openFolder(nil) }
        editor.onWelcomeVisibilityChanged = { [weak self] _ in
            self?.updateSidebarVisibility()
        }
        editor.onOpenSettings = { [weak self] in self?.openSettings() }
        editor.onOpenRecent = { [weak self] url in self?.openSelection([url]) }
        // Every ticked project joins this window, and the last one read becomes
        // the one on screen.
        editor.onOpenChecked = { [weak self] urls in self?.openSelection(urls) }
        editor.onDocumentSaved = { [weak self] url in self?.fileWasWritten(url) }
        // A replace in the search panel writes files no tab may be showing,
        // and every one of them is a save as far as the window is concerned.
        sidebar.onSearchReplaced = { [weak self] urls in
            guard let self else { return }
            self.editor.reloadTabs()
            urls.forEach(self.fileWasWritten)
        }
        // The open tab's row is framed in the sidebar: the file's in the
        // tree, a diff's in the list it was opened from.
        editor.onActiveDocumentChanged = { [weak self] url in
            guard let self else { return }
            guard let url else {
                self.root.statusBar.showFilePath(nil)
                self.root.statusBar.showSymbol(nil)
                return
            }
            if self.diffStepPrefetches.values.contains(where: { $0.fromURL != url }) {
                self.invalidateDiffPrefetches()
            }
            self.sidebar.showOpenTab(url, as: Self.openTab(for: url))
            self.refreshWindowTitle(activeFile: url)
            self.updateStatusBarFilePath(for: url)
        }
    }

    /// The name Mission Control, the Dock's window list and the Window menu
    /// show for this window.
    ///
    /// A window *is* a project, so it keeps the project's name as tabs come and
    /// go: hovering a window in the switcher should say which project it holds,
    /// not which file happened to be open in it. A window opened on a single
    /// file has only that file to be named after.
    private func updateStatusBarFilePath(for url: URL) {
        let existingName = DocumentStore.shared.cachedDocument(for: url)?.displayName
        let resolved = Self.statusBarFilePath(for: url, projectURL: projectURL, existingDisplayName: existingName)
        root.statusBar.showFilePath(resolved.display, fullPath: resolved.fullPath)
    }

    static func statusBarFilePath(for url: URL, projectURL: URL?,
                                  existingDisplayName: String? = nil) -> (display: String, fullPath: String?) {
        if url.scheme == DocumentStore.diffScheme {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = components?.queryItems?.first(where: { $0.name == "path" })?.value
            let commit = components?.queryItems?.first(where: { $0.name == "commit" })?.value
            let fullPath: String? = {
                guard let path, !path.isEmpty else { return nil }
                let directory = URL(fileURLWithPath: (url.path as NSString).deletingLastPathComponent)
                return directory.appendingPathComponent(path).path
            }()
            if let path, !path.isEmpty {
                let name = (path as NSString).lastPathComponent
                if let commit, !commit.isEmpty {
                    return ("\(name) @ \(commit)", fullPath)
                }
                return ("\(name) (diff)", fullPath)
            }
            if let existingDisplayName, !existingDisplayName.isEmpty {
                return (existingDisplayName, fullPath)
            }
            return (DocumentStore.diffName(for: url), fullPath)
        }
        if url.scheme == DocumentStore.untitledScheme {
            let name = (existingDisplayName?.isEmpty == false) ? existingDisplayName! : "Untitled"
            return (name, nil)
        }
        guard url.isFileURL else {
            let name = (existingDisplayName?.isEmpty == false) ? existingDisplayName! : url.lastPathComponent
            return (name, nil)
        }
        if let rootURL = projectURL {
            let rootPath = rootURL.standardizedFileURL.path
            let filePath = url.standardizedFileURL.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            if filePath.hasPrefix(prefix) {
                return (String(filePath.dropFirst(prefix.count)), url.path)
            }
        }
        return (url.lastPathComponent, url.path)
    }

    @objc private func revealActiveFileInTree(_ sender: Any?) {
        guard let url = editor.currentURL,
              url.isFileURL || url.scheme == DocumentStore.diffScheme else { return }
        root.showSidebar()
        sidebar.showFiles()
        sidebar.showOpenTab(url, as: Self.openTab(for: url))
    }

    private func statusBarFilePathMenu() -> NSMenu? {
        guard let url = editor.currentURL, url.isFileURL else { return nil }
        let menu = NSMenu()
        let copyRel = NSMenuItem(title: "Copy Relative Path", action: #selector(copyActiveRelativePath(_:)), keyEquivalent: "")
        copyRel.target = self
        let copyAbs = NSMenuItem(title: "Copy Full Path", action: #selector(copyActiveAbsolutePath(_:)), keyEquivalent: "")
        copyAbs.target = self
        let reveal = NSMenuItem(title: "Reveal in File Tree", action: #selector(revealActiveFileInTree(_:)), keyEquivalent: "")
        reveal.target = self
        menu.items = [copyRel, copyAbs, .separator(), reveal]
        return menu
    }

    @objc private func copyActiveRelativePath(_ sender: Any?) {
        guard let url = editor.currentURL else { return }
        let existingName = DocumentStore.shared.cachedDocument(for: url)?.displayName
        let resolved = Self.statusBarFilePath(for: url, projectURL: projectURL, existingDisplayName: existingName)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(resolved.display, forType: .string)
    }

    @objc private func copyActiveAbsolutePath(_ sender: Any?) {
        guard let url = editor.currentURL else { return }
        let existingName = DocumentStore.shared.cachedDocument(for: url)?.displayName
        let resolved = Self.statusBarFilePath(for: url, projectURL: projectURL, existingDisplayName: existingName)
        guard let fullPath = resolved.fullPath else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(fullPath, forType: .string)
    }

    private func refreshWindowTitle(activeFile: URL?) {
        let name = projectURL?.lastPathComponent
            ?? activeFile?.lastPathComponent
        window?.title = name.map { $0.isEmpty ? "Puzzle" : $0 } ?? "Puzzle"
    }

    var windowTitleForTesting: String { window?.title ?? "" }

    func windowWillClose(_ notification: Notification) {
        dismissPaletteAndReleaseQuickOpenIndex()
        gitRepositoryMonitor?.stop()
        gitRepositoryMonitor = nil
        workspaceFileMonitor?.stop()
        workspaceFileMonitor = nil
        // Release this window's buffers rather than leaving its layout
        // managers attached to them.
        editor.detachAllPanes()
        onClose?(self)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        editor.confirmClose()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        dismissPaletteAndReleaseQuickOpenIndex()
        invalidateDiffPrefetches()
        sidebar.releaseHiddenPanels()
        editor.releaseTransientMemory()
        DocumentStore.shared.releaseTransientMemory()
        // Nothing is drawing file rows while the window is in the Dock.
        FileIcons.releaseTransientMemory()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        updateTitlebarGeometry()
        // Coming back from somewhere else — a terminal, most likely. Anything
        // resolved once for this project could have been changed out there
        // where no file inside .git would show it: `git config --global
        // user.name` is the case that started this.
        GitService.forgetRepositoryInfo()
        sidebar.refreshGitPanelIfLoaded()
        refreshGit(requireFollowUp: true)
    }

    /// The app came back from somewhere else. The rows behind the one on screen
    /// are read once, when their project joins the window; this is the moment
    /// they are most likely to be wrong — a commit, a checkout or a push in
    /// another project's own terminal shows nowhere else.
    ///
    /// Tied to the app becoming active rather than to this window becoming key:
    /// a window becomes key again after every alert and sheet, and each sweep
    /// is a full status walk of every other project.
    @objc func applicationDidBecomeActive(_ notification: Notification? = nil) {
        summarySweepCountForTesting += 1
        refreshProjectSummaries(all: true)
    }

    func windowDidResize(_ notification: Notification) {
        updateTitlebarGeometry()
    }

    /// The buttons come home only once the window is out of full screen,
    /// after the last resize of the way back.
    func windowDidExitFullScreen(_ notification: Notification) {
        updateTitlebarGeometry()
    }

    /// Where the project strip starts: beside the traffic lights, or — in
    /// full screen, where they are gone from this window and only slide in
    /// over it on demand — where the first of them stood, so the strip takes
    /// their place rather than leaving it empty.
    private var titlebarLeadingInsets = (besideLights: CGFloat(78), withoutLights: CGFloat(20))

    func windowWillEnterFullScreen(_ notification: Notification) {
        root.setTitlebarLeadingInset(titlebarLeadingInsets.withoutLights)
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        root.setTitlebarLeadingInset(titlebarLeadingInsets.besideLights)
    }

    /// Taking away the display a full-screen window is on strands it: AppKit
    /// shrinks it to nothing, on no display, and leaves it in full screen.
    /// Nothing shows it, and the menu with Exit Full Screen in it is hidden.
    /// It is looked at once the displays have settled, so a window macOS has
    /// moved to another display by then is left alone; one still on none is
    /// taken out of full screen, which puts it back on a display at the size
    /// it had before.
    private var strandedCheck: DispatchWorkItem?

    @objc private func screenParametersChanged(_ notification: Notification) {
        strandedCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in self?.leaveFullScreenIfStranded() }
        strandedCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: check)
    }

    @discardableResult
    func leaveFullScreenIfStranded() -> Bool {
        guard let window, window.styleMask.contains(.fullScreen),
              Self.isStranded(window.frame, on: NSScreen.screens.map(\.frame)) else { return false }
        window.toggleFullScreen(nil)
        return true
    }

    /// On no display: shrunk to nothing, or somewhere no display reaches.
    static func isStranded(_ frame: NSRect, on screens: [NSRect]) -> Bool {
        frame.width < 1 || frame.height < 1 || !screens.contains { $0.intersects(frame) }
    }

    private func updateTitlebarGeometry() {
        // In full screen the traffic lights move to a title bar window of
        // their own, which slides in over this one, and on the way there they
        // stand wherever the animation has them. Measured then, they sat a
        // whole screen below this window's top: the tab row was made that
        // tall, the window grew to hold it, and every resize doubled it until
        // AppKit threw. In full screen they say nothing about this window,
        // and the row keeps the height it had beside them.
        guard let window, !window.styleMask.contains(.fullScreen),
              let closeButton = window.standardWindowButton(.closeButton),
              closeButton.window === window else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        let buttonRect = closeButton.convert(closeButton.bounds, to: nil)
        let top = max(0, window.frame.height - buttonRect.maxY)
        let height = closeButton.bounds.height
        guard height > 0 else { return }

        trafficLightTopInset = top
        trafficLightHeight = height
        let fileTabHeight = top * 2 + height
        editor.setTabRowHeight(fileTabHeight)
        sidebar.setFileTabHeight(fileTabHeight)
        root.setTabRowHeight(fileTabHeight)
        // The sidebar's toggle, and the project/branch strip after it, start
        // after the last traffic light rather than at a guessed offset — the
        // buttons move with the system metrics.
        let lastButton = window.standardWindowButton(.zoomButton) ?? closeButton
        let trailing = lastButton.convert(lastButton.bounds, to: nil).maxX
        titlebarLeadingInsets = (trailing + 10, buttonRect.minX)
        root.setTitlebarLeadingInset(titlebarLeadingInsets.besideLights)
    }

    func releaseTransientMemory() {
        // Rebuilt in well under a second the next time ⌘P is used, and on a
        // large checkout it is the biggest thing this window holds.
        dismissPaletteAndReleaseQuickOpenIndex()
        sidebar.releaseHiddenPanels()
        editor.releaseTransientMemory()
    }

    // MARK: - Project

    /// The projects this window holds, in the order their tabs appear. A window
    /// shows one at a time; `projectURL` is whichever that is.
    private(set) var projects: [URL] = []

    // MARK: - Session

    /// What this window holds, to be put back at the next launch: its
    /// projects in order, the one showing (none if all are folded away),
    /// where the window was, and its sidebar.
    struct Session: Codable, Equatable {
        var projects: [String]
        var showing: String?
        var frame: String?
        var sidebarWidth: Double?
        var sidebarCollapsed: Bool?
        var inactiveSidebarWidths: [String: Double]?
    }

    var session: Session {
        Session(projects: projects.map(\.path),
                showing: projectURL?.path,
                frame: window.map { NSStringFromRect($0.frame) },
                sidebarWidth: Double(root.sidebarWidth),
                sidebarCollapsed: root.sidebarCollapsed,
                inactiveSidebarWidths: inactiveSidebarWidths.isEmpty ? nil : inactiveSidebarWidths)
    }

    /// Where a window saved by `session` stood, if any of it is still on a
    /// screen: a display unplugged since must not leave it out of reach.
    static func restorableFrame(_ session: Session, screens: [NSRect]) -> NSRect? {
        guard let saved = session.frame.map(NSRectFromString),
              saved.width >= 200, saved.height >= 150,
              screens.contains(where: { $0.intersection(saved).width >= 100
                                        && $0.intersection(saved).height >= 60 })
        else { return nil }
        return saved
    }

    /// Put back a window saved by `session`: the projects still on disk, in
    /// their order, and the one that was showing opened. Only that one loads;
    /// the others are read for their rows, as when a window holds several.
    func restore(_ session: Session) {
        if let width = session.sidebarWidth {
            window?.contentView?.layoutSubtreeIfNeeded()
            root.setSidebarWidth(CGFloat(width))
        }
        let savedWidths: [String: Double] = (session.inactiveSidebarWidths ?? [:]).reduce(into: [:]) { result, entry in
            let canonical = URL(fileURLWithPath: entry.key).standardizedFileURL.resolvingSymlinksInPath().path
            result[canonical] = entry.value
        }
        for path in session.projects {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            if !projects.contains(url) { projects.append(url) }
            if let width = savedWidths[url.path] {
                inactiveSidebarWidths[url.path] = width
            }
        }
        updateSidebarVisibility()
        let showing = session.showing.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        }
        if let showing, projects.contains(showing) {
            // An inactive path may now resolve to the active directory.
            // Keep the width already restored on the root in that case.
            if session.sidebarWidth != nil { inactiveSidebarWidths[showing.path] = nil }
            activateProject(showing)
        } else {
            refreshProjectTabs()
        }
        if session.sidebarCollapsed == true, projectURL != nil { root.setSidebarCollapsed(true) }
    }
    /// Told when the list or the active project changes, so the strip redraws.
    var onProjectsChanged: (() -> Void)?

    /// Add a project to this window and switch to it. One already here just
    /// becomes the active one.
    func openProject(_ url: URL) {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        if !projects.contains(resolved) { projects.append(resolved) }
        updateSidebarVisibility()
        activateProject(resolved)
    }

    /// Switch to a project this window already holds.
    ///
    /// The editor is emptied first: nothing of the previous project is carried
    /// across. Its tabs are kept, though — which files, the one on screen and
    /// where each caret was — and put back when the window returns to it.
    ///
    /// A tab that will not close — a file changed on disk under an edit, and
    /// the user cancelled the question that asks which to keep — keeps the
    /// project it belongs to on screen. Switching anyway left that file open
    /// in the next project, its gutter and blame read against the wrong
    /// repository.
    func activateProject(_ url: URL) {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard projects.contains(resolved) else { return }
        if projectURL != resolved {
            guard leaveProjectTabs() else { return }
            if let width = inactiveSidebarWidths.removeValue(forKey: resolved.path) {
                root.setSidebarWidth(CGFloat(width), animated: true)
            }
        }
        loadProject(resolved)
        if let session = tabSessions.removeValue(forKey: resolved) {
            editor.restoreTabs(session)
        }
    }

    /// The tabs each project had open when this window last left it, put back
    /// when it returns. Kept while the window lives; a project closed out of
    /// the window takes its tabs with it.
    private var tabSessions: [URL: EditorViewController.TabSession] = [:]
    // The active project's width lives on the root, including during a slide.
    // Projects with no tabs still have a width of their own.
    private var inactiveSidebarWidths: [String: Double] = [:]

    /// Empty the editor to leave the project on screen, keeping its tabs to
    /// come back to. False when a tab would not close: the project stays, and
    /// so do the tabs that had already closed — tabs close from the right, and
    /// those were otherwise lost, not even on ⇧⌘T's list.
    private func leaveProjectTabs() -> Bool {
        let session = editor.tabSession()
        guard editor.closeAllTabs(reopenable: false) else { return false }
        if let leaving = projectURL, projects.contains(leaving) {
            tabSessions[leaving] = session.isEmpty ? nil : session
            inactiveSidebarWidths[leaving.path] = Double(root.sidebarWidth)
        }
        return true
    }

    var tabSessionProjectsForTesting: Set<URL> { Set(tabSessions.keys) }

    private func loadProject(_ url: URL) {
        // Where the repository root is and who commits from it are resolved
        // once per project and then reused; a new project resolves its own.
        GitService.forgetRepositoryInfo()
        gitRepositoryMonitor?.stop()
        gitRepositoryMonitor = nil
        workspaceFileMonitor?.stop()
        workspaceFileMonitor = nil
        projectURL = url
        invalidateDiffPrefetches()
        dismissPaletteAndReleaseQuickOpenIndex()
        editor.hasProject = true
        editor.repositoryRoot = url
        RecentProjects.shared.add(url)
        sidebar.fileTree.setRoot(url)
        // Empty until this project's own refresh lands: the column must not
        // keep showing what the project being left had changed.
        sidebar.clearChanges(for: url)
        sidebar.setDirectory(url)
        // Show the name straight away; the branch follows the Git refresh.
        sidebar.setProjectTitle(project: url.lastPathComponent, branch: "")
        root.statusBar.setProjectAvailable(true)
        refreshWindowTitle(activeFile: nil)
        refreshGit()
        // Opened or switched to: find out what its remote has now. This
        // project only, and not again if it was fetched a moment ago — nor
        // while one is already out, or a pull, which brings the remote down
        // itself, is running.
        if remoteSync[url] == nil,
           BackgroundFetch.fetchIfDue(url, started: { [weak self] in
               // It gets the queue, which can be well after it was asked for:
               // fetches run one at a time, behind other projects' remotes.
               // A pull already waiting for it keeps the mark as it is.
               guard let self, case .fetchQueued = self.remoteSync[url] else { return }
               self.setRemoteSync(url, .fetching(since: Date()))
           }, finished: { [weak self] moved in
               guard let self else { return }
               if case .pullAfterFetch = self.remoteSync[url] {
                   // The pull takes the mark over, so the band runs on
                   // without a break.
                   self.startPull(url)
               } else {
                   self.setRemoteSync(url, nil)
               }
               if moved, self.projectURL == url { self.remoteRefsMoved() }
           }) {
            // Out from the moment it is queued, not from when it starts: a
            // pull clicked while it waits its turn waits for it too, rather
            // than running beside it in the same repository.
            setRemoteSync(url, .fetchQueued)
        }
        gitRepositoryMonitor = GitRepositoryMonitor(directory: url) { [weak self] in
            guard let self, self.projectURL == url else { return }
            self.refreshExternalGitState()
        }
        workspaceFileMonitor = WorkspaceFileMonitor(directory: url) { [weak self] paths, date in
            guard let self, self.projectURL == url else { return }
            let reloaded = DocumentStore.shared.reloadExternalChanges(
                at: paths, observedAt: date)
            self.sidebar.fileTree.refresh(changedURLs: paths)
            self.sidebar.refreshGitPanelIfLoaded()
            self.refreshGit(requireFollowUp: true)
            reloaded.forEach { self.editor.invalidateBlame(for: $0) }
        }
        onProjectsChanged?()
    }

    /// Synchronize every Git-derived surface after another process changes the
    /// repository, and when Puzzle becomes active after such a change.
    func refreshExternalGitState() {
        guard let projectURL else { return }
        invalidateDiffPrefetches()
        // Something changed inside .git — possibly the repository's own
        // `user.name`, which is otherwise resolved once and reused.
        GitService.forgetRepositoryInfo()
        let reloaded = DocumentStore.shared.reloadExternalChanges(at: [projectURL])
        sidebar.fileTree.refresh(changedURLs: [projectURL])
        sidebar.refreshGitPanelIfLoaded()
        refreshGit(requireFollowUp: true)
        if reloaded.isEmpty {
            editor.invalidateBlame()
        } else {
            reloaded.forEach { editor.invalidateBlame(for: $0) }
        }
        editor.refreshGitLineChanges()
    }

    /// Show a file's git diff in the editor, coloured by DiffHighlighter.
    /// The diff is a virtual document, so it opens as a normal (read-only) tab.
    /// True when a path is a picture we can preview. `git diff` on a binary just
    /// says "Binary files differ", so showing the image itself is far more useful.
    private static func isImage(_ path: String) -> Bool {
        Document.imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Media is the same case: `git diff` on a video says "Binary files
    /// differ", and the player is what anyone clicking the row wanted.
    private static func isPlayable(_ path: String) -> Bool {
        Document.mediaExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    func showDiff(for entry: GitService.Status.Entry, in directory: URL) {
        // Images and media preview instead of diffing — the same view the file
        // tree gives.
        if Self.isImage(entry.path) || Self.isPlayable(entry.path) {
            let fileURL = directory.appendingPathComponent(entry.path)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                editor.open(url: fileURL)
                return
            }
            // Deleted: nothing on disk to show, so the preview shows the last
            // version Git holds. Only when it holds none is it the diff, which
            // for a picture says no more than "Binary files differ".
            openGitVersion(in: directory, failureTitle: "Unable to open deleted file", read: {
                guard let version = GitService.deletedVersion(of: entry, in: directory) else {
                    return nil
                }
                return (version.blob, Self.commitBlobURL(repository: directory,
                                                         commit: version.id, path: entry.path))
            }, otherwise: { [weak self] in self?.showTextDiff(for: entry, in: directory) })
            return
        }
        showTextDiff(for: entry, in: directory)
    }

    private func showTextDiff(for entry: GitService.Status.Entry, in directory: URL) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let content = Self.changeDiffContent(for: entry, in: directory)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.projectURL == directory else { return }
                self.showDiffContent(content, at: self.diffPreviewURL(in: directory,
                                                                      path: entry.path))
            }
        }
    }

    /// What a Changes row opens: the file's diff as it stands now.
    private static func changeDiffContent(for entry: GitService.Status.Entry,
                                          in directory: URL) -> DocumentStore.VirtualContent {
        DocumentStore.VirtualContent(
            text: GitService.diff(for: entry, in: directory, wholeFile: true),
            displayName: DocumentStore.diffName(path: entry.path, commit: nil),
            // A picture that is also source: the diff tab shows both versions
            // above the diff itself.
            svgSides: GitService.svgDiffSides(for: entry.path, in: directory))
    }

    /// Replace any previous diff at `url`, so re-clicking refreshes it.
    private func showDiffContent(_ content: DocumentStore.VirtualContent, at url: URL,
                                 atLastChange: Bool = false) {
        let document = DocumentStore.shared.setVirtualDocument(
            url: url, text: content.text, displayName: content.displayName)
        document.svgDiffSides = content.svgSides
        editor.open(url: url, replacingContent: true, atLastChange: atLastChange)
    }

    private struct ChangeEntrySignature: Equatable {
        let size: Int?
        let modified: Date?
        let indexModified: Date?
    }

    private struct DiffStepLanding {
        let path: String
        let content: DocumentStore.VirtualContent
        let signature: ChangeEntrySignature?
    }

    private enum DiffPrefetchState {
        case loading([() -> Void])
        case ready(DiffStepLanding?)
    }

    private struct DiffStepPrefetch {
        let generation: Int
        let directory: URL
        let fromURL: URL
        let entriesSnapshot: [GitService.Status.Entry]
        var state: DiffPrefetchState
    }

    private func invalidateDiffPrefetches() {
        diffPrefetchGeneration += 1
        diffStepPrefetches.removeAll()
        if waitingPrefetchGeneration != nil {
            waitingPrefetchGeneration = nil
            isSteppingPastDiff = false
        }
    }

    private static func changeEntrySignature(for path: String,
                                             in directory: URL) -> ChangeEntrySignature {
        let fileURL = directory.appendingPathComponent(path)
        let fileValues = try? fileURL.resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey])
        let indexURL = directory.appendingPathComponent(".git/index")
        let indexValues = try? indexURL.resourceValues(forKeys: [.contentModificationDateKey])
        return ChangeEntrySignature(
            size: fileValues?.fileSize,
            modified: fileValues?.contentModificationDate,
            indexModified: indexValues?.contentModificationDate)
    }

    private static func resolveNextDiff(
        for tab: OpenTab, entries: [GitService.Status.Entry], in directory: URL, forward: Bool
    ) -> (commit: String?, landing: DiffStepLanding?) {
        typealias Neighbour = (path: String, content: () -> DocumentStore.VirtualContent)
        let commit: String?
        let neighbours: [Neighbour]
        switch tab {
        case .file:
            return (nil, nil)
        case .change(let path):
            commit = nil
            neighbours = Self.beside(path, in: entries, forward: forward, pathOf: \.path).map { entry in
                (entry.path, { Self.changeDiffContent(for: entry, in: directory) })
            }
        case .commitFile(let hash, let path):
            commit = hash
            neighbours = Self.beside(path, in: GitService.files(inCommit: hash, in: directory),
                                     forward: forward, pathOf: \.path).map { file in
                (file.path, { Self.commitDiffContent(commit: hash, path: file.path, in: directory) })
            }
        }
        for file in neighbours where !Self.isImage(file.path) && !Self.isPlayable(file.path) {
            let content = file.content()
            guard DiffHighlighter.hasChanges(in: content.text) else { continue }
            let signature = commit == nil ? changeEntrySignature(for: file.path, in: directory) : nil
            return (commit, DiffStepLanding(path: file.path, content: content, signature: signature))
        }
        return (commit, nil)
    }

    private func prefetchDiffNeighbors(from url: URL, index: Int, count: Int) {
        guard count > 0, let directory = projectURL else { return }
        let tab = Self.openTab(for: url)
        if case .file = tab { return }
        if diffStepPrefetches.values.contains(where: {
            $0.fromURL != url || $0.directory != directory
        }) {
            invalidateDiffPrefetches()
        }
        let entries = sidebar.projectsPanel.changes.entries
        if index == count - 1 {
            startDiffPrefetch(for: url, tab: tab, entries: entries, in: directory, forward: true)
        }
        if index == 0 {
            startDiffPrefetch(for: url, tab: tab, entries: entries, in: directory, forward: false)
        }
    }

    private func startDiffPrefetch(for url: URL, tab: OpenTab, entries: [GitService.Status.Entry],
                                   in directory: URL, forward: Bool) {
        if let existing = diffStepPrefetches[forward],
           existing.directory == directory,
           existing.fromURL == url {
            if case .change = tab, existing.entriesSnapshot != entries {
                // Entries changed since this prefetch started; replace it.
            } else {
                return
            }
        }
        diffPrefetchGeneration += 1
        let generation = diffPrefetchGeneration
        let snapshot: [GitService.Status.Entry]
        if case .change = tab { snapshot = entries } else { snapshot = [] }
        diffStepPrefetches[forward] = DiffStepPrefetch(
            generation: generation, directory: directory, fromURL: url,
            entriesSnapshot: snapshot, state: .loading([]))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let resolved = Self.resolveNextDiff(
                for: tab, entries: snapshot, in: directory, forward: forward)
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      var entry = self.diffStepPrefetches[forward],
                      entry.generation == generation else { return }
                let waiters: [() -> Void]
                if case .loading(let list) = entry.state {
                    waiters = list
                } else {
                    waiters = []
                }
                entry.state = .ready(resolved.landing)
                self.diffStepPrefetches[forward] = entry
                waiters.forEach { $0() }
            }
        }
    }

    private static func isPrefetchFresh(
        _ prefetch: DiffStepPrefetch, landing: DiffStepLanding?,
        directory: URL, url: URL, commit: String?, entries: [GitService.Status.Entry]
    ) -> Bool {
        guard prefetch.directory == directory, prefetch.fromURL == url else { return false }
        if commit == nil {
            guard prefetch.entriesSnapshot == entries else { return false }
            if let landing,
               changeEntrySignature(for: landing.path, in: directory) != landing.signature {
                return false
            }
        }
        return true
    }

    /// A step off the end of `url`'s diff goes on to the file beside it in the
    /// list it belongs to, a commit's files staying within that commit. It
    /// lands on the change nearest the one it left: the first going down, the
    /// last going up. A file with no change to land on — a picture, a binary —
    /// is passed over, and with no file left the step does nothing.
    private func stepPastDiff(_ url: URL, forward: Bool) {
        guard let directory = projectURL, !isSteppingPastDiff else { return }
        let tab = Self.openTab(for: url)
        let commit: String?
        switch tab {
        case .file: return
        case .change: commit = nil
        case .commitFile(let hash, _): commit = hash
        }
        let currentEntries = commit == nil ? sidebar.projectsPanel.changes.entries : []

        func applyLanding(_ landing: DiffStepLanding?) {
            guard let landing, self.projectURL == directory,
                  self.editor.currentURL == url else { return }
            self.showDiffContent(landing.content,
                                 at: self.diffPreviewURL(in: directory, path: landing.path,
                                                         commit: commit),
                                 atLastChange: !forward)
        }

        if let prefetch = diffStepPrefetches[forward],
           prefetch.directory == directory, prefetch.fromURL == url,
           commit != nil || prefetch.entriesSnapshot == currentEntries {
            switch prefetch.state {
            case .ready(let landing):
                if Self.isPrefetchFresh(prefetch, landing: landing, directory: directory,
                                        url: url, commit: commit, entries: currentEntries) {
                    invalidateDiffPrefetches()
                    applyLanding(landing)
                    return
                }
                diffStepPrefetches.removeValue(forKey: forward)
            case .loading(var waiters):
                let generation = prefetch.generation
                isSteppingPastDiff = true
                waitingPrefetchGeneration = generation
                waiters.append { [weak self] in
                    guard let self, self.waitingPrefetchGeneration == generation else { return }
                    self.waitingPrefetchGeneration = nil
                    self.isSteppingPastDiff = false
                    guard let completed = self.diffStepPrefetches[forward],
                          completed.generation == generation,
                          case .ready(let landing) = completed.state else {
                        self.stepPastDiff(url, forward: forward)
                        return
                    }
                    let latestEntries = commit == nil
                        ? self.sidebar.projectsPanel.changes.entries : []
                    if Self.isPrefetchFresh(completed, landing: landing, directory: directory,
                                            url: url, commit: commit, entries: latestEntries) {
                        self.invalidateDiffPrefetches()
                        applyLanding(landing)
                    } else {
                        self.diffStepPrefetches.removeValue(forKey: forward)
                        self.stepPastDiff(url, forward: forward)
                    }
                }
                diffStepPrefetches[forward]?.state = .loading(waiters)
                return
            }
        }

        invalidateDiffPrefetches()
        // Clicks while the file is read would each go one file further.
        isSteppingPastDiff = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let resolved = Self.resolveNextDiff(
                for: tab, entries: currentEntries, in: directory, forward: forward)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isSteppingPastDiff = false
                applyLanding(resolved.landing)
            }
        }
    }

    /// The items after (or before, nearest first) the one at `path`. Nothing
    /// when it is no longer listed: there is no telling what is beside it.
    private static func beside<Item>(_ path: String, in items: [Item], forward: Bool,
                                     pathOf: (Item) -> String) -> [Item] {
        guard let index = items.firstIndex(where: { pathOf($0) == path }) else { return [] }
        return forward ? Array(items[(index + 1)...]) : items[..<index].reversed()
    }
    var isSteppingPastDiffForTesting: Bool { isSteppingPastDiff }

    /// Show how one file changed in a specific commit (History tab).
    func showCommitDiff(commit: GitService.Commit, file: GitService.CommitFile, in directory: URL) {
        // For an image, show the picture as it looked in THAT commit — or, for
        // the commit that deleted it, as the commit before left it.
        if Self.isImage(file.path) {
            let source = file.status == "D" ? commit.shortHash + "^" : commit.shortHash
            openGitVersion(in: directory, failureTitle: "Unable to open history image", read: {
                (GitService.blob(inCommit: source, path: file.path, in: directory),
                 Self.commitBlobURL(repository: directory, commit: source, path: file.path))
            })
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Built the same way the rebuild-from-URL path builds it, so a
            // History tab that is evicted and reopened comes back identical.
            let content = Self.commitDiffContent(commit: commit.shortHash,
                                                 path: file.path, in: directory)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.projectURL == directory else { return }
                self.showDiffContent(content, at: self.diffPreviewURL(
                    in: directory, path: file.path, commit: commit.shortHash))
            }
        }
    }

    /// Opens a version of a file that Git holds and the working tree does not
    /// — a picture as an old commit had it, a deleted file as it last was — in
    /// the preview the file tree gives. That preview reads files, so the blob
    /// is written out to `temp` first.
    ///
    /// `read` runs off the main thread. Nil from it means Git holds no such
    /// version, and `otherwise` runs instead.
    private func openGitVersion(in directory: URL, failureTitle: String,
                                read: @escaping () -> (blob: GitService.BlobResult, temp: URL)?,
                                otherwise: @escaping () -> Void = {}) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let version = read() else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.projectURL == directory else { return }
                    otherwise()
                }
                return
            }
            guard case .data(let data) = version.blob, !data.isEmpty else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.projectURL == directory else { return }
                    let alert = NSAlert()
                    alert.messageText = failureTitle
                    switch version.blob {
                    case .tooLarge(let bytes):
                        alert.informativeText = "The file is "
                            + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                            + ", which exceeds Puzzle's preview limit."
                    case .unavailable(let message):
                        alert.informativeText = message.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .data:
                        alert.informativeText = "Git holds it as an empty file."
                    }
                    alert.runModal()
                }
                return
            }
            do {
                try FileManager.default.createDirectory(
                    at: version.temp.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: version.temp, options: .atomic)
            } catch {
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.projectURL == directory else { return }
                self.editor.open(url: version.temp)
            }
        }
    }

    private func showFileHistory(for file: URL) {
        guard let directory = projectURL else { return }
        let rootPath = directory.standardizedFileURL.path
        let filePath = file.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard filePath.hasPrefix(prefix) else { return }
        let relative = String(filePath.dropFirst(prefix.count))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let commits = GitService.log(file: file, in: directory)
            DispatchQueue.main.async {
                guard let self, self.projectURL == directory else { return }
                let previewURL = self.diffPreviewURL(
                    in: directory, path: relative, commit: "file-history-table")
                self.editor.showFileHistory(FileHistoryModel(
                    tabURL: previewURL,
                    repository: directory,
                    relativePath: relative,
                    displayName: "\(file.lastPathComponent) History",
                    commits: commits))
            }
        }
    }

    /// What a tab shows, read from its URL: a diff tab names its path, and a
    /// commit's diff the commit too. A file's history is not a row anywhere.
    static func openTab(for url: URL) -> OpenTab {
        guard url.scheme == DocumentStore.diffScheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let path = items.first(where: { $0.name == "path" })?.value, !path.isEmpty
        else { return .file }
        let commit = items.first(where: { $0.name == "commit" })?.value ?? ""
        if commit.isEmpty { return .change(path: path) }
        guard commit.allSatisfy(\.isHexDigit) else { return .file }
        return .commitFile(commit: commit, path: path)
    }

    /// Synthetic URL for a Git preview tab. The path identifies a Changes diff;
    /// adding a commit identifies a History diff. Reopening the same identity
    /// refreshes that tab, while different files/commits stay separate.
    private func diffPreviewURL(in directory: URL, path: String,
                                commit: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = DocumentStore.diffScheme
        components.host = ""
        components.path = "/" + directory.path + "/.puzzle-diff-preview"
        components.queryItems = [
            URLQueryItem(name: "window", value: diffPreviewID),
            URLQueryItem(name: "path", value: path),
            URLQueryItem(name: "commit", value: commit),
        ]
        return components.url ?? directory.appendingPathComponent(".puzzle-diff-preview")
    }

    /// Teach the store how to rebuild a diff buffer from its URL, so those
    /// buffers can be evicted under memory pressure like any other.
    ///
    /// Registered once, at launch. History rebuilds byte for byte — a commit
    /// and a path name an immutable diff. A working-tree diff rebuilds as the
    /// diff *now*, which is the same thing clicking its row again would show.
    static func registerDiffContentProvider() {
        DocumentStore.shared.virtualContentProvider = { url in
            guard url.scheme == DocumentStore.diffScheme,
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let path = components.queryItems?
                    .first(where: { $0.name == "path" })?.value,
                  !path.isEmpty else { return nil }
            let directory = URL(fileURLWithPath:
                (url.path as NSString).deletingLastPathComponent)
            let commit = components.queryItems?
                .first(where: { $0.name == "commit" })?.value
            if let commit, !commit.isEmpty {
                return commitDiffContent(commit: commit, path: path, in: directory)
            }
            guard let text = GitService.diff(forPath: path, in: directory,
                                             wholeFile: true) else { return nil }
            return DocumentStore.VirtualContent(
                text: text, displayName: DocumentStore.diffName(path: path, commit: nil),
                svgSides: GitService.svgDiffSides(for: path, in: directory))
        }
    }

    /// What a History row opens: the commit's diff for the file, or — for an
    /// SVG the commit *added* — the file itself with its picture above it.
    ///
    /// A diff that adds a file is every line with a `+` in front of it. For a
    /// picture that is worth nothing: the file as it stands reads better, and
    /// the preview has one version to show rather than two.
    static func commitDiffContent(commit: String, path: String,
                                  in directory: URL) -> DocumentStore.VirtualContent {
        let displayName = DocumentStore.diffName(path: path, commit: commit)
        let sides = GitService.svgDiffSides(inCommit: commit, path: path, in: directory)
        if let sides, sides.before == nil, let after = sides.after,
           let text = String(data: after, encoding: .utf8) {
            return DocumentStore.VirtualContent(text: text, displayName: displayName,
                                                svgSides: sides)
        }
        return DocumentStore.VirtualContent(
            text: GitService.diff(inCommit: commit, path: path, in: directory, wholeFile: true),
            displayName: displayName, svgSides: sides)
    }

    /// Preserve the repository path below the per-commit temp directory. Using
    /// only `lastPathComponent` made `assets/icon.png` collide with
    /// `docs/icon.png`, so opening one could show the other's cached image.
    /// `commit` is whatever pins the contents: a commit, the one before it
    /// (`abc1234^`), or a deleted file's blob id.
    static func commitBlobURL(repository: URL, commit: String, path: String) -> URL {
        let repositoryKey = Data(
            repository.standardizedFileURL.resolvingSymlinksInPath().path.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("puzzle-blobs", isDirectory: true)
            .appendingPathComponent(repositoryKey, isDirectory: true)
            .appendingPathComponent(commit, isDirectory: true)
            .appendingPathComponent(path)
    }

    /// What follows a file reaching disk, whether a tab or a replace wrote it.
    private func fileWasWritten(_ url: URL) {
        invalidateDiffPrefetches()
        editor.invalidateBlame(for: url)
        // Saving settings.json applies the new display config immediately.
        if url.standardizedFileURL == Settings.fileURL.standardizedFileURL {
            Settings.shared.reload()
        }
        scheduleGitRefreshAfterSave()
    }

    /// Saves arrive in bursts now that leaving a buffer writes it — switching
    /// tabs, clicking into the tree, leaving the window. Each git refresh is a
    /// subprocess and a repository walk, so a burst is collapsed into one.
    private func scheduleGitRefreshAfterSave() {
        gitRefreshAfterSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.gitRefreshAfterSave = nil
            self.sidebar.refreshGitPanelIfLoaded()
            self.refreshGit(requireFollowUp: true)
        }
        gitRefreshAfterSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.gitRefreshAfterSaveDelay,
                                      execute: work)
    }
    /// Long enough to swallow a burst of focus changes, short enough that the
    /// panel is current before the user can look at it.
    static let gitRefreshAfterSaveDelay: TimeInterval = 0.4
    private var gitRefreshAfterSave: DispatchWorkItem?

    /// Something committed, pushed or otherwise moved the repository.
    private func gitChanged() {
        invalidateDiffPrefetches()
        refreshGit(requireFollowUp: true)
        editor.invalidateBlame()
        editor.refreshGitLineChanges()
    }

    // MARK: - Syncing with the remote

    /// Where a project stands with its remote, as far as this window has
    /// asked. One state for each project, so a pull cannot be waiting for a
    /// fetch and running at once, nor a fetch be both out and over.
    private enum RemoteSync {
        /// A background fetch is waiting its turn behind other projects'
        /// remotes. Nothing shows yet: it may turn out to have no remote.
        case fetchQueued
        /// The fetch has the repository.
        case fetching(since: Date)
        /// A pull asked for while the fetch was out. The click comes straight
        /// after switching, which is when that fetch runs; the pull goes as
        /// soon as the fetch is done, rather than being turned away, and
        /// rather than running beside it in the same repository.
        case pullAfterFetch
        case pulling(since: Date)

        /// The Git mark shows it.
        var isShown: Bool {
            if case .fetchQueued = self { return false }
            return true
        }

        /// When the mark began showing it, for the minimum. A pull waiting
        /// for a fetch only ever ends in the pull itself, which has its own.
        var shownSince: Date? {
            switch self {
            case .fetching(let since), .pulling(let since): return since
            case .fetchQueued, .pullAfterFetch: return nil
            }
        }
    }

    private var remoteSync: [URL: RemoteSync] = [:]
    /// Projects whose sync ended before the minimum was up: the mark runs on
    /// for the rest of it. Each hold has its own number, so a hold that ends
    /// does not take a later one with it.
    private var syncRunningOn: [URL: Int] = [:]
    private var lastSyncHold = 0
    /// A sync quicker than this would only flicker on the Git mark: the band
    /// runs at least this long, so a fetch that found nothing is still seen
    /// to have happened.
    static var minimumSyncAnimation: TimeInterval = 0.6

    private func setRemoteSync(_ url: URL, _ state: RemoteSync?) {
        if state?.isShown != true, let since = remoteSync[url]?.shownSince {
            let wait = Self.minimumSyncAnimation - Date().timeIntervalSince(since)
            if wait > 0 {
                lastSyncHold += 1
                let hold = lastSyncHold
                syncRunningOn[url] = hold
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, self.syncRunningOn[url] == hold else { return }
                    self.syncRunningOn[url] = nil
                    self.publishSyncing()
                }
            }
        }
        remoteSync[url] = state
        publishSyncing()
    }

    /// Projects whose Git mark shows a sync.
    private var showingSync: Set<URL> {
        Set(remoteSync.filter { $0.value.isShown }.keys).union(syncRunningOn.keys)
    }

    private func publishSyncing() {
        sidebar.setSyncingProjects(Set(showingSync.map(\.path)))
    }

    /// The Git mark on a project's row: bring the remote's commits into the
    /// branch — when that is a fast-forward. Anything else, the branch and
    /// the remote having both moved on or a change in the way, is Git's to
    /// explain and the user's to settle; nothing is merged behind their back.
    ///
    /// On the queue every other command that changes a repository runs on, so
    /// a pull never lands in the middle of a commit.
    private func pullProject(_ url: URL) {
        switch remoteSync[url] {
        case .pulling, .pullAfterFetch:
            // Already on its way: once is enough.
            NSSound.beep()
        case .fetchQueued, .fetching:
            // The fetch may still be waiting for the queue, with nothing on
            // the mark yet: the click is seen to have been taken.
            setRemoteSync(url, .pullAfterFetch)
        case nil:
            startPull(url)
        }
    }

    private func startPull(_ url: URL) {
        setRemoteSync(url, .pulling(since: Date()))
        GitService.operationQueue.async { [weak self] in
            let result = GitService.pull(in: url)
            DispatchQueue.main.async {
                guard let self else { return }
                self.setRemoteSync(url, nil)
                if url == self.projectURL {
                    // Files may have changed under open tabs, HEAD has moved,
                    // and the remote branches with it.
                    self.refreshExternalGitState()
                    self.sidebar.projectsPanel.history.remoteRefsMoved(in: url)
                } else {
                    self.refreshProjectSummaries(all: true)
                }
                if !result.ok { self.presentPullError(result.message, for: url) }
            }
        }
    }

    /// How a failed pull or branch switch is reported. A test answers without
    /// a sheet.
    var presentSyncError: ((_ title: String, _ message: String) -> Void)?

    private func presentPullError(_ message: String, for url: URL) {
        let title = "Couldn't pull “\(url.lastPathComponent)”"
        if let presentSyncError {
            presentSyncError(title, message)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    var syncingForTesting: Set<URL> { showingSync }

    /// A fetch moved a remote-tracking branch. The lists that draw remote
    /// branches read again, and so does the ↑ count, which is measured against
    /// one; the branch checked out and the working tree did not move.
    private func remoteRefsMoved() {
        guard let projectURL else { return }
        sidebar.refreshGitPanelIfLoaded()
        sidebar.projectsPanel.history.remoteRefsMoved(in: projectURL)
        refreshGit(requireFollowUp: true)
    }

    func refreshGit(requireFollowUp: Bool = false) {
        gitRefreshRequestCountForTesting += 1
        invalidateDiffPrefetches()
        guard let projectURL else { return }
        if gitSummaryRefreshInFlight {
            // Coalesced into the one in flight — unless that one no longer
            // counts. A project collapsed and opened again while its refresh
            // was out gets that refresh discarded on arrival; dropping this
            // request as a duplicate of it left the reopened project with no
            // changes, no history and no branch until something else moved.
            if gitSummaryDirectory != projectURL || requireFollowUp
                || gitSummaryGeneration != gitRefreshGeneration {
                gitSummaryRefreshAgain = true
            }
            return
        }
        gitSummaryRefreshInFlight = true
        gitSummaryDirectory = projectURL
        gitRefreshGeneration += 1
        let generation = gitRefreshGeneration
        gitSummaryGeneration = generation
        gitSummaryQueue.async { [weak self] in
            let status = GitService.status(in: projectURL)
            let split = GitService.trackedAndUntracked(in: status)
            let ignored = status.isRepo ? GitService.ignoredPaths(in: projectURL) : []
            DispatchQueue.main.async {
                guard let self else { return }
                self.gitSummaryRefreshInFlight = false
                self.gitSummaryDirectory = nil
                if self.projectURL == projectURL,
                   self.gitRefreshGeneration == generation {
                    self.sidebar.fileTree.setStatus(modified: split.modified,
                                                    untracked: split.untracked,
                                                    ignored: ignored)
                    self.sidebar.setChanges(
                        status.isRepo ? status.entries : [], in: projectURL,
                        state: status.isRepo
                            ? .init(head: status.head, ahead: status.ahead,
                                    hasUpstream: status.hasUpstream, branch: status.branch)
                            : .init())
                    self.sidebar.setProjectTitle(
                        project: projectURL.lastPathComponent,
                        branch: status.isRepo ? status.branch : "")
                    self.root.statusBar.showGitStatus(
                        branch: status.isRepo ? status.branch : nil,
                        changes: status.isRepo ? status.entries.count : 0)
                    // The row beside the tree says the same thing the title
                    // strip does, and hears it at the same moment.
                    self.noteSummary(branch: status.isRepo ? status.branch : "",
                                     user: status.isRepo ? status.userName : "",
                                     changes: status.isRepo ? status.entries.count : 0,
                                     for: projectURL)
                    // A folder that is not a repository has no branch to name,
                    // and must not keep the last repository's.
                    self.window?.subtitle = status.isRepo
                        ? "\(projectURL.lastPathComponent) — \(status.branch)" : ""
                }
                if self.gitSummaryRefreshAgain {
                    self.gitSummaryRefreshAgain = false
                    self.refreshGit()
                }
            }
        }
    }

    /// The recents in a dialog over the window, listed and handled as the
    /// start page lists them. A click on Recent Projects while it is up lands on the
    /// dimming over the window and only closes it.
    @objc private func showRecentProjects(_ sender: Any?) {
        if recentProjectsPanel.isShown {
            recentProjectsPanel.dismiss()
            return
        }
        guard let window else { return }
        recentProjectsPanel.present(over: window)
    }
    private lazy var recentProjectsPanel: RecentProjectsPanel = {
        let panel = RecentProjectsPanel()
        panel.onOpen = { [weak self] urls in self?.openSelection(urls) }
        return panel
    }()
    var recentProjectsPanelForTesting: RecentProjectsPanel { recentProjectsPanel }
    /// Open the Recent Projects panel with the test window's focus intact.
    func showRecentProjectsForTesting() {
        showRecentProjects(nil)
    }

    /// The panel goes away only for a window that holds no projects at all —
    /// a brand new one, or the last project closed.
    ///
    /// Not merely "no project expanded". Clicking the project on show collapses
    /// it and brings the start page back, and the window still holds it: the
    /// Projects list in that panel is where it is clicked open again. Hiding
    /// the panel there strands a window with one project in it, with no way
    /// back to the project it still has.
    private func updateSidebarVisibility() {
        root.setSidebarHidden(editor.showsWelcome && projects.isEmpty)
    }

    @objc func toggleProjectTerminal(_ sender: Any?) { editor.toggleTerminal() }

    @objc private func openNewWindow(_ sender: Any?) { (NSApp.delegate as? AppDelegate)?.newWindow(sender) }

    @objc private func toggleProjectSearch(_ sender: Any?) {
        guard hasProject else { return }
        if sidebar.visiblePanel == .search, !root.sidebarCollapsed {
            showFiles(sender)
        } else {
            findInFolder(sender)
        }
    }

    // MARK: - Quick Open / Go to Line

    /// ⌘P. Build the index off the main thread and keep it between nearby uses,
    /// so typing stays responsive on a big checkout.
    @objc func quickOpen(_ sender: Any?) {
        guard let directory = projectURL, let window else { return }
        let panel = ensurePalette()
        isQuickOpenActive = true
        quickOpenIndexIdleWork?.cancel()
        quickOpenIndexIdleWork = nil
        panel.configure(placeholder: "Search files by name",
                        hint: "Type to filter · ↑↓ to choose · ↩ to open · esc to dismiss")
        panel.onQueryChanged = { [weak self, weak panel] query in
            guard let self, let panel else { return }
            panel.setItems(self.quickOpenItems(matching: query))
        }
        panel.onAccept = { [weak self, weak panel] item in
            panel?.dismiss()
            guard let self, let url = item?.value else { return }
            self.editor.open(url: url)
        }
        panel.setQuery("")
        panel.onDismiss = { [weak self] in
            self?.finishQuickOpen()
        }
        panel.present(over: window)
        refreshQuickOpenIndex(for: directory)
    }

    private func finishQuickOpen() {
        guard isQuickOpenActive else { return }
        isQuickOpenActive = false
        let timeout = Self.quickOpenIndexIdleTimeout
        guard timeout > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isQuickOpenActive else { return }
            self.quickOpenIndexIdleWork = nil
            self.releaseQuickOpenIndex()
        }
        quickOpenIndexIdleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func releaseQuickOpenIndex() {
        quickOpenIndexIdleWork?.cancel()
        quickOpenIndexIdleWork = nil
        quickOpenIndexGeneration += 1
        quickOpenIndex.removeAll(keepingCapacity: false)
    }

    private func dismissPaletteAndReleaseQuickOpenIndex() {
        isQuickOpenActive = false
        palette?.dismiss()
        releaseQuickOpenIndex()
    }

    /// ⌘L. Same panel, no list: a line (or `line:column`) to jump to.
    @objc func goToLine(_ sender: Any?) {
        guard let window, editor.hasOpenDocument else { return }
        finishQuickOpen()
        let panel = ensurePalette()
        panel.configure(placeholder: "Line number",
                        hint: "Type a line, or line:column · ↩ to jump · esc to dismiss")
        panel.onQueryChanged = { [weak panel] _ in panel?.setItems([]) }
        panel.onAccept = { [weak self, weak panel] _ in
            guard let self, let panel else { return }
            guard let target = QuickOpen.lineTarget(panel.query) else { return }
            panel.dismiss()
            self.editor.jumpToLine(target.line, column: target.column)
        }
        panel.setQuery("")
        panel.setItems([])
        panel.onDismiss = nil
        panel.present(over: window)
    }

    @objc func goToSymbol(_ sender: Any?) {
        guard let window, let doc = editor.activeDocument, !doc.isPreviewOnly else { return }
        finishQuickOpen()
        let symbols = SymbolOutline.extract(from: doc.text, languageSpec: doc.languageSpec)
        let panel = ensurePalette()
        panel.configure(placeholder: "Go to symbol in file",
                        hint: "Type to filter · ↑↓ to choose · ↩ to jump · esc to dismiss")
        func makeItems(_ list: [SymbolOutline.Symbol]) -> [PalettePanel.Item] {
            list.map { sym in
                let encoded = URL(string: "puzzle-symbol://\(sym.line):\(sym.column)")
                return PalettePanel.Item(title: "\(sym.kind)  \(sym.name)",
                                         detail: "Line \(sym.line)",
                                         value: encoded)
            }
        }
        panel.onQueryChanged = { [weak panel] query in
            panel?.setItems(makeItems(SymbolOutline.filter(symbols, query: query)))
        }
        panel.onAccept = { [weak self, weak panel] item in
            guard let self, let panel, let url = item?.value,
                  let host = url.host, let line = Int(host) else { return }
            let col = url.port ?? 1
            panel.dismiss()
            self.editor.jumpToLine(line, column: col)
        }
        panel.setQuery("")
        panel.setItems(makeItems(symbols))
        panel.onDismiss = nil
        panel.present(over: window)
    }

    var quickOpenIndexForTesting: [String] { quickOpenIndex }
    var quickOpenIndexInFlightForTesting: Bool { quickOpenIndexInFlight }
    var paletteForTesting: PalettePanel? { palette }

    private func ensurePalette() -> PalettePanel {
        if let palette { return palette }
        let made = PalettePanel()
        palette = made
        return made
    }

    private func quickOpenItems(matching query: String) -> [PalettePanel.Item] {
        guard let directory = projectURL else { return [] }
        return QuickOpen.matches(quickOpenIndex, query: query).map { path in
            PalettePanel.Item(title: (path as NSString).lastPathComponent,
                              detail: (path as NSString).deletingLastPathComponent,
                              value: directory.appendingPathComponent(path))
        }
    }

    private func refreshQuickOpenIndex(for directory: URL) {
        guard !quickOpenIndexInFlight else { return }
        quickOpenIndexInFlight = true
        let generation = quickOpenIndexGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let paths = QuickOpen.index(in: directory)
            DispatchQueue.main.async {
                guard let self else { return }
                // Down before anything else: left up by an index that came back
                // for a project no longer on screen, it turned every later ⌘P
                // in this window away, and the list stayed empty for good.
                self.quickOpenIndexInFlight = false
                guard self.quickOpenIndexGeneration == generation, self.projectURL == directory else {
                    // A new ⌘P session may be waiting on the previous read.
                    if self.isQuickOpenActive, let current = self.projectURL {
                        self.refreshQuickOpenIndex(for: current)
                    }
                    return
                }
                self.quickOpenIndex = paths
                guard self.isQuickOpenActive, let palette = self.palette, palette.isVisible else { return }
                palette.setItems(self.quickOpenItems(matching: palette.query))
            }
        }
    }

    func summaryBranchForTesting(for url: URL) -> String? {
        projectSummaries[url.standardizedFileURL.resolvingSymlinksInPath()]?.branch
    }

    /// Re-apply fonts/metrics after settings.json changes.
    func refreshDisplay() {
        editor.refreshDisplay()
        sidebar.refreshFonts()
        root.refreshAppearance()
    }

    // MARK: - Menu actions (reached via the responder chain)

    /// Set when this window has no project yet (the welcome screen) — then
    /// "Open Folder" fills this window instead of spawning another empty one.
    var hasProject: Bool { projectURL != nil }

    /// The app routes both files and folders to an existing project first.
    var onOpenRequested: (([URL]) -> Void)?

    func openSelection(_ urls: [URL]) {
        if let handler = onOpenRequested {
            handler(urls)
            return
        }
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                openProject(url)
            } else {
                if !hasProject { openProject(url.deletingLastPathComponent()) }
                editor.open(url: url)
            }
        }
    }

    /// Take a project out of this window.
    ///
    /// Closing the one being shown moves to a neighbour — the tabs of the
    /// project being left close either way. Closing the last one empties the
    /// window back to the welcome screen rather than leaving a tree and a Git
    /// panel pointing at a project that is no longer here.
    func closeProject(_ url: URL) {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let index = projects.firstIndex(of: resolved) else { return }
        let wasShowing = projectURL == resolved
        // The project on screen goes only once its tabs have: one that will
        // not close keeps the project, its row and its other tabs where they
        // are.
        if wasShowing {
            guard editor.closeAllTabs() else { return }
        }
        projects.remove(at: index)
        tabSessions[resolved] = nil
        inactiveSidebarWidths[resolved.path] = nil
        editor.closeTerminal(for: resolved)
        defer { updateSidebarVisibility() }
        // A summary outliving its project was also a wrong one: the sweep reads
        // only projects with none, so the same folder added back later showed
        // the branch and count it had when it was closed.
        projectSummaries[resolved] = nil
        guard wasShowing else {
            refreshProjectTabs()
            return
        }
        guard let next = projects.indices.contains(index)
                ? projects[index] : projects.last else {
            closeLastProject()
            return
        }
        activateProject(next)
    }

    /// Show no project, while keeping the window's list of them.
    ///
    /// The window is then what it is before any project is opened — the start
    /// page, and the recent projects on it — except that the rows are still
    /// there to come back to, and the project's tabs with them.
    func deactivateProject() {
        guard projectURL != nil, leaveProjectTabs(), clearProject() else { return }
        refreshProjectTabs()
    }

    private func closeLastProject() {
        clearProject()
        refreshProjectTabs()
    }

    /// Put the window back to having nothing open: no tabs, no monitors, no
    /// tree, no Git. Whether any projects remain in the list is the caller's
    /// business. Nothing changes if a tab will not close.
    @discardableResult
    private func clearProject() -> Bool {
        guard editor.closeAllTabs() else { return false }
        gitRepositoryMonitor?.stop()
        gitRepositoryMonitor = nil
        workspaceFileMonitor?.stop()
        workspaceFileMonitor = nil
        GitService.forgetRepositoryInfo()
        projectURL = nil
        invalidateDiffPrefetches()
        dismissPaletteAndReleaseQuickOpenIndex()
        editor.hasProject = false
        editor.repositoryRoot = nil
        sidebar.fileTree.clearRoot()
        sidebar.clearChanges(for: nil)
        sidebar.setDirectory(nil)
        sidebar.setProjectTitle(project: "", branch: "")
        root.statusBar.showGitStatus(branch: nil, changes: 0)
        root.statusBar.setProjectAvailable(false)
        // Bumping the generation discards a refresh that is already in flight,
        // which would otherwise arrive and speak for a project that is no
        // longer on screen.
        gitRefreshGeneration += 1
        window?.subtitle = ""
        refreshWindowTitle(activeFile: nil)
        return true
    }

    /// What each row says after the project's name: the branch it is on, who
    /// commits there, and how many files it has changed. The project on screen
    /// keeps its entry current from every Git refresh; the others are read
    /// once, when they join the window.
    private var projectSummaries: [URL: ProjectSummary] = [:]
    /// Summaries of the projects behind the one on screen are read here, off
    /// the queue that project's own history and commit files are read on, so
    /// a sweep over several large repositories does not hold those up.
    private static let summaryQueue = DispatchQueue(label: "app.puzzle.git-summaries",
                                                    qos: .utility)
    struct ProjectSummary: Equatable {
        var branch: String
        var user: String
        var changes: Int
    }

    private func refreshProjectTabs() {
        sidebar.setProjects(
            projects.map { (name: $0.lastPathComponent,
                            branch: projectSummaries[$0]?.branch ?? "",
                            user: projectSummaries[$0]?.user ?? "",
                            changes: projectSummaries[$0]?.changes ?? 0,
                            path: $0.path) },
            active: projectURL.flatMap { projects.firstIndex(of: $0) })
        refreshProjectSummaries()
    }

    /// `all` re-reads every project rather than only the ones never read. The
    /// project on screen is never in that sweep: its own refresh has just run
    /// and knows more than a summary does.
    private func refreshProjectSummaries(all: Bool = false) {
        let wanted = all
            ? projects.filter { $0 != projectURL }
            : projects.filter { projectSummaries[$0] == nil }
        guard !wanted.isEmpty else { return }
        Self.summaryQueue.async { [weak self] in
            // One status walk each, giving both the branch and the count. The
            // count is the same number the project on screen reports from its
            // own refresh, so a row does not change meaning when it is opened.
            let found = wanted.map { url -> (URL, ProjectSummary) in
                let status = GitService.status(in: url)
                return (url, ProjectSummary(branch: status.isRepo ? status.branch : "",
                                            user: status.isRepo ? status.userName : "",
                                            changes: status.isRepo ? status.entries.count : 0))
            }
            DispatchQueue.main.async { self?.applySummaries(found) }
        }
    }

    private func applySummaries(_ found: [(URL, ProjectSummary)]) {
        var changed = false
        // The project on screen may have been opened while the sweep was
        // reading it; its own refresh is newer than this snapshot and must not
        // be replaced by it. One closed while the sweep was out has no row to
        // describe, and its summary must not come back with the result.
        for (url, summary) in found
        where url != projectURL && projects.contains(url) && projectSummaries[url] != summary {
            projectSummaries[url] = summary
            changed = true
        }
        if changed { refreshProjectTabs() }
    }

    /// Hand the window a summary as a sweep would, for a project by URL.
    func applySummaryForTesting(branch: String, changes: Int, for url: URL) {
        applySummaries([(url.standardizedFileURL.resolvingSymlinksInPath(),
                         ProjectSummary(branch: branch, user: "", changes: changes))])
    }
    func hasSummaryForTesting(for url: URL) -> Bool {
        projectSummaries[url.standardizedFileURL.resolvingSymlinksInPath()] != nil
    }
    /// How many sweeps over the other projects have started.
    private(set) var summarySweepCountForTesting = 0
    /// How many times the project on screen has been asked to re-read Git.
    private(set) var gitRefreshRequestCountForTesting = 0

    /// What the panel reports for the project on screen, which is fresher than
    /// anything cached — it arrives with every Git refresh.
    private func noteSummary(branch: String, user: String, changes: Int, for url: URL) {
        let summary = ProjectSummary(branch: branch, user: user, changes: changes)
        guard projectSummaries[url] != summary else { return }
        projectSummaries[url] = summary
        refreshProjectTabs()
    }

    @objc func openFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        panel.message = "Choose files or a project folder"
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            self?.openSelection(panel.urls)
        }
    }

    @objc func newFile(_ sender: Any?) { editor.newUntitledFile() }
    @objc func saveDocument(_ sender: Any?) { editor.save() }
    @objc func saveDocumentAs(_ sender: Any?) { editor.saveAs() }
    @objc func revertDocument(_ sender: Any?) {
        if !editor.revertCurrentDocument() { NSSound.beep() }
    }
    @objc func toggleReadOnly(_ sender: Any?) { editor.toggleReadOnly() }

    @objc private func toggleLineEnding(_ sender: Any?) {
        guard let doc = editor.activeDocument, !doc.isReadOnly else { return }
        editor.convertLineEnding(to: doc.lineEnding == .lf ? .crlf : .lf)
    }

    @objc private func showEncodingMenu(_ sender: NSView) {
        let menu = NSMenu()
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let options: [(String, String.Encoding)] = [
            ("UTF-8", .utf8),
            ("GB18030 / GBK", gbk),
            ("ISO-8859-1 (Latin-1)", .isoLatin1),
            ("UTF-16", .utf16),
        ]
        for (title, enc) in options {
            let item = NSMenuItem(title: "Reopen as \(title)", action: #selector(encodingChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: enc.rawValue)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func encodingChosen(_ sender: NSMenuItem) {
        guard let raw = (sender.representedObject as? NSNumber)?.uintValue else { return }
        if !editor.reopenWithEncoding(String.Encoding(rawValue: raw)) { NSSound.beep() }
    }

    @objc private func showLanguageMenu(_ sender: NSView) {
        let menu = NSMenu()
        let plain = NSMenuItem(title: "Plain Text", action: #selector(languageChosen(_:)), keyEquivalent: "")
        plain.target = self
        plain.representedObject = ""
        plain.state = editor.activeDocument?.languageSpec == nil ? .on : .off
        menu.addItem(plain)
        menu.addItem(.separator())
        for spec in SyntaxHighlighter.specs where spec.name != "markdown" {
            let item = NSMenuItem(title: spec.display, action: #selector(languageChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = spec.name
            item.state = editor.activeDocument?.languageSpec?.name == spec.name ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func languageChosen(_ sender: NSMenuItem) {
        let name = sender.representedObject as? String ?? ""
        let spec = name.isEmpty ? nil : SyntaxHighlighter.specs.first { $0.name == name }
        editor.setLanguageSpec(spec)
    }
    @objc func goToDefinition(_ sender: Any?) { editor.goToDefinition() }
    @objc func goToMatchingBracket(_ sender: Any?) { editor.goToMatchingBracket() }
    @objc func goBack(_ sender: Any?) { editor.goBack() }
    @objc func goForward(_ sender: Any?) { editor.goForward() }
    @objc func toggleCodeWrapping(_ sender: Any?) { editor.toggleCodeWrapping() }
    @objc func splitEditorRight(_ sender: Any?) { editor.splitEditor() }
    @objc func focusPreviousColumn(_ sender: Any?) { editor.stepColumn(by: -1) }
    @objc func focusNextColumn(_ sender: Any?) { editor.stepColumn(by: 1) }
    @objc func mergeEditorColumn(_ sender: Any?) { editor.mergeActiveColumn() }
    @objc func findInFile(_ sender: Any?) { editor.showFindBar() }
    @objc func findAndReplace(_ sender: Any?) { editor.showFindBar(replacing: true) }
    /// ⌘B: put the sidebar away, or bring it back.
    @objc func toggleSidebar(_ sender: Any?) { root.toggleSidebar() }

    // Named apart from PDFView's own zoomIn(_:), which would otherwise take
    // the command whenever the pages have focus and step by its own factor.
    @objc func zoomInPreview(_ sender: Any?) { editor.zoomablePreview?.zoomIn() }
    @objc func zoomOutPreview(_ sender: Any?) { editor.zoomablePreview?.zoomOut() }
    @objc func zoomPreviewToFit(_ sender: Any?) { editor.zoomablePreview?.zoomToFit() }

    @objc func showSettings(_ sender: Any?) { openSettings() }

    /// ⌘W. With nothing open the window itself closes, so the shortcut never
    /// feels dead.
    @objc func closeTab(_ sender: Any?) {
        guard editor.closeActiveTab() else {
            window?.performClose(sender)
            return
        }
    }
    @objc func selectNextTab(_ sender: Any?) { editor.stepTab(by: 1) }
    @objc func selectPreviousTab(_ sender: Any?) { editor.stepTab(by: -1) }
    @objc func reopenClosedTab(_ sender: Any?) {
        guard !editor.reopenLastClosedTab() else { return }
        NSSound.beep()
    }
    @objc func showFiles(_ sender: Any?) {
        root.showSidebar(); sidebar.showFiles(); root.preserveSidebarWidth()
    }

    @objc func findInFolder(_ sender: Any?) {
        root.showSidebar(); sidebar.showSearch(); root.preserveSidebarWidth()
    }

    @objc func showGit(_ sender: Any?) {
        root.showSidebar(); sidebar.showGit(); root.preserveSidebarWidth()
    }

    /// Open the GUI Settings window.
    func openSettings() {
        SettingsWindowController.shared.show(relativeTo: window)
    }
}

extension WorkspaceWindowController: NSMenuItemValidation {
    /// The Terminal menu asks before it draws itself. With no project open
    /// there is no directory to open a shell in, so the item greys out instead
    /// of being clickable and doing nothing.
    private var isNonEditorTextInputFocused: Bool {
        if editor.isTerminalFocused { return true }
        guard let responder = window?.firstResponder else { return false }
        if responder is PuzzleTextView { return false }
        return responder is NSTextView || responder is NSTextField
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(splitEditorRight(_:)):
            return !isNonEditorTextInputFocused && editor.canSplitEditor
        case #selector(focusPreviousColumn(_:)), #selector(focusNextColumn(_:)), #selector(mergeEditorColumn(_:)):
            return editor.hasMultipleColumns
        case #selector(toggleCodeWrapping(_:)):
            menuItem.state = editor.wrapsCode ? .on : .off
            return !isNonEditorTextInputFocused && editor.canWrapCode
        case #selector(goBack(_:)):
            return !editor.isTerminalFocused && editor.canGoBack
        case #selector(goForward(_:)):
            return !editor.isTerminalFocused && editor.canGoForward
        case #selector(goToDefinition(_:)), #selector(goToMatchingBracket(_:)),
             #selector(goToSymbol(_:)):
            return !isNonEditorTextInputFocused && editor.hasVisibleTextEditor
        case #selector(toggleReadOnly(_:)):
            let doc = editor.activeDocument
            menuItem.state = doc?.isUserReadOnly == true ? .on : .off
            return doc != nil && doc?.isPreviewOnly == false && doc?.isUnsupported == false && doc?.isVirtual == false
        case #selector(saveDocumentAs(_:)):
            let doc = editor.activeDocument
            return doc != nil && doc?.isPreviewOnly == false && doc?.isUnsupported == false && doc?.isVirtual == false
        case #selector(revertDocument(_:)):
            let doc = editor.activeDocument
            return doc != nil && doc?.url.isFileURL == true && doc?.isPreviewOnly == false && doc?.isVirtual == false
        // The start page has no sidebar to put away.
        case #selector(toggleSidebar(_:)):
            return root.canToggleSidebar
        // Only a PDF zooms. Unavailable anywhere else, the keys fall through
        // to whatever else might want them.
        case #selector(zoomInPreview(_:)), #selector(zoomOutPreview(_:)),
             #selector(zoomPreviewToFit(_:)):
            return editor.zoomablePreview != nil
        default:
            return true
        }
    }
}
