import AppKit

/// What the sidebar can be showing: the window's projects, a search across
/// the one on show, or its Git panel.
enum SidebarPanel: CaseIterable { case project, search, git }

/// What the open tab shows, in the terms of the list that frames its row.
enum OpenTab: Equatable {
    /// A file, framed in the tree when the tree lists it; anything else the
    /// sidebar has no row for.
    case file
    /// A working-tree diff, framed in the project's changes.
    case change(path: String)
    /// A commit's diff of one file, framed under that commit, by the
    /// commit's short hash.
    case commitFile(commit: String, path: String)
}

/// Left panel: the projects, a search or Git, running the whole height under
/// the title band. The status bar switches to Search. Swapping panels never
/// changes the panel width.
final class SidebarViewController: NSViewController {
    let fileTree = FileTreeViewController()
    /// Project name + branch beside the traffic lights (the panel owns that
    /// strip of the titlebar because it is the view underneath it).
    let projectTitle = ProjectTitleView()
    /// The Projects panel: the window's projects, with the selected one's tree
    /// expanded under its row.
    private(set) lazy var projectsPanel = ProjectsPanelViewController(fileTree: fileTree)
    /// A project row was chosen, or its ✕ was clicked.
    var onSelectProjectRow: ((Int) -> Void)?
    var onCloseProjectRow: ((Int) -> Void)?
    /// The Git mark on a project row was clicked: pull that project.
    var onPullProjectRow: ((Int) -> Void)?
    // Search and Git each own an outline/table view, scroll view, controls and
    // (for Git) another NSTextView. Most windows never show both panels, so do
    // not build those view trees until the user asks for them.
    private var searchController: SearchViewController?
    private var gitController: GitPanelViewController?
    /// The commit messages a released Git panel held, until the next one is
    /// made.
    private var releasedGitDrafts: [URL: String] = [:]
    private var mountedControllers: [NSViewController] = []
    private var directory: URL?
    /// Selection belongs to the sidebar, including while a heavy panel has
    /// not been created yet or has been released under memory pressure.
    private enum RowSelection {
        case tab(OpenTab)
        case commit(String)
    }
    private var rowSelection: RowSelection?

    var onSearchResult: ((URL, Int) -> Void)?
    var onSearchFile: ((URL) -> Void)?
    var onSearchReplaced: (([URL]) -> Void)?
    var onGitFile: ((URL) -> Void)?
    var onGitDiff: ((GitService.Status.Entry, URL) -> Void)?
    var onGitCommitDiff: ((GitService.Commit, GitService.CommitFile, URL) -> Void)?
    /// A Git panel operation finished in the given project.
    var onGitChanged: ((URL) -> Void)?
    /// The commit line over a project's changes committed or pushed in this
    /// repository — the project on screen, or one the user has since left.
    var onProjectGitChanged: ((URL) -> Void)?

    var onPanelChanged: ((SidebarPanel) -> Void)?

    private let containerView = NSView()
    /// The 1pt line under the traffic-light band.
    private let titleSeparator = FlatView()
    private var containerTopConstraint: NSLayoutConstraint!
    private var projectTitleLeadingConstraint: NSLayoutConstraint!
    /// Which panel is currently visible.
    private(set) var visiblePanel: SidebarPanel = .project {
        didSet { if oldValue != visiblePanel { onPanelChanged?(visiblePanel) } }
    }

    override func loadView() {
        let root = FlatView()
        root.fillColor = Theme.panelBackground

        containerView.translatesAutoresizingMaskIntoConstraints = false
        projectTitle.translatesAutoresizingMaskIntoConstraints = false
        titleSeparator.translatesAutoresizingMaskIntoConstraints = false
        titleSeparator.fillColor = Theme.divider
        root.addSubview(containerView)
        root.addSubview(projectTitle)
        root.addSubview(titleSeparator)

        containerTopConstraint = containerView.topAnchor.constraint(
            equalTo: root.topAnchor, constant: EditorTabBar.defaultRowHeight)
        // Sits in the band the panel leaves empty for the traffic lights; the
        // window controller supplies the real inset once AppKit has laid the
        // buttons out.
        projectTitleLeadingConstraint = projectTitle.leadingAnchor.constraint(
            equalTo: root.leadingAnchor, constant: 78)
        NSLayoutConstraint.activate([
            // Match the editor's first tab row while clearing the traffic lights.
            containerTopConstraint,
            projectTitleLeadingConstraint,
            // The strip is exactly the file-tab band, so its text sits on the
            // traffic lights' centre line.
            projectTitle.topAnchor.constraint(equalTo: root.topAnchor),
            projectTitle.bottomAnchor.constraint(equalTo: containerView.topAnchor),
            projectTitle.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -6),
            titleSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            titleSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            titleSeparator.bottomAnchor.constraint(equalTo: containerView.topAnchor),
            titleSeparator.heightAnchor.constraint(equalToConstant: 1),

            containerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            containerView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        self.view = root

        projectsPanel.onSelect = { [weak self] in self?.onSelectProjectRow?($0) }
        projectsPanel.onClose = { [weak self] in self?.onCloseProjectRow?($0) }
        projectsPanel.onPull = { [weak self] in self?.onPullProjectRow?($0) }
        // The changes column opens a diff the same way the Git panel's list
        // does — it is the same list, beside the tree instead of instead of it.
        projectsPanel.changes.onOpenDiff = { [weak self] entry, directory in
            self?.onGitDiff?(entry, directory)
        }
        // A commit or push from the line over the changes moves everything
        // that reads the repository, the Git panel included.
        projectsPanel.changes.onChanged = { [weak self] directory in
            self?.onProjectGitChanged?(directory)
        }
        // The open button on a change row asks for the file itself, which is
        // the errand the Git panel's own list runs with `onOpenFile`.
        projectsPanel.changes.onOpenFile = { [weak self] url in self?.onGitFile?(url) }
        projectsPanel.history.onOpenFile = { [weak self] url in self?.onGitFile?(url) }
        projectsPanel.history.onSelectCommit = { [weak self] hash in
            self?.selectHistoryCommit(hash)
        }
        // A file inside a commit opens that commit's diff, as it does in the
        // Git panel's own History tab.
        projectsPanel.history.onOpenCommitDiff = { [weak self] commit, file, directory in
            self?.onGitCommitDiff?(commit, file, directory)
        }
        mount(projectsPanel)
        showFiles()
    }

    /// Frame the open tab's row in whichever list holds it — the tree, the
    /// changes or a commit's files — and fly the frame there from the row it
    /// was on.
    func showOpenTab(_ url: URL, as tab: OpenTab) {
        let from = openRowFrame()
        rowSelection = .tab(tab)
        projectsPanel.history.selectedCommit = nil
        if let gitController { synchronizeSelection(in: gitController) }
        fileTree.selectFile(url)
        switch tab {
        case .file:
            projectsPanel.changes.openPath = nil
            projectsPanel.history.openFile = nil
        case .change(let path):
            projectsPanel.history.openFile = nil
            projectsPanel.changes.openPath = path
        case .commitFile(let commit, let path):
            projectsPanel.changes.openPath = nil
            projectsPanel.history.openFile = .init(commit: commit, path: path)
        }
        view.layoutSubtreeIfNeeded()
        let to = openRowFrame()
        RowFrameFlight.fly(in: view, from: from?.rect, to: to?.rect, landingOn: to?.row,
                           scrolling: [from?.clip, to?.clip].compactMap { $0 })
    }

    /// Commit activation owns the same background as an open file, without
    /// opening a different document or changing the commit's toggle action.
    private func selectHistoryCommit(_ hash: String) {
        let from = openRowFrame()
        rowSelection = .commit(hash)
        fileTree.clearSelectedFile()
        projectsPanel.changes.openPath = nil
        projectsPanel.history.openFile = nil
        projectsPanel.history.selectedCommit = hash
        if let gitController { synchronizeSelection(in: gitController) }
        // Off screen there is no background to move.
        guard view.window != nil else { return }
        view.layoutSubtreeIfNeeded()
        let to = openRowFrame()
        RowFrameFlight.fly(in: view, from: from?.rect, to: to?.rect, landingOn: to?.row,
                           scrolling: [from?.clip, to?.clip].compactMap { $0 })
    }

    /// Where the open tab's frame is now: the row that holds it, and the frame
    /// in this view's coordinates, kept inside its list, so a row scrolled
    /// away is flown from the list's edge. Nil while no list on screen has it.
    private func openRowFrame() -> (row: FlatRowView?, rect: NSRect, clip: NSClipView?)? {
        var lists: [(NSTableView, Int?)] = [
            (fileTree.openRowTable, fileTree.openRowIndex),
            (projectsPanel.changes.openRowTable, projectsPanel.changes.openRowIndex),
            (projectsPanel.history.openRowTable, projectsPanel.history.openRowIndex),
        ]
        if let gitController {
            lists.append((gitController.openRowTable, gitController.openRowIndex))
        }
        for (table, index) in lists {
            guard let index, table.window != nil, !table.isHiddenOrHasHiddenAncestor
            else { continue }
            var rect = FlatRowView.frameRect(in: table.rect(ofRow: index))
            let clip = table.enclosingScrollView?.contentView
            if let clip {
                let shown = clip.documentVisibleRect
                guard shown.height >= rect.height else { continue }
                rect.origin.y = min(max(rect.minY, shown.minY), shown.maxY - rect.height)
            }
            let row = table.rowView(atRow: index, makeIfNecessary: false) as? FlatRowView
            return (row, table.convert(rect, to: view), clip)
        }
        return nil
    }
    func openRowFrameForTesting() -> NSRect? { openRowFrame()?.rect }

    func setFileTabHeight(_ height: CGFloat) {
        containerTopConstraint.constant = height
    }

    /// Start the project/branch strip after the actual traffic lights.
    func setTitlebarLeadingInset(_ inset: CGFloat) {
        projectTitleLeadingConstraint.constant = inset
    }
    var titlebarLeadingInsetForTesting: CGFloat { projectTitleLeadingConstraint.constant }

    func setProjectTitle(project: String, branch: String) {
        projectTitle.configure(project: project, branch: branch)
    }

    var fileTreeTopInsetForTesting: CGFloat { containerTopConstraint.constant }
    /// The Git panel, if it has been built.
    var gitPanelForTesting: GitPanelViewController? { gitController }
    var searchPanelForTesting: SearchViewController? { searchController }
    var titleSeparatorForTesting: FlatView { titleSeparator }

    /// `nil` when the window has no project left: the panels empty rather than
    /// keep answering for a project that is no longer here.
    func setDirectory(_ url: URL?) {
        let changed = directory != url
        if changed {
            rowSelection = nil
            fileTree.clearSelectedFile()
            projectsPanel.changes.openPath = nil
            projectsPanel.history.openFile = nil
            projectsPanel.history.selectedCommit = nil
        }
        directory = url
        searchController?.setDirectory(url)
        if let gitController {
            if changed { gitController.setDirectory(url) }
            synchronizeSelection(in: gitController)
        }
    }

    func showFiles() {
        visiblePanel = .project
        reveal(projectsPanel)
    }

    /// The window's projects, newest last, and which one is showing.
    func setProjects(_ projects: [(name: String, branch: String, user: String,
                                   changes: Int, path: String)],
                     active: Int?) {
        projectsPanel.configure(projects: projects, active: active)
    }

    /// The projects, by path, with a fetch or a pull running: their rows'
    /// Git marks show it.
    func setSyncingProjects(_ paths: Set<String>) {
        projectsPanel.setSyncing(paths)
    }

    /// What the project on screen has changed, for the column beside its tree,
    /// and where that project stands — the history under the changes is re-read
    /// only when something it shows has moved.
    func setChanges(_ entries: [GitService.Status.Entry], in directory: URL?,
                    state: ProjectHistoryViewController.State) {
        // Push on the commit line is live on the same terms as the Git panel's:
        // something ahead, or no upstream yet. A folder that is not a
        // repository has neither, and no column to show them in.
        projectsPanel.changes.setEntries(entries, in: directory,
                                         ahead: state.ahead, hasUpstream: state.hasUpstream)
        projectsPanel.history.setSource(directory: directory, state: state)
    }

    /// Empty both lists for a project whose Git state is not known yet. Nothing
    /// is read: the refresh that follows fills them.
    func clearChanges(for directory: URL?) {
        projectsPanel.changes.setEntries([], in: directory)
        projectsPanel.history.prepare(for: directory)
    }
    func showSearch() {
        let search = ensureSearch()
        visiblePanel = .search
        reveal(search)
        search.focusSearchField()
    }
    func showGit() {
        let gitPanel = ensureGit()
        visiblePanel = .git
        reveal(gitPanel)
    }

    /// Re-apply the UI font (`ui_font_*`) across every panel in the sidebar.
    func refreshFonts() {
        (view as? FlatView)?.fillColor = Theme.panelBackground
        titleSeparator.fillColor = Theme.divider
        projectTitle.refreshAppearance()
        fileTree.refreshAppearance()
        searchController?.refreshFonts()
        gitController?.refreshFonts()
        projectsPanel.refreshAppearance()
        projectsPanel.changes.refreshFonts()
        projectsPanel.history.refreshFonts()
    }

    /// External Git tools can update an already-visible panel without routing
    /// through one of the panel's own actions. Do not instantiate a hidden Git
    /// panel just for this; its first reveal already performs a full refresh.
    func refreshGitPanelIfLoaded() {
        gitController?.refreshExternal()
    }

    private func reveal(_ vc: NSViewController) {
        for other in mountedControllers {
            let hiding = (other !== vc)
            if hiding, other === projectsPanel {
                projectsPanel.resetHover()
            }
            other.view.isHidden = hiding
        }
    }

    private func mount(_ controller: NSViewController) {
        guard !mountedControllers.contains(where: { $0 === controller }) else { return }
        addChild(controller)
        let panel = controller.view
        panel.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: containerView.topAnchor),
            panel.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
        ])
        mountedControllers.append(controller)
    }

    private func unmount(_ controller: NSViewController) {
        controller.view.removeFromSuperview()
        controller.removeFromParent()
        mountedControllers.removeAll { $0 === controller }
    }

    /// Drop heavy hidden view trees under memory pressure or when the window is
    /// miniaturized. Reopening a panel recreates it and refreshes its data.
    ///
    /// What the user put there is not data to refresh: the Git panel's commit
    /// messages are kept here for the next panel, and a panel with a command
    /// still running is kept whole until a later release — its lock and its
    /// progress go with it.
    func releaseHiddenPanels() {
        if visiblePanel != .search, let search = searchController {
            search.releaseTransientMemory()
            unmount(search)
            searchController = nil
        }
        if visiblePanel != .git, let git = gitController, !git.isRunningOperation {
            releasedGitDrafts = git.commitDrafts
            git.releaseTransientMemory()
            unmount(git)
            gitController = nil
        }
    }

    private func ensureSearch() -> SearchViewController {
        if let searchController { return searchController }
        let search = SearchViewController()
        search.onOpenResult = { [weak self] url, line in self?.onSearchResult?(url, line) }
        search.onOpenFile = { [weak self] url in self?.onSearchFile?(url) }
        search.onFilesReplaced = { [weak self] urls in self?.onSearchReplaced?(urls) }
        if let directory { search.setDirectory(directory) }
        searchController = search
        mount(search)
        return search
    }

    private func synchronizeSelection(in git: GitPanelViewController) {
        switch rowSelection {
        case .tab(let tab): git.showOpenTab(tab)
        case .commit(let hash): git.selectedCommit = hash
        case nil: git.showOpenTab(.file)
        }
    }

    private func ensureGit() -> GitPanelViewController {
        if let gitController {
            synchronizeSelection(in: gitController)
            return gitController
        }
        let git = GitPanelViewController()
        git.onOpenFile = { [weak self] url in self?.onGitFile?(url) }
        git.onOpenDiff = { [weak self] entry, directory in self?.onGitDiff?(entry, directory) }
        git.onOpenCommitDiff = { [weak self] commit, file, directory in
            self?.onGitCommitDiff?(commit, file, directory)
        }
        git.onSelectCommit = { [weak self] hash in
            self?.selectHistoryCommit(hash)
        }
        git.onChanged = { [weak self] directory in self?.onGitChanged?(directory) }
        git.commitDrafts = releasedGitDrafts
        releasedGitDrafts = [:]
        if let directory { git.setDirectory(directory) }
        synchronizeSelection(in: git)
        gitController = git
        mount(git)
        return git
    }

    func performSearch(_ query: String) { ensureSearch().performSearch(query) }
    func showHistory() { ensureGit().showHistory() }
    func expandCommit(at index: Int) { ensureGit().expandCommit(at: index) }
    func openCommitFile(commitIndex: Int, fileIndex: Int) {
        ensureGit().openCommitFile(commitIndex: commitIndex, fileIndex: fileIndex)
    }

}

/// The card under a title-band button that names it: what it does, and its
/// shortcut, dimmer, after it. A window of its own so the band's edge does not
/// cut it off, and one the pointer passes through. Not a child of the window
/// it names a button in: it is gone as soon as the pointer leaves the button,
/// so it never has to move with the window.
final class TitleButtonHintCard {
    static let shared = TitleButtonHintCard()

    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private let label = HintLabelView()
    private weak var owner: NSView?
    static let gap: CGFloat = 6

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.contentView = label
    }

    var isVisible: Bool { panel.isVisible }
    var screenFrame: NSRect { panel.frame }
    var textForTesting: String { label.text + (label.shortcut.map { "  " + $0 } ?? "") }

    /// Centred under `anchor`, in screen coordinates — and kept inside the
    /// window, which W, at the band's end, would otherwise run out of.
    func show(_ text: String, shortcut: String?, below anchor: NSRect, in parent: NSWindow,
              owner: NSView) {
        self.owner = owner
        label.text = text
        label.shortcut = shortcut
        let size = label.fittingCardSize
        var origin = NSPoint(x: (anchor.midX - size.width / 2).rounded(),
                             y: anchor.minY - Self.gap - size.height)
        let bounds = parent.frame.insetBy(dx: 6, dy: 0)
        origin.x = min(max(bounds.minX, origin.x), bounds.maxX - size.width)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        panel.orderFront(nil)
        label.needsDisplay = true
    }

    /// Only the button that showed it takes it down: the next one along may
    /// already have put its own name up.
    func hide(owner: NSView) {
        guard self.owner === owner else { return }
        self.owner = nil
        panel.orderOut(nil)
    }
}

private final class HintLabelView: NSView {
    var text = ""
    var shortcut: String?
    static let padding = NSSize(width: 8, height: 4)

    override var isFlipped: Bool { true }

    private var textAttributes: [NSAttributedString.Key: Any] {
        [.font: Theme.uiFont(11), .foregroundColor: Theme.foreground]
    }
    private var shortcutAttributes: [NSAttributedString.Key: Any] {
        [.font: Theme.uiFont(11), .foregroundColor: Theme.dimText]
    }
    private var shortcutText: String? { shortcut.map { "  " + $0 } }

    var fittingCardSize: NSSize {
        let main = (text as NSString).size(withAttributes: textAttributes)
        let extra = shortcutText.map { ($0 as NSString).size(withAttributes: shortcutAttributes) }
        return NSSize(width: ceil(main.width + (extra?.width ?? 0)) + Self.padding.width * 2,
                      height: ceil(main.height) + Self.padding.height * 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        let body = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: 5, yRadius: 5)
        Theme.panelBackground.setFill()
        body.fill()
        Theme.border.setStroke()
        body.lineWidth = 1
        body.stroke()
        let main = text as NSString
        let origin = NSPoint(x: Self.padding.width, y: Self.padding.height)
        main.draw(at: origin, withAttributes: textAttributes)
        if let shortcutText {
            let width = main.size(withAttributes: textAttributes).width
            (shortcutText as NSString).draw(at: NSPoint(x: origin.x + width, y: origin.y),
                                            withAttributes: shortcutAttributes)
        }
    }
}
