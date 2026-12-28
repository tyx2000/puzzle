import AppKit

@main
struct RefactorTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    static func tempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("puzzle-refactor-tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func main() {
        _ = NSApplication.shared
        do {
            try testEditorColumns()
            try testSplitContextMenuAndColumnDividers()
            try testFoldRangeBadgesKeepTheirInkVisible()
            try testHoverNoFlight()
            try testReadOnlyMarkdownPreview()
            try testLargeFilePagedViewer()
            try testSymbolOutline()
            try testReadOnlyAutoSaveAndDocumentControls()
            try testMenubarStatusBarAndSettingsGUI()
            try testProjectTabBarAndActivePanel()
            try testProjectWidthsAndEmptyEditor()
            try testCompactWorkspaceLayout()
            try testFileTreeToggles()
            try testCommitEntryAndDetails()
            try testSVGPreviewTransparentCheckerboard()
            try testMemoryAndLifecycleFixes()
            print("ALL 16 REFACTOR TEST SUITES PASSED")
        } catch {
            fputs("TEST FAILED: \(error)\n", stderr)
            exit(1)
        }
    }

    static func testFileTreeToggles() throws {
        let root = try tempDir("toggle")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        let subfolder = folder.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.swift")
        try Data().write(to: file)
        let tree = FileTreeViewController()
        tree.view.frame = NSRect(x: 0, y: 0, width: 260, height: 360)
        tree.setRoot(root)
        tree.view.layoutSubtreeIfNeeded()
        let outline = tree.outlineViewForTesting
        func settle() throws {
            let limit = Date().addingTimeInterval(3)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            } while tree.pendingExpansionCountForTesting > 0 && Date() < limit
            try expect(tree.pendingExpansionCountForTesting == 0, "Directory read timed out")
            tree.view.layoutSubtreeIfNeeded()
        }

        tree.toggleRowForTesting(0)
        try expect(tree.pendingExpansionCountForTesting == 1 && tree.rowCountForTesting == 1,
                   "Click must return before reading a cold directory")
        tree.toggleRowForTesting(0)
        try settle()
        try expect(tree.rowCountForTesting == 1, "A second click must cancel the pending expansion")

        tree.toggleRowForTesting(0)
        let extra = folder.appendingPathComponent("z.swift")
        try Data().write(to: extra)
        tree.refresh(changedURLs: [extra])
        try settle()
        try expect(tree.rowCountForTesting == 4 && tree.nodeForTesting(at: 1)?.name == "Subfolder"
                   && tree.nodeForTesting(at: 2)?.name == "a.swift",
                   "A concurrent filesystem change must preserve the click and directory-first ordering")
        tree.selectFile(file)
        tree.toggleRowForTesting(0)
        try expect(outline.numberOfRows == 1, "Collapse must remove children in the same turn")
        try settle()
        try expect(tree.nodeForTesting(at: 0)?.hasLoadedChildren == false,
                   "Collapsed subtrees should release their cached children")
        tree.toggleRowForTesting(0)
        try settle()
        try expect(tree.rowCountForTesting == 4 && tree.activeStateForTesting(at: 2) == true,
                   "Reopening must restore the active file highlight")
        tree.toggleRowForTesting(1)
        tree.setRoot(subfolder)
        try settle()
        try expect(tree.rowCountForTesting == 0, "Old directory reads must not expand in a new project")
        print("  [PASS] testFileTreeToggles")
    }

    static func testCompactWorkspaceLayout() throws {
        try expect(RootViewController.openingSidebarWidth(forWindowWidth: 1200) == 600,
                   "A new window should reserve 50% for the sidebar")
        let defaultsName = "puzzle-layout-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        func panelFraction() -> CGFloat {
            let panel = ProjectsPanelViewController(fileTree: FileTreeViewController())
            panel.dividerDefaults = defaults
            _ = panel.view
            return panel.dividerFractionForTesting
        }
        try expect(panelFraction() == 0.5, "New sidebars should give the tree 50%")
        defaults.set(0.56, forKey: "projects_panel_divider")
        try expect(panelFraction() == 0.56, "Opening a new window must respect a saved tree width")

        let text = PuzzleTextView(frame: NSRect(x: 0, y: 0, width: 280, height: 200))
        text.string = String(repeating: "static ", count: 129)
        let bar = FindBarView(frame: NSRect(x: 0, y: 0, width: 280, height: 42))
        bar.attach(to: text)
        bar.setQuery("static")
        bar.layoutSubtreeIfNeeded()
        let input = bar.queryInputForTesting
        try expect(input.queryWidthForTesting >= 50 && bar.totalMatchCountForTesting == 129,
                   "A narrow split must leave room for the query beside the match count")
        bar.frame.size.width = 420
        bar.layoutSubtreeIfNeeded()
        try expect(input.showsClearButtonForTesting, "The clear control must return in wider columns")
        bar.frame.size.width = 240
        bar.layoutSubtreeIfNeeded()
        try expect(input.queryWidthForTesting >= 24 && !input.showsClearButtonForTesting,
                   "The smallest split must keep a usable query field")

        func render(_ view: NSView) throws {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw Failure(description: "Cannot render workspace cell")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        let cell = GitCommitCell(frame: NSRect(x: 0, y: 0, width: 310, height: 26))
        let commit = GitService.Commit(
            shortHash: "abc1234", subject: "A long subject for a narrow sidebar",
            author: "adib", absoluteDate: "2026-12-25 11:16", email: "",
            refs: "HEAD -> refs/heads/main, refs/remotes/origin/main, tag: refs/tags/v2")
        cell.configure(commit: commit, pending: true, showsID: false)
        try render(cell)
        let wideDate = cell.drawnDateRectForTesting.width
        cell.frame.size.width = 215
        try render(cell)
        try expect(cell.drawnDateRectForTesting.width > 0 && cell.drawnDateRectForTesting.width < wideDate
                   && !cell.drawnAuthorRectForTesting.isEmpty && cell.drawnSubjectRectForTesting.width >= 48
                   && cell.toolTipForTesting.contains("origin/main") && cell.toolTipForTesting.contains(commit.absoluteDate),
                   "The compact date, author and subject must fit even on tagged commits")
        cell.frame.size.width = 190
        try render(cell)
        try expect(cell.drawnDateRectForTesting.isEmpty && cell.drawnAuthorRectForTesting.isEmpty
                   && cell.toolTipForTesting.contains(commit.author) && cell.toolTipForTesting.contains(commit.subject),
                   "Narrow history should keep the full details on hover")

        let change = GitChangeCell(frame: NSRect(x: 0, y: 0, width: 185, height: 26))
        change.configure(entry: .init(code: " M", path: "Sources/Settings.swift", originalPath: nil,
                                      additions: 298, deletions: 146))
        change.onOpenFile = {}
        change.onDiscard = {}
        change.isRowHovered = true
        try render(change)
        try expect(change.showsStatsForTesting && change.drawnNameRectForTesting.width > 30
                   && change.drawnNameRectForTesting.maxX < change.actionRectForTesting(.discard).minX,
                   "Hover actions must leave room for both line counts and the filename")
        print("  [PASS] testCompactWorkspaceLayout")
    }

    static func testEditorColumns() throws {
        let directory = try tempDir("editor-columns")
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.swift")
        let second = directory.appendingPathComponent("second.swift")
        let third = directory.appendingPathComponent("third.swift")
        try "func one() {\n    print(1)\n}\n".write(to: first, atomically: true, encoding: .utf8)
        try "let two = 2\n".write(to: second, atomically: true, encoding: .utf8)
        try "let three = 3\n".write(to: third, atomically: true, encoding: .utf8)
        let editor = EditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 520),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = editor
        defer { editor.detachAllPanes(); window.close() }
        editor.open(url: first)
        editor.view.setFrameSize(NSSize(width: 1100, height: 520))
        editor.view.layoutSubtreeIfNeeded()
        guard let left = editor.activePaneForTesting else {
            throw Failure(description: "Missing the initial editor column")
        }
        left.setCaretForTesting(4)
        try expect(editor.canSplitEditor,
                   "A wide editor with a file should be splittable (\(editor.view.bounds))")
        editor.splitEditor()
        guard editor.panesForTesting.count == 2, let middle = editor.activePaneForTesting else {
            throw Failure(description: "Split Editor Right did not open a second column")
        }
        try expect(middle !== left && middle.currentURL == first && middle.caretLocationForTesting == 4,
                   "The new column did not open a view of the active file and caret")
        try expect(left.view.frame.width > 240 && middle.view.frame.width > 240
                       && left.view.frame.maxX <= middle.view.frame.minX,
                   "Editor columns overlap or have no usable width")
        editor.toggleReadOnly()
        try expect(!left.textViewForTesting.isEditable && !middle.textViewForTesting.isEditable,
                   "A read-only change left another view of the buffer editable")
        editor.toggleReadOnly()
        let automaticSave = Settings.shared.autoSave
        Settings.shared.autoSave = false
        defer { Settings.shared.autoSave = automaticSave }
        left.foldAllForTesting()
        try expect(left.isCharacterHiddenForTesting(18) && !middle.isCharacterHiddenForTesting(18),
                   "Folds must stay independent between two views of one file")
        middle.setCaretForTesting(0)
        middle.insertTextForTesting("// edited\n")
        try expect(left.textViewForTesting.string.hasPrefix("// edited")
                       && middle.currentDocument === left.currentDocument,
                   "Edits to a shared file did not appear in both columns")
        editor.open(url: second)
        left.textViewForTesting.undoManager?.undo()
        try expect(left.textViewForTesting.string.hasPrefix("func one")
                       && middle.textViewForTesting.string == "let two = 2\n",
                   "Undo from the other column changed the wrong buffer")
        let activeLeft = left.focusTextArea()
        try expect(activeLeft && editor.activePaneForTesting === left, "Text focus did not select its column")
        editor.stepColumn(by: 1)
        try expect(editor.activePaneForTesting === middle && editor.currentURL == second,
                   "Column navigation did not select the neighbouring column")
        editor.splitEditor()
        guard editor.panesForTesting.count == 3, let right = editor.activePaneForTesting else {
            throw Failure(description: "A wide window could not open a third column")
        }
        editor.open(url: third)
        try expect(left.openURLs == [first] && middle.openURLs == [first, second]
                       && right.openURLs == [second, third], "File opens did not use the active column")

        left.setCaretForTesting(0)
        left.insertTextForTesting("// pending\n")
        right.insertTextForTesting("// pending\n")
        left.unsavedCloseDecisionForTesting = { _ in .discard }
        right.unsavedCloseDecisionForTesting = { _ in .cancel }
        try expect(!editor.closeAllTabs(reopenable: false) && left.currentDocument?.isModified == true
                       && editor.panesForTesting.count == 3,
                   "Cancelling a project switch lost a column or cleared its unsaved state")

        let session = editor.tabSession()
        Settings.shared.autoSave = true
        try expect(editor.closeAllTabs(reopenable: false), "Could not leave the project's columns")
        try expect(editor.panesForTesting.count == 1 && editor.openURLs.isEmpty,
                   "An empty project retained its old columns")
        editor.restoreTabs(session)
        try expect(editor.panesForTesting.map(\.openURLs) == [[first], [first, second], [second, third]]
                       && editor.currentURL == third, "Project restore lost column tabs or active column")
        try expect(editor.panesForTesting.allSatisfy { $0.view.frame.width > 240 },
                   "Restoring a project left a column without usable width")
        editor.mergeActiveColumn()
        try expect(editor.panesForTesting.map(\.openURLs) == [[first], [first, second, third]]
                       && editor.currentURL == third, "Merging closed a tab or selected the wrong file")
        editor.stepColumn(by: -1)
        guard let closingColumn = editor.activePaneForTesting, let sharedDocument = closingColumn.currentDocument else {
            throw Failure(description: "Missing the shared file before closing its left column")
        }
        Settings.shared.autoSave = false
        closingColumn.unsavedCloseDecisionForTesting = { _ in .cancel }
        closingColumn.setCaretForTesting(0)
        closingColumn.insertTextForTesting("// still open\n")
        try expect(editor.closeActiveTab() && editor.panesForTesting.count == 1
                       && editor.openURLs.contains(first) && sharedDocument.isModified,
                   "Closing one view prompted for or discarded edits still open in another column")
        try sharedDocument.save()

        // Regression checks: non-text column focus handoff, wrapped split width,
        // and cross-column line-ending / language / status-bar synchronization.
        let markdown = directory.appendingPathComponent("notes.md")
        try "# Heading\n\nBody text.\n".write(to: markdown, atomically: true, encoding: .utf8)
        let synced = directory.appendingPathComponent("sync.swift")
        try "let alpha = 1\nlet beta = 2\n".write(to: synced, atomically: true, encoding: .utf8)

        editor.open(url: synced)
        guard let syncedLeft = editor.activePaneForTesting else {
            throw Failure(description: "Missing left column before wrapped split check")
        }
        var latestMeta: DocumentMetadata?
        editor.onDocumentMetadataChanged = { latestMeta = $0 }

        editor.toggleCodeWrapping()
        editor.splitEditor()
        guard editor.panesForTesting.count == 2, let syncedRight = editor.activePaneForTesting else {
            throw Failure(description: "Wrapped split did not create second column")
        }
        let rightContainerWidth = syncedRight.textViewForTesting.textContainer?.containerSize.width ?? 0
        try expect(rightContainerWidth > 200,
                   "Wrapped split laid out at degenerate container width (\(rightContainerWidth))")

        editor.convertLineEnding(to: .crlf)
        let pythonSpec = SyntaxHighlighter.spec(forExtension: "py")
        try expect(pythonSpec != nil, "Python language spec should exist")
        editor.setLanguageSpec(pythonSpec)
        try expect(syncedLeft.textViewForTesting.commentSyntax?.prefix == "#",
                   "Language spec change did not sync to sibling column")
        editor.stepColumn(by: -1)
        try expect(editor.activePaneForTesting === syncedLeft
                       && latestMeta?.lineEnding == Document.LineEnding.crlf.rawValue
                       && latestMeta?.languageName == "Python",
                   "Switching back to sibling column published stale metadata (\(String(describing: latestMeta)))")
        try syncedLeft.currentDocument?.save()

        editor.stepColumn(by: 1)
        editor.open(url: markdown)
        editor.view.layoutSubtreeIfNeeded()
        try expect(syncedRight.textIsHiddenForTesting, "Markdown preview should hide code text view")
        _ = syncedLeft.focusTextArea()
        try expect(window.firstResponder === syncedLeft.textViewForTesting,
                   "Left code column did not take first responder")
        editor.stepColumn(by: 1)
        try expect(editor.activePaneForTesting === syncedRight
                       && window.firstResponder !== syncedLeft.textViewForTesting,
                   "Switching to a non-text column left keyboard focus on the previous column's text view")
        let leftCenter = syncedLeft.view.convert(
            NSPoint(x: syncedLeft.view.bounds.midX, y: syncedLeft.view.bounds.midY), to: nil)
        let rightCenter = syncedRight.view.convert(
            NSPoint(x: syncedRight.view.bounds.midX, y: syncedRight.view.bounds.midY), to: nil)
        try expect(editor.activatePane(atWindowPoint: leftCenter) && editor.activePaneForTesting === syncedLeft,
                   "Clicking inside left column did not activate it")
        try expect(editor.activatePane(atWindowPoint: rightCenter) && editor.activePaneForTesting === syncedRight,
                   "Clicking inside non-text right column did not activate it")

        print("  [PASS] testEditorColumns")
    }

    static func testSplitContextMenuAndColumnDividers() throws {
        let directory = try tempDir("split-context-dividers")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileA = directory.appendingPathComponent("a.swift")
        let fileB = directory.appendingPathComponent("b.swift")
        try "let a = 1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "let b = 2\n".write(to: fileB, atomically: true, encoding: .utf8)

        let editor = EditorViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = editor
        defer { editor.detachAllPanes(); window.close() }
        editor.open(url: fileA)
        editor.view.setFrameSize(NSSize(width: 1000, height: 600))
        editor.view.layoutSubtreeIfNeeded()

        guard let left = editor.activePaneForTesting else {
            throw Failure(description: "Missing initial pane")
        }
        try expect(editor.columnDividersForTesting.isEmpty, "Single column should have no column dividers")

        // Context menu exposes only Cut / Copy / Paste / Split Right.
        let rightClick = NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
        let contextMenu = left.textViewForTesting.menu(for: rightClick)
        let titles = contextMenu?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
        try expect(titles == ["Cut", "Copy", "Paste", "-", "Split Right"],
                   "Code context menu should only contain Cut/Copy/Paste/Split Right (\(titles))")
        try expect(left.textViewForTesting.validateUserInterfaceItem(contextMenu!.items[4]),
                   "Split Right should validate as enabled when pane has room")

        // Split Right equalizes widths and installs a SplitDividerHandleView centered on the seam.
        editor.splitEditor()
        editor.view.layoutSubtreeIfNeeded()
        guard editor.panesForTesting.count == 2, let middle = editor.activePaneForTesting else {
            throw Failure(description: "Split Right did not create second column")
        }
        try expect(abs(left.view.frame.width - middle.view.frame.width) <= 2,
                   "Split Right did not equalize 2 columns (\(left.view.frame.width) vs \(middle.view.frame.width))")
        try expect(editor.columnDividersForTesting.count == 1,
                   "Two columns should install 1 SplitDividerHandleView")
        let firstDivider = editor.columnDividersForTesting[0]
        try expect(!firstDivider.isHidden && abs(firstDivider.frame.width - SplitDividerHandleView.hitWidth) < 0.5,
                   "Column divider handle missing expected hit width")
        try expect(abs(firstDivider.frame.midX - left.view.frame.maxX) <= 1.5,
                   "Column divider handle is not aligned with the seam (\(firstDivider.frame.midX) vs \(left.view.frame.maxX))")

        // Dragging the divider resizes columns and clamps to minimum width; onReset re-equalizes.
        editor.resizeColumnDivider(at: 0, to: 320)
        editor.view.layoutSubtreeIfNeeded()
        try expect(abs(left.view.frame.width - 320) <= 2,
                   "Dragging column divider did not resize left column (\(left.view.frame.width))")
        editor.resizeColumnDivider(at: 0, to: 50)
        editor.view.layoutSubtreeIfNeeded()
        try expect(left.view.frame.width >= 239,
                   "Column divider failed to enforce minimum column width (\(left.view.frame.width))")
        firstDivider.onReset?()
        editor.view.layoutSubtreeIfNeeded()
        try expect(abs(left.view.frame.width - middle.view.frame.width) <= 2,
                   "Double-clicking divider did not re-equalize columns")

        // 3 columns create 2 dividers; closing back to 1 column removes all dividers.
        editor.open(url: fileB)
        editor.splitEditor()
        editor.view.layoutSubtreeIfNeeded()
        try expect(editor.panesForTesting.count == 3 && editor.columnDividersForTesting.count == 2,
                   "Three columns should have 2 column dividers")
        let threeWidths = editor.panesForTesting.map(\.view.frame.width)
        try expect(abs(threeWidths[0] - threeWidths[1]) <= 2 && abs(threeWidths[1] - threeWidths[2]) <= 2,
                   "Split Right did not equalize 3 columns (\(threeWidths))")

        editor.mergeActiveColumn()
        editor.mergeActiveColumn()
        try expect(editor.panesForTesting.count == 1 && editor.columnDividersForTesting.isEmpty,
                   "Merging back to 1 column left stale column dividers")

        editor.open(url: fileA)
        let tabBar = editor.activePaneForTesting?.view.subviews.compactMap { $0 as? EditorTabBar }.first
        guard let tab = tabBar?.subviews.compactMap({ $0 as? TabPillView })
                .first(where: { $0.tabPath == fileB.path }),
              let menu = tab.menu(for: rightClick) else {
            throw Failure(description: "Missing the background file tab or its context menu")
        }
        let tabTitles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        try expect(tabTitles == ["Close", "Close All", "Split Right", "Close Others", "Close Tabs to the Right"],
                   "Unexpected file tab actions or order \(tabTitles)")
        let splitIndex = menu.indexOfItem(withTitle: "Split Right")
        try expect(menu.items[splitIndex].isEnabled, "Background file should allow Split Right")
        menu.performActionForItem(at: splitIndex)
        try expect(editor.panesForTesting.map(\.currentURL) == [fileA, fileB],
                   "Tab menu split the wrong file or replaced the original tab")
        let doubleClick = NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 2, pressure: 1)!
        let tabTitlePoint = NSPoint(x: tab.frame.minX + 20, y: tab.frame.midY)
        tab.hitTest(tabTitlePoint)?.mouseDown(with: doubleClick)
        try expect(editor.panesForTesting.count == 3 && editor.activePaneForTesting === editor.panesForTesting[1]
                   && editor.currentURL == fileB, "Double click should split immediately right of the clicked column")
        editor.view.setFrameSize(NSSize(width: 800, height: 600))
        editor.view.layoutSubtreeIfNeeded()
        try expect(tab.menu(for: rightClick)?.item(withTitle: "Split Right")?.isEnabled == false,
                   "Narrow editor should disable the file tab split")
        tab.mouseDown(with: doubleClick)
        try expect(editor.panesForTesting.count == 3, "Double click bypassed the minimum column width")

        print("  [PASS] testSplitContextMenuAndColumnDividers")
    }

    static func testProjectWidthsAndEmptyEditor() throws {
        let directory = try tempDir("projects").resolvingSymlinksInPath()
        let recentKey = "PuzzleRecentProjects"
        let original = UserDefaults.standard.object(forKey: recentKey)
        defer {
            UserDefaults.standard.set(original, forKey: recentKey)
            try? FileManager.default.removeItem(at: directory)
        }
        let projects = try (0..<22).map { index in
            let folder = directory.appendingPathComponent("Project-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        let workspace = WorkspaceWindowController()
        defer { workspace.close() }
        let root = workspace.rootForTesting
        workspace.window?.setContentSize(NSSize(width: 1000, height: 350))
        root.view.layoutSubtreeIfNeeded()
        workspace.openProject(projects[0])
        root.setSidebarWidth(360)
        workspace.openProject(projects[1])
        root.setSidebarWidth(510)
        workspace.activateProject(projects[0])
        try expect(root.sidebarWidth == 360, "A project with no tabs lost its sidebar width")
        workspace.deactivateProject()
        workspace.activateProject(projects[1])
        try expect(root.sidebarWidth == 510, "Switch from folded projects lost sidebar width")
        root.setSidebarCollapsed(true)
        workspace.activateProject(projects[0])
        try expect(root.sidebarCollapsed && root.sidebarWidth == 360, "Switch reopened a collapsed sidebar")
        workspace.activateProject(projects[1])
        root.showFloatForTesting()
        root.view.layoutSubtreeIfNeeded()
        try expect(root.floatViewForTesting.frame.width == 510, "Floating sidebar did not use active project width")
        workspace.activateProject(projects[0])
        root.view.layoutSubtreeIfNeeded()
        try expect(root.floatViewForTesting.frame.width == 360, "Switching projects while floating did not resize float")
        try expect(root.pressEscapeForTesting() && !root.isFloating && !root.floatViewForTesting.isHidden,
                   "Esc should start hiding the floating sidebar")
        workspace.activateProject(projects[1])
        root.showFloatForTesting()
        root.view.layoutSubtreeIfNeeded()
        try expect(root.floatViewForTesting.frame.width == 510,
                   "Re-showing float mid-hide kept the previous project's width")
        root.toggleClickForTesting()
        try expect(!root.sidebarCollapsed && root.sidebarWidth == 510,
                   "Pinning a re-shown float overwrote the new project's sidebar width")
        workspace.activateProject(projects[0])
        let saved = try JSONEncoder().encode(workspace.session)
        let restored = WorkspaceWindowController()
        defer { restored.close() }
        restored.window?.setContentSize(NSSize(width: 1000, height: 350))
        restored.restore(try JSONDecoder().decode(WorkspaceWindowController.Session.self, from: saved))
        restored.activateProject(projects[1])
        try expect(restored.rootForTesting.sidebarWidth == 510, "Window restore lost inactive project width")
        restored.closeProject(projects[1])
        try expect(restored.rootForTesting.sidebarWidth == 360, "Closing the active project lost its neighbour's width")

        let symlinkedProject = directory.appendingPathComponent("Project-1-Link")
        try FileManager.default.createSymbolicLink(at: symlinkedProject, withDestinationURL: projects[1])
        let symlinkRestored = WorkspaceWindowController()
        defer { symlinkRestored.close() }
        symlinkRestored.window?.setContentSize(NSSize(width: 1000, height: 350))
        symlinkRestored.restore(WorkspaceWindowController.Session(
            projects: [projects[0].path, symlinkedProject.path, projects[1].path],
            showing: projects[0].path,
            frame: nil,
            sidebarWidth: 360,
            sidebarCollapsed: false,
            inactiveSidebarWidths: [symlinkedProject.path: 510]
        ))
        symlinkRestored.activateProject(projects[1])
        try expect(symlinkRestored.projects == [projects[0], projects[1]]
                   && symlinkRestored.rootForTesting.sidebarWidth == 510,
                   "Restore lost inactive sidebar width across symlinked or duplicate project paths")

        // A previously separate project now links to the active directory.
        let merged = WorkspaceWindowController()
        defer { merged.close() }
        merged.window?.setContentSize(NSSize(width: 1000, height: 350))
        merged.restore(WorkspaceWindowController.Session(
            projects: [symlinkedProject.path, projects[1].path],
            showing: projects[1].path,
            frame: nil,
            sidebarWidth: 360,
            sidebarCollapsed: false,
            inactiveSidebarWidths: [symlinkedProject.path: 510]
        ))
        try expect(merged.projects == [projects[1]] && merged.projectURL == projects[1]
                   && merged.rootForTesting.sidebarWidth == 360,
                   "Merged project alias overwrote the active sidebar width with \(merged.rootForTesting.sidebarWidth)")

        UserDefaults.standard.set(projects.map(\.path), forKey: recentKey)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        root.view.layoutSubtreeIfNeeded()
        guard let welcome = workspace.editor.view.subviews.compactMap({ $0 as? WelcomeView }).first,
              let scroll = welcome.rowsForTesting().first?.enclosingScrollView else {
            throw Failure(description: "Empty project did not show scrollable recents")
        }
        try expect(welcome.hasProject && welcome.openCheckedTitleForTesting == "Open checked"
                   && root.canToggleSidebar && welcome.rowsForTesting().count == 20,
                   "An empty editor should show 20 recents alongside the sidebar")
        try expect(scroll.bounds.height > 0 && scroll.bounds.height < (scroll.documentView?.bounds.height ?? 0)
                   && welcome.bounds.contains(welcome.columnFrameForTesting),
                   "Short editor clipped its project actions or list \(welcome.bounds) \(welcome.columnFrameForTesting) \(scroll.bounds)")
        let rows = welcome.rowsForTesting()
        try expect(scroll.documentVisibleRect.intersects(rows[0].frame), "The list should start at the newest project")
        rows[19].scrollToVisible(rows[19].bounds)
        try expect(scroll.documentVisibleRect.intersects(rows[19].frame), "Last project is unreachable")
        rows[0].scrollToVisible(rows[0].bounds)
        func clickRow(_ row: NSView, count: Int) {
            let point = NSPoint(x: row.frame.midX, y: row.frame.midY)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: row.superview!.convert(point, to: nil),
                                          modifierFlags: [], timestamp: 0, windowNumber: workspace.window!.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
            row.hitTest(point)?.mouseDown(with: event)
        }
        func doubleClickRow(_ row: NSView) {
            clickRow(row, count: 1)
            clickRow(row, count: 2)
        }
        var opened: [URL] = []
        workspace.onOpenRequested = { opened = $0 }
        try expect(!welcome.openCheckedEnabledForTesting, "No checks should disable Open checked")
        clickRow(rows[2], count: 1)
        clickRow(rows[0], count: 1)
        try expect(welcome.openCheckedEnabledForTesting, "Selecting projects did not enable Open checked")
        welcome.openCheckedForTesting()
        try expect(opened == [projects[0], projects[2]], "Checked projects opened out of list order")
        try expect(welcome.checkedForTesting.isEmpty && !welcome.openCheckedEnabledForTesting,
                   "Open checked left stale checks in WelcomeView")
        doubleClickRow(rows[1])
        try expect(opened == [projects[1]], "Double click should open only the clicked project")
        try expect(welcome.checkedForTesting.isEmpty && !welcome.openCheckedEnabledForTesting,
                   "Double click left click-1 check in WelcomeView")
        clickRow(rows[0], count: 1)
        clickRow(rows[2], count: 1)
        rows[0].menu?.performActionForItem(at: 0)
        try expect(!RecentProjects.shared.urls.contains(projects[0]) && welcome.checkedForTesting == [projects[2]]
                   && workspace.projects.contains(projects[0]), "Removal should affect only the recent entry and its check")

        workspace.onOpenRequested = nil
        root.view.layoutSubtreeIfNeeded()
        let liveRows = welcome.rowsForTesting()
        doubleClickRow(liveRows[2])
        try expect(workspace.projectURL == projects[3] && workspace.editor.welcomeShownForTesting
                   && welcome.checkedForTesting.isEmpty && !welcome.openCheckedEnabledForTesting,
                   "Real double-click open left stale checkmarks after reloadRecents: project=\(String(describing: workspace.projectURL)) checked=\(welcome.checkedForTesting)")
        root.view.layoutSubtreeIfNeeded()
        let afterOpenRows = welcome.rowsForTesting()
        // Both folders are new to this window. Check them in reverse list order.
        let beforeBatch = workspace.projects
        clickRow(afterOpenRows[3], count: 1)
        clickRow(afterOpenRows[2], count: 1)
        try expect(welcome.checkedForTesting == [projects[2], projects[4]],
                   "Expected two new projects in recent-list order")
        welcome.openCheckedForTesting()
        try expect(workspace.projects == beforeBatch + [projects[2], projects[4]]
                   && workspace.projectURL == projects[4],
                   "Open checked should add both projects in list order and activate the last one")
        try expect(welcome.checkedForTesting.isEmpty && !welcome.openCheckedEnabledForTesting,
                   "Real Open checked left stale checkmarks in empty editor")

        RecentProjects.shared.clear()
        root.view.layoutSubtreeIfNeeded()
        try expect(welcome.rowsForTesting().isEmpty && !welcome.openCheckedEnabledForTesting,
                   "An empty recents list kept stale checks")
        RecentProjects.shared.add(projects[0])
        root.view.layoutSubtreeIfNeeded()
        let hasEqualWidthConstraint = scroll.superview?.constraints.contains {
            (($0.firstItem === scroll && $0.secondItem === scroll.superview)
                || ($0.firstItem === scroll.superview && $0.secondItem === scroll))
                && $0.firstAttribute == .width && $0.secondAttribute == .width && $0.isActive
        } ?? false
        try expect(scroll.bounds.height >= 22 && !scroll.isHidden
                   && abs(scroll.frame.width - welcome.columnFrameForTesting.width) < 0.5
                   && hasEqualWidthConstraint,
                   "First recent did not restore the list and its width constraint")
        workspace.editor.newUntitledFile()
        try expect(!workspace.editor.welcomeShownForTesting, "Opening a file left the project actions visible")
        print("  [PASS] testProjectWidthsAndEmptyEditor")
    }

    static func testFoldRangeBadgesKeepTheirInkVisible() throws {
        let source = """
        int first(void) {
            return 0;
        }
        int second(int a, int b, int c, int d, int e, int f, int g, uint16_t expected_value) {
            return expected_value;
        }
        """
        let storage = NSTextStorage(string: source, attributes: Theme.textAttributes(color: Theme.foreground))
        let layout = FoldingLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 290, height: 220))
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let bounds = NSRect(x: 0, y: 0, width: 400, height: 220)
        let text = PuzzleTextView(frame: bounds, textContainer: container)
        text.updateCodeBlocks(CodeBlockAnalyzer.analyze(source, language: "c"), resetFolds: true)
        text.foldAllCodeBlocks(nil)
        layout.ensureLayout(for: container)
        let markers = text.foldRangeMarkers(in: bounds)
        try expect(markers.map { $0.label.title } == ["2～3", "5～6"],
                   "Expected a badge for each folded range, including the wrapped opener")

        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width),
                                            pixelsHigh: Int(bounds.height), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext,
              let fill = Theme.foldRangeBadgeFill.usingColorSpace(.sRGB),
              let ink = Theme.foldRangeBadgeInk.usingColorSpace(.sRGB) else {
            throw Failure(description: "Could not prepare the fold badge bitmap")
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        text.draw(bounds)

        func pixelMatches(_ x: Int, _ y: Int, color: NSColor) -> Bool {
            guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return abs(pixel.redComponent - color.redComponent) < 0.06
                && abs(pixel.greenComponent - color.greenComponent) < 0.06
                && abs(pixel.blueComponent - color.blueComponent) < 0.06
        }
        for marker in markers {
            let box = marker.bounds
            try expect(pixelMatches(Int(box.minX) + 4, Int(box.midY), color: fill),
                       "Fold badge \(marker.label.title) was filled with the wrong color")
            let showsInk = (Int(box.minY) + 3..<Int(box.maxY) - 3).contains { y in
                (Int(box.minX) + 7..<Int(box.maxX) - 7).contains { x in
                    pixelMatches(x, y, color: ink)
                }
            }
            try expect(showsInk, "Fold badge \(marker.label.title) did not render its line numbers")
        }
        print("  [PASS] testFoldRangeBadgesKeepTheirInkVisible")
    }

    static func testHoverNoFlight() throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let follower = RowHoverFollower(host: host)
        let r1 = NSRect(x: 0, y: 0, width: 200, height: 22)
        let r2 = NSRect(x: 0, y: 88, width: 200, height: 22)
        follower.setTarget(r1, animated: true)
        try expect(follower.displayedRect == r1 && !follower.isFlyingForTesting,
                   "RowHoverFollower should snap immediately without flying")
        follower.setTarget(r2, animated: true)
        try expect(follower.displayedRect == r2 && !follower.isFlyingForTesting,
                   "RowHoverFollower should snap to new target immediately without flight animation")

        let tv = PuzzleTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        try expect(tv.hoverLineFlightForTesting == nil, "PuzzleTextView must not fly hover band")
        let ruler = LineNumberRulerView(textView: tv)
        try expect(!ruler.isHoverMarkMovingForTesting, "LineNumberRulerView must not animate hover pill")
        print("  [PASS] testHoverNoFlight")
    }

    static func testReadOnlyMarkdownPreview() throws {
        let dir = try tempDir("md")
        defer { try? FileManager.default.removeItem(at: dir) }
        let mdURL = dir.appendingPathComponent("README.md")
        let md = """
        # Hello Puzzle

        This is **bold** and *italic* and `code` with [a link](https://example.com) and [sec](other.md#heading).

        - [x] Done item
        - [ ] Todo item

        | ColA | ColB |
        | --- | --- |
        | 1 | 2 |

        ```swift
        let x = 42
        ```
        """
        try md.write(to: mdURL, atomically: true, encoding: .utf8)

        let doc = Document(url: mdURL)
        try expect(doc.isMarkdownPreview && doc.isPreviewOnly && doc.isReadOnly,
                   "Markdown document must be read-only preview")

        let resolvedFrag = MarkdownPreviewView.resolveLink("other.md#heading", relativeTo: mdURL)
        try expect(resolvedFrag?.lastPathComponent == "other.md",
                   "Fragment link must strip #heading when resolving local file path, got \(String(describing: resolvedFrag))")

        let rendered = MarkdownPreviewView.renderAttributedString(md, documentURL: mdURL)
        let text = rendered.string
        try expect(text.contains("Hello Puzzle"), "Rendered markdown missing heading")
        try expect(text.contains("☑ Done item") && text.contains("☐ Todo item"),
                   "Rendered markdown missing task list markers")
        try expect(text.contains("let x = 42"), "Rendered markdown missing code block")
        try expect(text.contains("ColA") && text.contains("ColB"), "Rendered markdown missing table")
        try expect(!text.contains("**bold**"), "Rendered markdown should strip bold delimiters")

        var foundLink = false
        rendered.enumerateAttribute(.link, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
            if let url = value as? URL, url.absoluteString == "https://example.com" { foundLink = true }
        }
        try expect(foundLink, "Rendered markdown should attach clickable URL link attribute")

        let pane = EditorPaneViewController()
        pane.loadView()
        pane.open(url: mdURL)
        try expect(pane.markdownPreviewForTesting != nil && pane.markdownPreviewForTesting?.isHidden == false,
                   "EditorPaneViewController should display MarkdownPreviewView for .md")
        try expect(pane.textIsHiddenForTesting, "Text scroll view should be hidden for Markdown preview")

        // External disk reload updates Markdown preview
        try "# Updated Heading\n".write(to: mdURL, atomically: true, encoding: .utf8)
        let reloaded = DocumentStore.shared.reloadExternalChanges(at: [mdURL])
        try expect(reloaded.contains(mdURL), "External disk change should reload read-only Markdown document")
        try expect(pane.markdownPreviewForTesting?.renderedTextForTesting.contains("Updated Heading") == true,
                   "MarkdownPreviewView should re-render after external disk reload")

        // Switching from Markdown to unsupported binary releases MarkdownPreviewView (no overlap)
        let binURL = dir.appendingPathComponent("data.bin")
        try Data([0, 1, 2, 0, 255, 0, 4]).write(to: binURL)
        pane.open(url: binURL)
        try expect(pane.markdownPreviewForTesting == nil && pane.placeholderForTesting?.isHidden == false,
                   "Switching from Markdown to binary placeholder must release MarkdownPreviewView")

        let swiftURL = dir.appendingPathComponent("a.swift")
        try "let a = 1\n".write(to: swiftURL, atomically: true, encoding: .utf8)
        pane.open(url: swiftURL)
        try expect(pane.markdownPreviewForTesting == nil && pane.placeholderForTesting == nil,
                   "Switching to code file must release all previews")
        print("  [PASS] testReadOnlyMarkdownPreview")
    }

    static func testLargeFilePagedViewer() throws {
        let dir = try tempDir("large")
        defer { try? FileManager.default.removeItem(at: dir) }
        let logURL = dir.appendingPathComponent("huge.log")
        let line = String(repeating: "LOG ENTRY 0123456789 ", count: 5) + "\n"
        let block = Data(repeating: 0, count: 0)
        _ = block
        let oneMB = Data(String(repeating: line, count: 1024 * 1024 / line.utf8.count).utf8)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logURL)
        for _ in 0..<17 {
            try handle.write(contentsOf: oneMB)
        }
        try handle.write(contentsOf: Data("UNIQUE_NEEDLE_AT_TAIL_999\n".utf8))
        try handle.close()

        let doc = Document(url: logURL)
        try expect(doc.isLargeText && doc.isPreviewOnly && doc.isReadOnly,
                   "File > 16 MB should open as read-only large text preview")
        try expect(doc.storage.length < 256,
                   "Large text file must not load its full content into NSTextStorage")

        let viewer = LargeFilePreviewView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        viewer.show(url: logURL, fileSize: doc.largeFileByteSize)
        try expect(viewer.totalPagesForTesting > 60, "17 MB file should paginate into >60 pages")
        try expect(viewer.displayedTextForTesting.contains("LOG ENTRY"), "First page should display log text")

        let found = LargeFilePreviewView.scan(
            url: logURL, forQuery: "unique_needle_at_tail_999", startingAt: 0)
        try expect(found != nil && found! > 16 * 1024 * 1024,
                   "Case-insensitive streaming scan must locate marker past 16 MB boundary")
        print("  [PASS] testLargeFilePagedViewer")
    }

    static func testSymbolOutline() throws {
        let swiftSrc = """
        struct Greeter {
            func sayHello() {}
        }
        func topLevel() {}
        """
        let swiftSpec = SyntaxHighlighter.specs.first { $0.name == "swift" }
        let syms = SymbolOutline.extract(from: swiftSrc, languageSpec: swiftSpec)
        let names = syms.map(\.name)
        try expect(names.contains("Greeter") && names.contains("sayHello") && names.contains("topLevel"),
                   "Swift AST outline missing expected symbols: \(names)")
        let filtered = SymbolOutline.filter(syms, query: "hello")
        try expect(filtered.map(\.name) == ["sayHello"], "SymbolOutline.filter should match case-insensitively")

        let pySrc = """
        class Worker:
            def run(self):
                pass
        def helper():
            return 1
        """
        let pySpec = SyntaxHighlighter.specs.first { $0.name == "python" }
        let pySyms = SymbolOutline.extract(from: pySrc, languageSpec: pySpec)
        try expect(pySyms.map(\.name) == ["Worker", "run", "helper"],
                   "Python AST outline mismatch: \(pySyms)")
        print("  [PASS] testSymbolOutline")
    }

    static func testReadOnlyAutoSaveAndDocumentControls() throws {
        let dir = try tempDir("controls")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("sample.txt")
        try "line1\n    line2\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let pane = EditorPaneViewController()
        pane.loadView()
        pane.open(url: fileURL)
        guard let doc = pane.currentDocument else { throw Failure(description: "Missing open document") }

        // Read-only toggle
        try expect(!doc.isReadOnly && pane.textViewForTesting.isEditable, "Normal file should start editable")
        pane.toggleReadOnly()
        try expect(doc.isReadOnly && !pane.textViewForTesting.isEditable, "toggleReadOnly should lock buffer")
        pane.toggleReadOnly()
        try expect(!doc.isReadOnly && pane.textViewForTesting.isEditable, "toggleReadOnly should unlock buffer")

        // Line ending conversion
        try expect(doc.lineEnding == .lf, "Expected LF line ending")
        pane.convertLineEnding(to: .crlf)
        try expect(doc.lineEnding == .crlf && doc.text.contains("\r\n"), "Expected CRLF after conversion")

        // auto_save = false prevents autosaveIfNeeded AND prompts on close instead of silent overwrite
        let prevAutoSave = Settings.shared.autoSave
        Settings.shared.autoSave = false
        defer { Settings.shared.autoSave = prevAutoSave }
        pane.autosaveIfNeeded()
        let onDisk = try String(contentsOf: fileURL, encoding: .utf8)
        try expect(!onDisk.contains("\r\n"), "autosaveIfNeeded must not write when autoSave is false")

        var prompted = false
        pane.unsavedCloseDecisionForTesting = { _ in prompted = true; return .cancel }
        try expect(!pane.confirmClose(urls: [fileURL]), "confirmClose must cancel when user cancels prompt")
        try expect(prompted, "confirmClose must prompt when autoSave is false and buffer is modified")
        try expect(!(try String(contentsOf: fileURL, encoding: .utf8)).contains("\r\n"),
                   "Cancelling close with autoSave=false must not write to disk")

        // Revert to saved restores original LF content and clears undo stack
        try expect(pane.revertCurrentDocument(), "revertCurrentDocument should succeed")
        try expect(doc.lineEnding == .lf && !doc.isModified, "Revert must restore disk content and clear dirty flag")
        try expect(pane.textViewForTesting.undoManager?.canUndo == false,
                   "Revert must clear undoManager so ⌘Z cannot resurrect pre-revert edits")

        // Language override (and verifying markdown override does not trap buffer in preview)
        let swiftSpec = SyntaxHighlighter.specs.first { $0.name == "swift" }
        pane.setLanguageSpec(swiftSpec)
        try expect(doc.languageSpec?.name == "swift" && !doc.isMarkdownPreview,
                   "Language override should update doc.languageSpec")

        // Untitled buffer survives releaseTransientMemory(), can close on discard, and Save As works
        pane.newUntitledFile()
        guard let untitled = pane.currentDocument else { throw Failure(description: "Missing untitled doc") }
        let untitledURL = untitled.url
        try expect(untitled.isUntitled && !untitled.isReadOnly, "New file should open an editable untitled buffer")

        // Switch away and trigger memory pressure: untitled buffer must NOT be evicted
        pane.open(url: fileURL)
        DocumentStore.shared.releaseTransientMemory()
        try expect(DocumentStore.shared.documentIsCached(untitledURL),
                   "releaseTransientMemory must not evict clean untitled buffers")

        // Edit untitled buffer and close with .discard decision
        pane.open(url: untitledURL)
        untitled.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "scratch text\n")
        untitled.markLocalEdit()
        pane.unsavedCloseDecisionForTesting = { _ in .discard }
        try expect(pane.confirmClose(urls: [untitledURL]),
                   "Modified untitled tab must close cleanly when user chooses Don't Save")

        // completeSaveAs persists to destination and updates tab URL cleanly without duplication
        let destURL = dir.appendingPathComponent("saved-as.txt")
        try expect(pane.completeSaveAs(doc: untitled, to: destURL), "completeSaveAs should succeed")
        try expect(try String(contentsOf: destURL, encoding: .utf8) == "scratch text\n",
                   "saveAs should persist buffer to destination")
        try expect(pane.openURLs.filter({ $0 == destURL }).count == 1,
                   "completeSaveAs must not create duplicate tabs")
        print("  [PASS] testReadOnlyAutoSaveAndDocumentControls")
    }

    static func testMenubarStatusBarAndSettingsGUI() throws {
        // 1. Standard menubar menus are visible (File, Edit, View, Window)
        let delegate = AppDelegate()
        let menu = delegate.buildMainMenuForTesting()
        let titles = menu.items.compactMap { $0.submenu?.title }
        for expected in ["File", "Edit", "View", "Window"] {
            guard let item = menu.items.first(where: { $0.submenu?.title == expected }) else {
                throw Failure(description: "Missing top-level menu \(expected), found \(titles)")
            }
            try expect(!item.isHidden, "Top-level menu \(expected) must be visible")
        }
        let fileMenu = menu.items.first { $0.submenu?.title == "File" }?.submenu
        try expect(fileMenu?.item(withTitle: "Open Project…") != nil,
                   "File menu must contain Open Project…")
        try expect(fileMenu?.item(withTitle: "Open Recent")?.submenu != nil,
                   "File menu must contain Open Recent submenu")

        // 2. Enhanced status bar: Git branch, path, symbol, selection stats, file stats, Wrap
        let status = WorkspaceStatusBar(frame: NSRect(x: 0, y: 0, width: 1000, height: 30))
        try expect(status.buttons.count == 4
                   && status.buttons[0] === status.openButton
                   && status.buttons[1] === status.searchButton
                   && status.buttons[2] === status.settingsButton
                   && status.buttons[3] === status.terminalButton,
                   "WorkspaceStatusBar should keep Open, Search, Settings, and Terminal icon buttons")
        status.showProject(URL(fileURLWithPath: "/tmp/Puzzle"))
        status.showGitStatus(branch: "main", changes: 3)
        try expect(status.projectButton.labelText == "Puzzle" && !status.pullButton.isHidden,
                   "Project name and Git pull belong beside the branch in the status bar")
        try expect(!status.gitBranchButton.isHidden && status.gitBranchButton.labelText == "main •3",
                   "Status bar should display Git branch and dirty count")
        status.showFilePath("Sources/AppDelegate.swift", fullPath: "/tmp/Sources/AppDelegate.swift")
        try expect(!status.filePathButton.isHidden && status.filePathButton.labelText == "Sources/AppDelegate.swift",
                   "Status bar should display relative file path")
        status.showSymbol("buildMainMenu")
        try expect(!status.symbolButton.isHidden && status.symbolButton.labelText == "› buildMainMenu",
                   "Status bar should display current symbol breadcrumb")
        status.showCaret(EditorCaretPosition(line: 3, column: 2, selectedChars: 15, selectedLines: 2))
        try expect(status.caretTextForTesting == "3:2 (15 chars, 2 lines)",
                   "Status bar caret should show selection char and line counts, got \(status.caretTextForTesting)")
        status.showMetadata(DocumentMetadata(
            isReadOnly: false, canToggleReadOnly: true,
            isWordWrap: true, canToggleWordWrap: true,
            fileStats: "14 KB · 412 行",
            encodingName: "UTF-8", lineEnding: "LF", indentation: "Spaces: 4", languageName: "Swift"
        ))
        try expect(status.fileStatsTextForTesting == "14 KB · 412 行" && status.wrapButton.isOn,
                   "Status bar should display file stats and active Wrap pill")
        try expect(EditorTabBar.actionAreaWidth == 0,
                   "EditorTabBar should not reserve top-right actionAreaWidth")

        let installedFonts = SettingsWindowController.installedFontPresets(
            from: ["Monaco", "DefinitelyNotARealFontXYZ123"]
        )
        try expect(installedFonts.contains("Monaco") && !installedFonts.contains("DefinitelyNotARealFontXYZ123"),
                   "installedFontPresets must filter out uninstalled font families")
        let liveFamilies = SettingsWindowController.liveInstalledFontFamilies()
        try expect(liveFamilies.count > 20 && liveFamilies.allSatisfy { !$0.hasPrefix(".") }
                   && Set(liveFamilies.map { $0.lowercased() }).count == liveFamilies.count,
                   "liveInstalledFontFamilies must return deduplicated non-hidden system fonts")
        let codeSections = SettingsWindowController.fontMenuSections(
            recommended: ["Monaco", "Menlo"], preferMonospace: true
        )
        let flattenedCode = codeSections.flatMap(\.families)
        try expect(Set(flattenedCode.map { $0.lowercased() }).count == flattenedCode.count
                   && Set(liveFamilies.map { $0.lowercased() }).isSubset(of: Set(flattenedCode.map { $0.lowercased() }))
                   && codeSections.contains { $0.title == "其他等宽字体" && !$0.families.isEmpty },
                   "Code font menu sections must include all installed fonts without duplicates and group other monospaced fonts")
        let uiSections = SettingsWindowController.fontMenuSections(
            recommended: ["Monaco", "Helvetica Neue"], preferMonospace: false
        )
        let flattenedUI = uiSections.flatMap(\.families)
        try expect(Set(flattenedUI.map { $0.lowercased() }).count == flattenedUI.count
                   && Set(liveFamilies.map { $0.lowercased() }).isSubset(of: Set(flattenedUI.map { $0.lowercased() })),
                   "UI font menu sections must include all live-installed fonts without duplicates")
        let prevFontFamily = Settings.shared.fontFamily
        let prevFontWeight = Settings.shared.fontWeight
        let prevUIFontFamily = Settings.shared.uiFontFamily
        let prevUIFontWeight = Settings.shared.uiFontWeight
        do {
            defer {
                Settings.shared.fontFamily = prevFontFamily
                Settings.shared.fontWeight = prevFontWeight
                Settings.shared.uiFontFamily = prevUIFontFamily
                Settings.shared.uiFontWeight = prevUIFontWeight
                Theme.invalidateCaches()
            }
            Settings.shared.fontFamily = "Courier New"
            Settings.shared.fontWeight = 700
            Settings.shared.uiFontFamily = "Helvetica Neue"
            Settings.shared.uiFontWeight = 700
            Theme.invalidateCaches()
            let boldEditor = Settings.shared.editorFont()
            let boldUI = Theme.uiFont(12)
            try expect(boldEditor.familyName == "Courier New"
                       && NSFontManager.shared.traits(of: boldEditor).contains(.boldFontMask)
                       && boldUI.familyName == "Helvetica Neue"
                       && NSFontManager.shared.traits(of: boldUI).contains(.boldFontMask),
                       "Settings must resolve multi-word font families with bold weight")
            try expect(Theme.uiFont(12) === boldUI,
                       "Theme.uiFont must cache resolved fonts per baseline size")
            // PostScript name fallback + unknown font fallback
            Settings.shared.fontFamily = "Menlo-Bold"
            Settings.shared.fontWeight = 400
            try expect(Settings.shared.editorFont().fontName == "Menlo-Bold",
                       "Settings must preserve PostScript font name fallback")
            Settings.shared.fontFamily = "DefinitelyNotARealFontXYZ123"
            try expect(Settings.shared.editorFont().isFixedPitch,
                       "Unknown editor font must fall back to a monospaced system font")
            // JSON escaping for quotes & backslashes in Settings.contents()
            Settings.shared.fontFamily = "\"JetBrains\" \\ Mono"
            let serialized = Settings.shared.documentedContentsForTesting
            let parsed = try JSONSerialization.jsonObject(with: Data(serialized.utf8)) as? [String: Any]
            try expect((parsed?["buffer_font_family"] as? String) == "\"JetBrains\" \\ Mono",
                       "Settings JSON serialization must escape quotes and backslashes cleanly")
        }
        try expect(!Settings.shared.documentedContentsForTesting.contains("theme_overrides"),
                   "Settings JSON must no longer emit theme_overrides")

        // 3. File tabs are flush (gap == 0), use background fill on active/hover, and match sidebar divider
        let tabBar = EditorTabBar(frame: NSRect(x: 0, y: 0, width: 600, height: 32))
        tabBar.reload(tabs: [
            .init(title: "A.swift", modified: false, path: "/tmp/A.swift"),
            .init(title: "B.swift", modified: false, path: "/tmp/B.swift"),
            .init(title: "C.swift", modified: false, path: "/tmp/C.swift"),
        ], active: 0)
        let fileFrames = tabBar.tabFramesForTesting
        try expect(fileFrames.count == 3, "Expected 3 tab pills")
        try expect(EditorTabBar.gap == 0 && abs(fileFrames[1].minX - fileFrames[0].maxX) < 0.5,
                   "Adjacent file tabs must sit flush with zero gap")
        try expect(tabBar.bottomDividerForTesting.frame == NSRect(x: 0, y: 31, width: 600, height: 1),
                   "EditorTabBar must place a 1pt bottom divider matching SidebarViewController.titleSeparator")

        // Status bar includes bottom-left Settings gear button, enabled even without an open project.
        status.setProjectAvailable(false)
        try expect(status.buttons.contains(status.settingsButton) && status.settingsButton.isEnabled,
                   "Status bar must expose bottom-left settingsButton enabled even without an open project")

        // Verify diff and untitled URLs format cleanly for status bar instead of .puzzle-diff-preview
        let workingDiffURL = URL(string: "\(DocumentStore.diffScheme):///tmp/Repo/.puzzle-diff-preview?window=1&path=Sources/AppDelegate.swift")!
        let workingDiff = WorkspaceWindowController.statusBarFilePath(for: workingDiffURL, projectURL: URL(fileURLWithPath: "/tmp/Repo"))
        try expect(workingDiff.display == "AppDelegate.swift (diff)"
                   && workingDiff.fullPath == "/tmp/Repo/Sources/AppDelegate.swift",
                   "Working-tree diff status bar should show filename + (diff), got \(workingDiff)")
        let commitDiffURL = URL(string: "\(DocumentStore.diffScheme):///tmp/Repo/.puzzle-diff-preview?window=1&path=Sources/Theme.swift&commit=abc1234")!
        let commitDiff = WorkspaceWindowController.statusBarFilePath(for: commitDiffURL, projectURL: URL(fileURLWithPath: "/tmp/Repo"))
        try expect(commitDiff.display == "Theme.swift @ abc1234",
                   "Commit diff status bar should show filename @ commit without (diff), got \(commitDiff)")
        let untitledURL = URL(string: "\(DocumentStore.untitledScheme)://buffer/2")!
        let untitled = WorkspaceWindowController.statusBarFilePath(for: untitledURL, projectURL: nil, existingDisplayName: "Untitled 2")
        try expect(untitled.display == "Untitled 2" && untitled.fullPath == nil,
                   "Untitled buffer should show displayName instead of buffer number, got \(untitled)")

        // Verify leadingInset > 0 clamps first pill within right edge, and wrapping updates currentHeight
        let narrowTabBar = EditorTabBar(frame: NSRect(x: 0, y: 0, width: 220, height: 32))
        narrowTabBar.leadingInset = 76
        narrowTabBar.reload(tabs: [
            .init(title: "VeryLongFileNameThatWouldOverflow.swift", modified: false, path: "/tmp/Long.swift"),
            .init(title: "Second.swift", modified: false, path: "/tmp/Second.swift"),
        ], active: 0)
        let narrowFrames = narrowTabBar.tabFramesForTesting
        try expect(narrowFrames[0].maxX <= narrowTabBar.bounds.width - EditorTabBar.paddingX + 0.5,
                   "First pill with leadingInset must not overflow right edge: maxX=\(narrowFrames[0].maxX)")
        try expect(narrowFrames[1].minY > narrowFrames[0].minY && narrowTabBar.currentHeight > EditorTabBar.defaultRowHeight,
                   "Wrapped file tabs must increase currentHeight")

        // Verify file tab close button renders a visible hover hotspot on both active and inactive tabs and resets cleanly.
        for pill in narrowTabBar.pillsForTesting {
            pill.layoutSubtreeIfNeeded()
            let btn = pill.closeButtonForTesting
            guard let before = btn.bitmapImageRepForCachingDisplay(in: btn.bounds),
                  let after = btn.bitmapImageRepForCachingDisplay(in: btn.bounds) else {
                throw Failure(description: "Could not create bitmap rep for file tab close button")
            }
            pill.hoverCloseForTesting(false)
            btn.cacheDisplay(in: btn.bounds, to: before)
            pill.hoverCloseForTesting(true)
            let hasFill = pill.isCloseHoveredForTesting && btn.hoverFillColor != nil
            btn.cacheDisplay(in: btn.bounds, to: after)
            pill.resetHover()
            let resetOK = !pill.isCloseHoveredForTesting && btn.hoverFillColor == nil
            let sx = before.pixelsWide / 2
            let sy = max(1, before.pixelsHigh / 8)
            let p0 = before.colorAt(x: sx, y: sy)?.usingColorSpace(.sRGB)
            let p1 = after.colorAt(x: sx, y: sy)?.usingColorSpace(.sRGB)
            let changed = p0 != nil && p1 != nil
                && (abs(p0!.alphaComponent - p1!.alphaComponent) > 0.02
                    || abs(p0!.redComponent - p1!.redComponent) > 0.01)
            try expect(hasFill && resetOK && changed,
                       "File tab close button must render a clickable hover hotspot and reset cleanly")
        }
        // Reloading the same active tab (e.g., modified dot toggle) must preserve close-button hover,
        // while reusing the pill for a different path must reset it.
        narrowTabBar.pillsForTesting[0].hoverCloseForTesting(true)
        narrowTabBar.reload(tabs: [
            .init(title: "VeryLongFileNameThatWouldOverflow.swift", modified: true, path: "/tmp/Long.swift"),
            .init(title: "Second.swift", modified: false, path: "/tmp/Second.swift"),
        ], active: 0)
        try expect(narrowTabBar.pillsForTesting[0].isCloseHoveredForTesting,
                   "Reloading the same active file tab must keep its close-button hover state")
        narrowTabBar.reload(tabs: [
            .init(title: "Other.swift", modified: false, path: "/tmp/Other.swift"),
        ], active: 0)
        try expect(!narrowTabBar.pillsForTesting[0].isCloseHoveredForTesting,
                   "Reusing a file tab pill for a different path must reset its close-button hover state")

        // 4. Settings GUI window sizing & strict theme-driven colors (legacy overrides ignored)
        let settings = Settings.shared
        let prevTheme = settings.theme
        let prevPalette = Theme.palette
        defer {
            settings.theme = prevTheme
            Theme.apply(prevPalette)
            SettingsWindowController.shared.rebuildForTesting()
        }
        settings.apply(["theme": "raft-light", "theme_overrides": ["editor_background": "#123456"]])
        try expect(settings.resolvedTheme.editorBackground == ThemePalette.default.editorBackground,
                   "Legacy theme_overrides in settings.json must be ignored; colors come strictly from the theme")

        // Retired theme names still load the default, even after another selection.
        try expect(!ThemePalette.all.contains { $0.id.hasPrefix("raft-") },
                   "Retired themes must be absent from Settings")
        for name in ["raft-light", "Raft Light", "raft_dark"] {
            settings.apply(["theme": "github-light"])
            settings.apply(["theme": name])
            try expect(settings.theme == ThemePalette.default.id
                       && ThemePalette.replacement(for: name)?.id == ThemePalette.default.id,
                       "Saved Raft selections must migrate to the default palette")
        }
        func contrastRatio(_ a: UInt32, _ b: UInt32) -> Double {
            func lum(_ hex: UInt32) -> Double {
                func lin(_ c: Double) -> Double {
                    c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
                }
                let r = Double((hex >> 16) & 0xff) / 255.0
                let g = Double((hex >> 8) & 0xff) / 255.0
                let bl = Double(hex & 0xff) / 255.0
                return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(bl)
            }
            let la = lum(a), lb = lum(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        let palette = ThemePalette.default
        let bg = palette.editorBackground
        let minCR = ThemePalette.minimumContrast
        try expect(contrastRatio(palette.foreground, bg) >= minCR.text,
                   "\(palette.id) foreground contrast below \(minCR.text)")
        for role in [palette.syntax.keyword, palette.syntax.type, palette.syntax.function,
                     palette.syntax.constant, palette.syntax.string, palette.syntax.property] {
            try expect(contrastRatio(role, bg) >= minCR.code,
                       "\(palette.id) syntax color \(String(format: "#%06X", role)) below \(minCR.code)")
        }
        try expect(contrastRatio(palette.comment, bg) >= minCR.comment,
                   "\(palette.id) comment contrast below \(minCR.comment)")
        try expect(contrastRatio(palette.gutter, bg) >= minCR.gutter,
                   "\(palette.id) gutter contrast below \(minCR.gutter)")
        try expect(contrastRatio(palette.diffAddedText, palette.diffAddedBackground) >= minCR.diffText
                   && contrastRatio(palette.diffRemovedText, palette.diffRemovedBackground) >= minCR.diffText,
                   "\(palette.id) diff text contrast below \(minCR.diffText)")
        let ansi = ProjectTerminalView.ansiPalette(for: palette)
        for idx in [1, 2, 3, 4, 5, 6, 7] {
            let c = ansi[idx]
            let hex = (UInt32(c.red >> 8) << 16) | (UInt32(c.green >> 8) << 8) | UInt32(c.blue >> 8)
            try expect(contrastRatio(hex, bg) >= 4.4,
                       "\(palette.id) ANSI color[\(idx)] contrast below 4.4 against editorBackground")
        }
        try expect(ThemePalette.default.id == ThemePalette.paperLight.id,
                   "The default theme must be Paper Light")

        settings.apply(["theme": "raft-light"])
        Theme.followSettings()
        let win = SettingsWindowController.shared.window
        try expect(win != nil && (win?.frame.width ?? 0) >= 660,
                   "SettingsWindowController must create its GUI window with comfortable width")
        SettingsWindowController.shared.rebuildForTesting()
        try expect(win?.appearance?.name == .aqua,
                   "SettingsWindowController must adopt aqua appearance for the default theme")
        win?.contentView?.layoutSubtreeIfNeeded()
        func allSubviews(of view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { allSubviews(of: $0) }
        }
        let summaries = Set(ThemePalette.all.map(\.summary))
        let cards = win?.contentView.map { allSubviews(of: $0).filter { $0.toolTip.map(summaries.contains) == true } } ?? []
        try expect(cards.count == ThemePalette.all.count,
                   "Expected \(ThemePalette.all.count) theme cards in Settings, got \(cards.count)")
        let cardWidths = cards.map(\.frame.width)
        try expect(cardWidths.allSatisfy { $0 > 50 && abs($0 - cardWidths[0]) < 1.0 },
                   "Theme grid cards must have uniform width across partial final row: \(cardWidths)")
        let rowViews = Set(cards.compactMap(\.superview))
        try expect(rowViews.allSatisfy { row in row.subviews.allSatisfy { !$0.hasAmbiguousLayout } },
                   "Theme grid cards and partial-row spacers must have unambiguous layout")
        let headerTabs = SettingsWindowController.shared.headerTabControlForTesting
        try expect(headerTabs.segmentCount == 2
                   && headerTabs.label(forSegment: 0) == "外观与界面"
                   && headerTabs.label(forSegment: 1) == "编辑器",
                   "Settings window must expose only Appearance and Editor tabs without Colors tab")
        let fontControl = win?.contentView.flatMap { allSubviews(of: $0).compactMap { $0 as? FontPresetControl }.first }
        let snapshot = fontControl?.buildMenuSnapshotForTesting()
        try expect(fontControl != nil
                   && snapshot != nil
                   && (snapshot?.families.count ?? 0) >= liveFamilies.count
                   && !(snapshot?.headers.isEmpty ?? true)
                   && (snapshot?.endsWithCustom == true)
                   && (snapshot?.topInsetAfterLayout ?? 0) == 6
                   && (snapshot?.height ?? 9999) <= FontPresetControl.maxMenuHeight
                   && (snapshot?.height ?? 0) >= 64
                   && (fontControl?.triggerWidthForTesting ?? 0) <= 210.5,
                   "Font picker must build live sections on open, preserve 6pt vertical inset after layout, include headers & Custom item, bound trigger width, and clamp menu height to <= \(FontPresetControl.maxMenuHeight)pt, got \(String(describing: snapshot))")

        // Verify SearchInputView ClearButton clears hover state when hidden.
        let searchInput = SearchInputView(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        searchInput.isInFileSearch = true
        searchInput.stringValue = "hello"
        searchInput.layoutSubtreeIfNeeded()
        searchInput.setClearHoveredForTesting(true)
        try expect(searchInput.showsClearButtonForTesting && searchInput.clearHoveredForTesting,
                   "ClearButton must enter hovered state when visible")
        searchInput.setFrameSize(NSSize(width: 120, height: 24))
        try expect(!searchInput.showsClearButtonForTesting && !searchInput.clearHoveredForTesting,
                   "Hiding ClearButton on narrow resize must reset its hovered state")

        // Verify GitService.attachDiffStats enforces maxUntrackedFiles budget.
        let budgetEntries = (0..<5).map { i in
            GitService.Status.Entry(code: "??", path: "u\(i).txt", originalPath: nil)
        }
        let budgetRepo = FileManager.default.temporaryDirectory
            .appendingPathComponent("puzzle-budget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: budgetRepo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: budgetRepo) }
        for i in 0..<5 {
            try "line1\nline2\n".write(to: budgetRepo.appendingPathComponent("u\(i).txt"),
                                       atomically: true, encoding: .utf8)
        }
        let capped = GitService.attachDiffStats(budgetEntries, in: budgetRepo, prefix: "",
                                                hasHead: false, maxUntrackedFiles: 2)
        try expect(capped.filter { $0.additions != nil }.count == 2,
                   "attachDiffStats must cap untracked file scanning to maxUntrackedFiles budget")

        // Verify FileTreeViewController.refresh(changedURLs:) does NOT synchronously load collapsed dirs.
        let collapsedRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("puzzle-collapsed-\(UUID().uuidString)", isDirectory: true)
        let nestedDir = collapsedRoot.appendingPathComponent("build/nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: collapsedRoot) }
        let nestedFile = nestedDir.appendingPathComponent("out.o")
        try "x".write(to: nestedFile, atomically: true, encoding: .utf8)
        let collapsedTree = FileTreeViewController()
        _ = collapsedTree.view
        collapsedTree.setRoot(collapsedRoot)
        collapsedTree.refresh(changedURLs: [nestedFile])
        let buildNode = collapsedTree.nodeForTesting(at: 0)
        try expect(buildNode?.name == "build" && buildNode?.hasLoadedChildren == false,
                   "FSEvent inside a collapsed directory must not synchronously load its children on main thread")

        // Verify nil-bridged ObjC NSFont cannot crash SidebarCellDrawing.layoutMetrics / CoreText TAttributes::ApplyFont.
        let nilFont: NSFont = unsafeBitCast(Int(0), to: NSFont.self)
        try expect(!Theme.isNonNullFont(nilFont),
                   "Theme.isNonNullFont must detect a null ObjC-bridged NSFont")
        let safeFont = Theme.validatedFont(nilFont, fallbackSize: 9.5)
        try expect(Theme.isNonNullFont(safeFont) && safeFont.pointSize > 0,
                   "Theme.validatedFont must substitute a valid non-null fallback font")
        let safeMetrics = SidebarCellDrawing.layoutMetrics(for: nilFont)
        try expect(safeMetrics.lineHeight > 0 && safeMetrics.baselineOffset > 0,
                   "SidebarCellDrawing.layoutMetrics must handle a null-bridged NSFont without CoreText SIGABRT")
        var drewNilFont = false
        let drawProbe = NSImage(size: NSSize(width: 120, height: 24), flipped: true) { rect in
            SidebarCellDrawing.text("M", font: nilFont, color: Theme.yellow, in: rect, alignment: .right)
            SidebarCellDrawing.text("中文", font: nilFont, color: Theme.foreground, in: rect)
            SidebarCellDrawing.primaryAndSecondary(
                primary: "File.swift", primaryFont: nilFont, primaryColor: Theme.foreground,
                secondary: "Sources", secondaryFont: nilFont, secondaryColor: Theme.dimText, in: rect)
            SidebarCellDrawing.leadingAndTrailing(
                leading: "Commit", leadingFont: nilFont, leadingColor: Theme.foreground,
                trailing: "Author", trailingFont: nilFont, trailingColor: Theme.dimText,
                trailingPinned: "12:00", in: rect)
            _ = SidebarCellDrawing.labelWithBadge(
                "Changes", badge: "3", font: nilFont, colour: Theme.foreground,
                badgeBackground: Theme.activeRow, badgeForeground: Theme.foreground)
            drewNilFont = true
            return true
        }
        _ = drawProbe.tiffRepresentation
        try expect(drewNilFont, "SidebarCellDrawing helpers must actually execute and draw safely with a null-bridged NSFont")
        let monoA = Theme.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        let monoB = Theme.monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        try expect(Theme.isNonNullFont(monoA) && monoA === monoB,
                   "Theme.monospacedSystemFont must return a cached non-null font instance")

        // Verify DefinitionNavigator declaration matching handles C/Go/Java/C++/Swift accurately
        // and runs in linear time on an adversarial 80-word line starting with an identifier (no ReDoS).
        let defSource = """
        \(Array(repeating: "prose", count: 80).joined(separator: " ")) target(a, b);
         * target(int x)
        const char *target(int target) {
            return "";
        }
        """
        let defStart = CFAbsoluteTimeGetCurrent()
        let defRange = DefinitionNavigator.bestDeclarationForTesting(of: "target", in: defSource)
        let defElapsed = CFAbsoluteTimeGetCurrent() - defStart
        let expectedDefLoc = (defSource as NSString).range(of: "*target(").location + 1
        try expect(defRange?.location == expectedDefLoc && defElapsed < 0.2,
                   "DefinitionNavigator must skip block-comment/prose lines and pinpoint function name without backtracking: range=\(String(describing: defRange)) expected=\(expectedDefLoc) elapsed=\(defElapsed)s")
        for (genericLine, sym) in [
            ("public static <T> List<T> convert(T x) {", "convert"),
            ("std::array<int, 16> make() {", "make"),
            ("public Map<String, ? extends Item> items() {", "items"),
        ] {
            let r = DefinitionNavigator.bestDeclarationForTesting(of: sym, in: genericLine)
            try expect(r?.location == (genericLine as NSString).range(of: sym).location,
                       "DefinitionNavigator must match generic/template declaration: \(genericLine)")
        }
        try expect(DefinitionNavigator.bestDeclarationForTesting(of: "target", in: " * target(int x)") == nil,
                   "DefinitionNavigator must not treat block-comment continuation lines as declarations")
        let goSource = "func (r *Repo) syncNow(ctx Context) error {\n    return nil\n}"
        let goRange = DefinitionNavigator.bestDeclarationForTesting(of: "syncNow", in: goSource)
        try expect(goRange?.location == (goSource as NSString).range(of: "syncNow").location,
                   "DefinitionNavigator must match Go receiver method declarations")
        let nonMatch = DefinitionNavigator.bestDeclarationForTesting(of: "syncNow", in: "funcsyncNow(1)")
        try expect(nonMatch == nil, "DefinitionNavigator must not match missing space after func")

        // Tree menu removal, Git line counts and responsive history.
        let tree = FileTreeViewController()
        _ = tree.view
        let rightClick = NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
        try expect(tree.outlineViewForTesting.menu(for: rightClick) == nil,
                   "File tree must no longer provide a right-click context menu")

        let numstatSample = "12\t3\tSources/Theme.swift\0-\t-\tAssets/icon.png\04\t1\t\0Old.swift\0Sources/New.swift\0"
        let parsedStats = GitService.parseNumstat(numstatSample, prefix: "")
        try expect(parsedStats["Sources/Theme.swift"]?.add == 12
                   && parsedStats["Sources/Theme.swift"]?.del == 3
                   && parsedStats["Assets/icon.png"] == nil
                   && parsedStats["Sources/New.swift"]?.add == 4
                   && parsedStats["Sources/New.swift"]?.del == 1,
                   "GitService.parseNumstat must parse normal edits, skip binary entries, and handle -z renames")

        let changeCell = GitChangeCell(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        changeCell.configure(entry: GitService.Status.Entry(
            code: " M", path: "Sources/Theme.swift", originalPath: nil, additions: 14, deletions: 3))
        try expect(changeCell.diffStatsTextForTesting == "+14 -3",
                   "GitChangeCell must expose +N -M diff stats")

        func renderCell(_ view: NSView) {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        let commit = GitService.Commit(
            shortHash: "a1b2c3d", subject: "Implement rounded card regions and pill tabs",
            author: "adib", absoluteDate: "2026-12-25 11:16", email: "adib@example.com")
        let commitCell = GitCommitCell(frame: NSRect(x: 0, y: 0, width: 420, height: 22))
        commitCell.configure(commit: commit, pending: false, showsID: false)
        renderCell(commitCell)
        try expect(!commitCell.drawnDateRectForTesting.isEmpty && !commitCell.drawnAuthorRectForTesting.isEmpty,
                   "Wide commit cell must render author and full absolute date on one line")
        commitCell.frame = NSRect(x: 0, y: 0, width: 170, height: 22)
        renderCell(commitCell)
        try expect(commitCell.drawnDateRectForTesting.isEmpty
                   && commitCell.drawnAuthorRectForTesting.isEmpty
                   && commitCell.toolTipForTesting.contains("2026-12-25 11:16")
                   && commitCell.toolTipForTesting.contains("adib"),
                   "Narrow commit cell must hide author/date to protect subject and show full details in tooltip")

        // Verify GitService.status(in:) attaches +N / -M on unborn-HEAD repos (staged + untracked) and after commit.
        let tempRepo = FileManager.default.temporaryDirectory
            .appendingPathComponent("puzzle-numstat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRepo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRepo) }
        _ = GitService.run(["init", "-q"], in: tempRepo)
        _ = GitService.run(["config", "user.name", "Test User"], in: tempRepo)
        _ = GitService.run(["config", "user.email", "test@example.com"], in: tempRepo)
        let stagedFile = tempRepo.appendingPathComponent("staged.txt")
        let untrackedFile = tempRepo.appendingPathComponent("untracked.txt")
        try "line1\nline2\nline3\n".write(to: stagedFile, atomically: true, encoding: .utf8)
        try "a\nb\n".write(to: untrackedFile, atomically: true, encoding: .utf8)
        _ = GitService.run(["add", "staged.txt"], in: tempRepo)
        let unbornStatus = GitService.status(in: tempRepo)
        let stagedEntry = unbornStatus.entries.first { $0.path == "staged.txt" }
        let untrackedEntry = unbornStatus.entries.first { $0.path == "untracked.txt" }
        try expect(stagedEntry?.additions == 3 && stagedEntry?.deletions == 0
                   && untrackedEntry?.additions == 2 && untrackedEntry?.deletions == 0,
                   "Unborn-HEAD repo must still compute +N/-M for staged and untracked files, got staged=\(String(describing: stagedEntry)) untracked=\(String(describing: untrackedEntry))")

        try "first\nsecond".write(to: stagedFile, atomically: true, encoding: .utf8)
        let revised = GitService.status(in: tempRepo).entries.first { $0.path == "staged.txt" }
        try expect(revised?.additions == 2 && revised?.deletions == 0,
                   "Before the first commit the count should track edits made after staging")
        let summary = GitService.status(in: tempRepo, includeDiffStats: false)
        try expect(summary.entries.count == 2 && summary.entries.allSatisfy { $0.additions == nil },
                   "Background project summaries only need the branch and change count")

        // Verify rendered GitChangeCell reserves room cleanly across wide, hovered, and narrow widths.
        changeCell.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        renderCell(changeCell)
        let wideNameW = changeCell.drawnNameRectForTesting.width
        changeCell.onOpenFile = {}
        changeCell.onDiscard = {}
        changeCell.isRowHovered = true
        renderCell(changeCell)
        let hoveredNameW = changeCell.drawnNameRectForTesting.width
        try expect(hoveredNameW < wideNameW,
                   "Hovered GitChangeCell must shrink name rect to avoid overlapping hover actions")

        print("  [PASS] testMenubarStatusBarAndSettingsGUI")
    }

    static func testCommitEntryAndDetails() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let bar = ProjectCommitBar(frame: NSRect(x: 0, y: 430, width: 375, height: 32))
        window.contentView!.addSubview(bar)
        bar.layoutSubtreeIfNeeded()
        let box = bar.messageBoxFrameForTesting
        let line = bar.actionDividerForTesting.frame
        try expect(box.minY == 1 && box.maxY == bar.bounds.maxY - 1 && line.width == 1
                   && line.minX == box.maxX && line.maxX < bar.commitButton.frame.minX,
                   "Commit strip needs horizontal rules and a separate action area")
        let field = bar.field
        try expect(field.drawsPlaceholderForTesting, "Empty commit line must show its hint")
        window.makeFirstResponder(field)
        guard let editor = field.currentEditor() as? NSTextView else {
            throw Failure(description: "Could not begin editing the commit field")
        }
        let insertion = NSRange(location: NSNotFound, length: 0)
        field.needsDisplay = false
        editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: insertion)
        try expect(editor.hasMarkedText() && !field.drawsPlaceholderForTesting && field.needsDisplay,
                   "IME pre-edit text must invalidate and hide the hint before a candidate is accepted")
        editor.insertText("拼", replacementRange: insertion)
        editor.selectAll(nil)
        try expect(!field.drawsPlaceholderForTesting, "Selecting text must not restore the placeholder")
        editor.deleteBackward(nil)
        try expect(field.drawsPlaceholderForTesting, "Clearing the editor must restore the hint")
        window.makeFirstResponder(nil)
        let commit = GitService.Commit(shortHash: "ab12", subject: "修复输入法 " + String(repeating: "long ", count: 15),
            author: "Test", absoluteDate: "2026-12-25 11:16", email: "test@example.org",
            refs: "HEAD -> refs/heads/main, tag: refs/tags/v2", fullHash: String(repeating: "a", count: 40))
        let cell = GitCommitCell(frame: NSRect(x: 8, y: 10, width: 290, height: 26))
        var copiedValues: [String] = []
        cell.detailCopyHandlerForTesting = { copiedValues.append($0) }
        window.contentView!.addSubview(cell)
        cell.configure(commit: commit, pending: true, showsID: false)
        cell.showDetails()
        guard let detail = cell.detailView,
              let detailPanel = cell.detailPanelForTesting else {
            throw Failure(description: "Missing commit details panel")
        }
        let fields = Dictionary(uniqueKeysWithValues: cell.detailFields.map { ($0.label, $0.value) })
        try expect(fields["Message"] == commit.subject && fields["Branches"] == "main"
                   && fields["Tags"] == "v2" && fields["Author"] == "Test" && fields["Date"] == commit.absoluteDate
                   && fields["Commit ID"] == commit.fullHash && fields["Email"] == commit.email
                   && fields["Status"] == "Not pushed", "History details need labeled fields")
        let windowContentScreen = window.convertToScreen(window.contentView!.bounds)
        try expect(detailPanel.isShown && detailPanel.parent === window
                   && detailPanel.hasShadow && detailPanel.isOpaque
                   && !detailPanel.ignoresMouseEvents && !detailPanel.canBecomeKey
                   && windowContentScreen.contains(detailPanel.frame)
                   && detail.hitTest(detail.frame.origin) === detail,
                   "History details must use an interactive non-activating GitChangePopover-styled child panel inside the window")
        // Verify rendered CommitDetailView paints raisedSurface + 3pt left accent stripe,
        // and hovering a left-side label paints a hover hotspot while clicking copies the right-side value.
        guard let rep = detail.bitmapImageRepForCachingDisplay(in: detail.bounds) else {
            throw Failure(description: "Could not create bitmap rep for CommitDetailView")
        }
        detail.cacheDisplay(in: detail.bounds, to: rep)
        let raw = rep.colorAt(x: 1, y: Int(detail.bounds.midY))
        let stripe = raw.flatMap { c in
            let comps: [CGFloat] = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
            return NSColor(colorSpace: rep.colorSpace, components: comps, count: 4).usingColorSpace(.sRGB)
        }
        let expectedAccent = Theme.cursor.usingColorSpace(.sRGB)
        try expect(stripe != nil && expectedAccent != nil
                   && abs(stripe!.redComponent - expectedAccent!.redComponent) < 0.03
                   && abs(stripe!.greenComponent - expectedAccent!.greenComponent) < 0.03
                   && abs(stripe!.blueComponent - expectedAccent!.blueComponent) < 0.03,
                   "Commit hover popover must paint the 3pt left accent stripe matching GitChangePopover")

        let idIndex = cell.detailFields.firstIndex { $0.label == "Commit ID" }!
        let idLabelRect = detail.labelRectForTesting(at: idIndex)
        let idValueRect = detail.valueRectForTesting(at: idIndex)
        guard let beforeHover = detail.bitmapImageRepForCachingDisplay(in: detail.bounds),
              let afterHover = detail.bitmapImageRepForCachingDisplay(in: detail.bounds) else {
            throw Failure(description: "Could not create bitmap rep for CommitDetailView hover check")
        }
        detail.hoverLabelForTesting(at: nil)
        detail.cacheDisplay(in: detail.bounds, to: beforeHover)
        detail.hoverLabelForTesting(at: idIndex)
        detail.cacheDisplay(in: detail.bounds, to: afterHover)
        let scaleX = CGFloat(beforeHover.pixelsWide) / max(1, detail.bounds.width)
        let scaleY = CGFloat(beforeHover.pixelsHigh) / max(1, detail.bounds.height)
        let lx = min(beforeHover.pixelsWide - 1, max(0, Int((idLabelRect.minX + 2) * scaleX)))
        let ly = min(beforeHover.pixelsHigh - 1, max(0, Int((idLabelRect.minY + 2) * scaleY)))
        let lp0 = beforeHover.colorAt(x: lx, y: ly)?.usingColorSpace(.sRGB)
        let lp1 = afterHover.colorAt(x: lx, y: ly)?.usingColorSpace(.sRGB)
        try expect(detail.hoveredLabelIndexForTesting == idIndex
                   && lp0 != nil && lp1 != nil
                   && (abs(lp0!.redComponent - lp1!.redComponent) > 0.01
                       || abs(lp0!.greenComponent - lp1!.greenComponent) > 0.01),
                   "Hovering a left-side field label in CommitDetailView must render a hover background")

        // Clicking a right-side value does not copy; clicking a left-side label copies its right-side value.
        let valuePoint = detail.convert(NSPoint(x: idValueRect.midX, y: idValueRect.midY), to: nil)
        let valueDown = NSEvent.mouseEvent(with: .leftMouseDown, location: valuePoint, modifierFlags: [],
            timestamp: 0, windowNumber: detailPanel.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)!
        let valueUp = NSEvent.mouseEvent(with: .leftMouseUp, location: valuePoint, modifierFlags: [],
            timestamp: 0, windowNumber: detailPanel.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 0)!
        detail.mouseDown(with: valueDown)
        detail.mouseUp(with: valueUp)
        try expect(copiedValues.isEmpty, "Clicking the right-side value area must not trigger label copy")

        let labelPoint = detail.convert(NSPoint(x: idLabelRect.midX, y: idLabelRect.midY), to: nil)
        let labelDown = NSEvent.mouseEvent(with: .leftMouseDown, location: labelPoint, modifierFlags: [],
            timestamp: 0, windowNumber: detailPanel.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 1)!
        let labelUp = NSEvent.mouseEvent(with: .leftMouseUp, location: labelPoint, modifierFlags: [],
            timestamp: 0, windowNumber: detailPanel.windowNumber, context: nil,
            eventNumber: 2, clickCount: 1, pressure: 0)!
        detail.mouseDown(with: labelDown)
        detail.mouseUp(with: labelUp)
        try expect(copiedValues == [commit.fullHash] && detail.copiedLabelIndexForTesting == idIndex
                   && detailPanel.isShown,
                   "Clicking left-side Commit ID label must copy full hash and keep popover open")

        let msgIndex = cell.detailFields.firstIndex { $0.label == "Message" }!
        detail.clickLabelForTesting(at: msgIndex)
        try expect(copiedValues == [commit.fullHash, commit.subject],
                   "Clicking left-side Message label must copy full subject")

        // Verify per-label tooltip strings and drag-off-label hover reset.
        let tipOnLabel = detail.view(detail, stringForToolTip: 0,
                                     point: NSPoint(x: idLabelRect.midX, y: idLabelRect.midY), userData: nil)
        let tipOnValue = detail.view(detail, stringForToolTip: 0,
                                     point: NSPoint(x: idValueRect.midX, y: idValueRect.midY), userData: nil)
        try expect(tipOnLabel == "Copy Commit ID" && tipOnValue.isEmpty,
                   "CommitDetailView tooltips must apply per label rect and stay empty on value area")
        let countBeforeDrag = copiedValues.count
        detail.mouseDown(with: labelDown)
        detail.mouseDragged(with: valueDown)
        detail.mouseUp(with: valueUp)
        try expect(copiedValues.count == countBeforeDrag && detail.hoveredLabelIndexForTesting == nil,
                   "Dragging off a pressed label onto the value area must clear hover and not copy")

        // Moving pointer into detail panel keeps it open across grace dismissal; moving outside dismisses
        // and detaches CommitDetailView so interaction state resets cleanly.
        let prevDetailPin = Pointer.pinnedForTesting
        defer { Pointer.pinnedForTesting = prevDetailPin }
        Pointer.pinnedForTesting = .init(location: NSPoint(x: detailPanel.targetFrame.midX,
                                                           y: detailPanel.targetFrame.midY))
        cell.scheduleDetailDismissal()
        RunLoop.main.run(until: Date().addingTimeInterval(0.28))
        try expect(detailPanel.isShown && GitCommitCell.isPointerOverActiveDetailPanel(in: window)
                   && !GitCommitCell.isPointerOverActiveDetailPanel(in: NSWindow()),
                   "Moving pointer into the commit detail popover must keep it open and scope check to owning window")
        Pointer.pinnedForTesting = .init(location: NSPoint(x: -10000, y: -10000))
        cell.scheduleDetailDismissal()
        let detailDismissDeadline = Date().addingTimeInterval(1.5)
        while detailPanel.isShown, Date() < detailDismissDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        try expect(!detailPanel.isShown && detail.superview == nil
                   && detail.hoveredLabelIndexForTesting == nil && detail.copiedLabelIndexForTesting == nil,
                   "Dismissing CommitDetailView must detach the view and clear hover/copied interaction state")
        Pointer.pinnedForTesting = prevDetailPin

        // Opening details on a second commit cell must close the first cell's popover cleanly.
        cell.showDetails()
        let secondCell = GitCommitCell(frame: NSRect(x: 8, y: 40, width: 290, height: 26))
        window.contentView!.addSubview(secondCell)
        secondCell.configure(commit: commit, pending: false, showsID: false)
        secondCell.showDetails()
        try expect(!detailPanel.isShown && secondCell.detailPanelForTesting?.isShown == true,
                   "At most one commit detail popover may remain open at a time")
        secondCell.closeDetailsImmediately()
        secondCell.removeFromSuperview()
        cell.showDetails()
        // Verify animated unfold/fold path and re-entry cancellation.
        detailPanel.animatesOffscreenForTesting = true
        cell.showDetails()
        let expectedAppear = GitChangePanel.reducesMotion ? "appear-fade" : "appear-unfold"
        let expectedDisappear = GitChangePanel.reducesMotion ? "disappear-fade" : "disappear-fold"
        try expect(detailPanel.lastAnimationForTesting == expectedAppear && detailPanel.isShown,
                   "Commit hover popover must use GitChangePopover unfold animation on show")
        cell.dismissDetails()
        try expect(detailPanel.isClosing && detailPanel.lastAnimationForTesting == expectedDisappear,
                   "Commit hover popover must fold closed on dismiss")
        cell.showDetails()
        try expect(!detailPanel.isClosing && detailPanel.isShown,
                   "Re-showing commit hover popover mid-close must cancel dismissal cleanly")
        detailPanel.animatesOffscreenForTesting = false
        // Verify detaching an ancestor closes the detail panel cleanly.
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 40))
        window.contentView!.addSubview(holder)
        cell.removeFromSuperview()
        holder.addSubview(cell)
        cell.showDetails()
        try expect(detailPanel.isShown, "Commit details must open inside nested superview")
        holder.removeFromSuperview()
        try expect(!detailPanel.isPresented && cell.detailView == nil,
                   "Detaching an ancestor view must close CommitDetailView panel cleanly")
        window.contentView!.addSubview(cell)
        cell.showDetails()
        cell.configure(commit: commit, pending: false, showsID: true)
        try expect(!detailPanel.isPresented && !detailPanel.isVisible && cell.detailView == nil && cell.detailFields.isEmpty,
                   "Reusing a commit cell must close stale sidebar details")
        print("  [PASS] testCommitEntryAndDetails")
    }

    static func testProjectTabBarAndActivePanel() throws {
        let sidebar = SidebarViewController()
        sidebar.view.frame = NSRect(x: 0, y: 0, width: 300, height: 500)
        sidebar.setTitlebarLeadingInset(110)
        let panel = sidebar.projectsPanel
        let bar = sidebar.projectTabs
        let projects: [(name: String, branch: String, user: String, changes: Int, path: String)] = [
            ("AlphaProject", "main", "alice", 2, "/tmp/AlphaProject"),
            ("BetaService", "dev", "bob", 0, "/tmp/BetaService"),
            ("GammaToolkit", "", "", 0, "/tmp/GammaToolkit"),
            ("DeltaEngine", "main", "carol", 1, "/tmp/DeltaEngine"),
        ]
        var liveProjects = projects
        var liveActive: Int? = nil
        var selected: [Int] = []
        var closed: [Int] = []
        sidebar.onSelectProjectRow = { selected.append($0) }
        sidebar.onCloseProjectRow = { closed.append($0) }
        func configure(_ active: Int?) {
            liveActive = active
            sidebar.setProjects(liveProjects, active: active)
            sidebar.view.layoutSubtreeIfNeeded()
        }
        configure(nil)
        try expect(panel.lastTransitionForTesting == nil, "Initial configure must not trigger a transition")
        configure(1)
        try expect(panel.lastTransitionForTesting == "open-instant" && panel.columnsForTesting.showsSecond,
                   "An active repo must show Git alongside its file tree")
        let split = panel.columnsForTesting
        let heading = panel.heading
        try expect(split.header === heading && heading.project?.name == "BetaService"
                   && heading.project?.branch == "dev" && heading.project?.user == "bob"
                   && !heading.pullButton.isHidden && heading.frame.height == ProjectRowView.height
                   && heading.frame.minY == split.firstPaneRect.maxY
                   && heading.frame.minY == split.secondPaneRect.maxY,
                   "Both column headings must appear above their lists, separate from the project tabs")
        let history = panel.history
        let historyHeading = history.headingForTesting
        let gitSplit = panel.gitColumnForTesting
        let savedFraction = gitSplit.fraction
        for fraction in [0.5, 0.98] {
            gitSplit.fraction = fraction
            gitSplit.layoutSubtreeIfNeeded()
            let scroll = history.openRowTable.enclosingScrollView!
            try expect(historyHeading.accessibilityLabel() == "Commit History"
                       && historyHeading.superview === history.view
                       && historyHeading.frame.height == ProjectRowView.height
                       && historyHeading.frame.maxY == history.view.bounds.maxY
                       && historyHeading.frame.minY == scroll.frame.maxY
                       && scroll.frame.height >= Theme.treeRowHeight(),
                       "The history heading must stay above the scrollable list at every split height")
        }
        gitSplit.fraction = savedFraction
        gitSplit.layoutSubtreeIfNeeded()
        let grip = NSPoint(x: split.divider, y: split.bounds.maxY - 1)
        try expect(split.lightRectForTesting.height == split.bounds.height
                   && split.bandForTesting.contains(grip)
                   && split.hitTest(split.convert(grip, to: split.superview)) === split,
                   "The divider light and drag target must span the whole sidebar below project tabs")
        var lit = false
        let grabbed = split.trackDivider(from: grip) {
            lit = split.showsLightForTesting
            return nil
        }
        try expect(grabbed && lit, "Dragging from the top of the split must light the entire divider")
        try expect(bar.frame.minX == 110 && bar.frame.height == EditorTabBar.defaultRowHeight
                   && bar.visibleTabsForTesting.map(\.titleForTesting) == ["BetaService"]
                   && bar.visibleTabsForTesting.first?.isActive == true && !bar.overflowForTesting.isHidden,
                   "The active tab must stay in the one available title row")
        let window = NSWindow(contentRect: sidebar.view.frame, styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = sidebar.view
        sidebar.view.layoutSubtreeIfNeeded()
        let button = bar.overflowForTesting
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let hover = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0)!
        bar.mouseEntered(with: hover)
        let rows = bar.rowsForTesting
        guard let overflowPanel = bar.overflowPanelForTesting else {
            throw Failure(description: "Overflow popup must open inside an UnfoldingPopoverPanel")
        }
        try expect(overflowPanel.isShown && overflowPanel.parent === window
                   && overflowPanel.hasShadow && overflowPanel.isOpaque
                   && !overflowPanel.ignoresMouseEvents && !overflowPanel.canBecomeKey,
                   "Overflow popup must use GitChangePopover-styled interactive child panel")
        try expect(rows.map(\.titleForTesting) == ["AlphaProject •2", "GammaToolkit", "DeltaEngine •1"]
                   && rows.allSatisfy { !$0.isActive }
                   && rows[0].frame.maxY == rows[1].frame.minY,
                   "Overflow popup must display strictly the overflowed project tabs in order")
        // Verify GitChangeSurfaceView accent stripe rendering on the overflow popup.
        let popupSurface = bar.popupSurfaceForTesting
        guard let rep = popupSurface.bitmapImageRepForCachingDisplay(in: popupSurface.bounds) else {
            throw Failure(description: "Could not create bitmap rep for overflow popupSurface")
        }
        popupSurface.cacheDisplay(in: popupSurface.bounds, to: rep)
        let raw = rep.colorAt(x: 1, y: Int(popupSurface.bounds.midY))
        let stripe = raw.flatMap { c in
            let comps: [CGFloat] = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
            return NSColor(colorSpace: rep.colorSpace, components: comps, count: 4).usingColorSpace(.sRGB)
        }
        let expectedAccent = Theme.cursor.usingColorSpace(.sRGB)
        try expect(stripe != nil && expectedAccent != nil
                   && abs(stripe!.redComponent - expectedAccent!.redComponent) < 0.03
                   && abs(stripe!.greenComponent - expectedAccent!.greenComponent) < 0.03
                   && abs(stripe!.blueComponent - expectedAccent!.blueComponent) < 0.03,
                   "Overflow popup surface must paint the 3pt left accent stripe matching GitChangePopover")
        // Verify close button hover background on both a top-bar tab and an overflow row
        // using a scale-independent non-corner pixel outside the centered xmark glyph.
        func rendersHoverBackground(_ tab: ProjectTabPillView) -> Bool {
            tab.layoutSubtreeIfNeeded()
            let btn = tab.closeButtonForTesting
            guard btn.bounds.width > 4, btn.bounds.height > 4,
                  let before = btn.bitmapImageRepForCachingDisplay(in: btn.bounds),
                  let after = btn.bitmapImageRepForCachingDisplay(in: btn.bounds) else { return false }
            tab.hoverCloseForTesting(false)
            btn.cacheDisplay(in: btn.bounds, to: before)
            tab.hoverCloseForTesting(true)
            let hasFill = tab.isCloseHoveredForTesting && btn.hoverFillColor != nil
            btn.cacheDisplay(in: btn.bounds, to: after)
            tab.resetHover()
            let resetOK = !tab.isCloseHoveredForTesting && btn.hoverFillColor == nil
            let sampleX = before.pixelsWide / 2
            let sampleY = max(1, before.pixelsHigh / 8)
            let p0 = before.colorAt(x: sampleX, y: sampleY)?.usingColorSpace(.sRGB)
            let p1 = after.colorAt(x: sampleX, y: sampleY)?.usingColorSpace(.sRGB)
            let pixelsChanged = p0 != nil && p1 != nil
                && (abs(p0!.alphaComponent - p1!.alphaComponent) > 0.02
                    || abs(p0!.redComponent - p1!.redComponent) > 0.01)
            return hasFill && resetOK && pixelsChanged
        }
        try expect(rendersHoverBackground(bar.visibleTabsForTesting[0]),
                   "Top-bar project tab close button must render a hover background and reset cleanly")
        try expect(rendersHoverBackground(rows[0]),
                   "Overflow popover close button must render a hover background and reset cleanly")

        rows[0].clickForTesting()
        try expect(selected == [0] && bar.rowsForTesting.isEmpty && !overflowPanel.isShown,
                   "Overflow list selection must use the original index and dismiss")

        // Wire live project removal and verify closing inside overflow keeps popup open while
        // overflow persists (preserving resize animation across layout), then auto-dismisses once
        // all remaining tabs fit in the top bar.
        sidebar.onCloseProjectRow = { idx in
            closed.append(idx)
            guard liveProjects.indices.contains(idx) else { return }
            liveProjects.remove(at: idx)
            if let cur = liveActive {
                if cur == idx {
                    liveActive = liveProjects.isEmpty ? nil : min(idx, liveProjects.count - 1)
                } else if cur > idx {
                    liveActive = cur - 1
                }
            }
            sidebar.setProjects(liveProjects, active: liveActive)
            sidebar.view.layoutSubtreeIfNeeded()
        }
        overflowPanel.animatesOffscreenForTesting = true
        bar.mouseEntered(with: hover)
        let expectedUnfold = GitChangePanel.reducesMotion ? "appear-fade" : "appear-unfold"
        let expectedMove = GitChangePanel.reducesMotion ? "move-fade" : "move-unfold"
        let expectedFold = GitChangePanel.reducesMotion ? "disappear-fade" : "disappear-fold"
        try expect(overflowPanel.isShown && overflowPanel.lastAnimationForTesting == expectedUnfold,
                   "Overflow popup must use GitChangePopover unfold animation on show")
        try expect(bar.rowsForTesting.map(\.titleForTesting) == ["AlphaProject •2", "GammaToolkit", "DeltaEngine •1"],
                   "Reopening overflow popup must list the 3 overflowed tabs")
        let priorMouseMoved = window.acceptsMouseMovedEvents
        bar.rowsForTesting[1].clickCloseForTesting() // closes GammaToolkit (index 2)
        try expect(closed == [2] && overflowPanel.isShown
                   && overflowPanel.lastAnimationForTesting == expectedMove
                   && bar.rowsForTesting.map(\.titleForTesting) == ["AlphaProject •2", "DeltaEngine •1"],
                   "Closing an overflow row must keep the popup open, preserve move animation across layout, and refresh remaining overflow rows")
        // Verify bottom-row shrink suppresses exit at the same point but dismisses after moving >4pt away.
        let prevPin = Pointer.pinnedForTesting
        defer { Pointer.pinnedForTesting = prevPin }
        let bottomRowScreen = NSPoint(x: overflowPanel.targetFrame.midX,
                                      y: overflowPanel.targetFrame.minY + 4)
        Pointer.pinnedForTesting = .init(location: bottomRowScreen)
        bar.rowsForTesting[1].clickCloseForTesting() // closes DeltaEngine (bottom row, now index 2)
        try expect(closed == [2, 2] && overflowPanel.isShown
                   && window.acceptsMouseMovedEvents
                   && bar.rowsForTesting.map(\.titleForTesting) == ["AlphaProject •2"],
                   "Closing the bottom overflow row while still overflowing must keep the popup open and track mouse moves")
        let exitEvent = NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0)!
        bar.mouseExited(with: exitEvent)
        RunLoop.main.run(until: Date().addingTimeInterval(0.22))
        try expect(overflowPanel.isShown,
                   "Synthetic mouseExited at the same spot after bottom-row shrink must keep popup open")
        Pointer.pinnedForTesting = .init(location: NSPoint(x: bottomRowScreen.x + 40,
                                                           y: bottomRowScreen.y))
        bar.mouseExited(with: exitEvent)
        let dismissDeadline = Date().addingTimeInterval(1.5)
        while overflowPanel.isShown, Date() < dismissDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        try expect(!overflowPanel.isShown && window.acceptsMouseMovedEvents == priorMouseMoved,
                   "Moving pointer >4pt away and exiting must dismiss the overflow popup and restore acceptsMouseMovedEvents")

        // Reopen and close the last overflowed tab; verify auto-dismiss and click-blocking during fold.
        Pointer.pinnedForTesting = prevPin
        bar.mouseEntered(with: hover)
        bar.rowsForTesting[0].clickCloseForTesting() // closes AlphaProject (index 0); only BetaService left
        try expect(closed == [2, 2, 0] && !overflowPanel.isShown && overflowPanel.isClosing
                   && overflowPanel.ignoresMouseEvents
                   && overflowPanel.lastAnimationForTesting == expectedFold
                   && bar.rowsForTesting.isEmpty && bar.overflowForTesting.isHidden
                   && bar.visibleTabsForTesting.map(\.titleForTesting) == ["BetaService"],
                   "Closing the last overflowed tab must fold-dismiss the popup, block clicks while folding, and hide the overflow button")
        overflowPanel.animatesOffscreenForTesting = false
        overflowPanel.close()
        try expect(!overflowPanel.ignoresMouseEvents,
                   "Finishing dismissal must restore interactivity on the reusable overflow panel")

        // Restore full project set and verify widening behavior.
        liveProjects = Array(projects.prefix(3))
        sidebar.onCloseProjectRow = { closed.append($0) }
        selected.removeAll()
        closed.removeAll()
        configure(1)

        bar.mouseEntered(with: hover)
        window.setContentSize(NSSize(width: 680, height: 500))
        sidebar.view.layoutSubtreeIfNeeded()
        let tabs = bar.visibleTabsForTesting
        let originalFraction = split.fraction
        split.fraction = 0.37
        split.layoutSubtreeIfNeeded()
        try expect(heading.columnDivider == split.divider
                   && heading.pullButton.frame.minX > split.divider
                   && split.lightRectForTesting.maxY == heading.frame.maxY,
                   "Resize must keep the branch heading and highlight aligned with the full divider")
        split.fraction = originalFraction
        split.layoutSubtreeIfNeeded()
        try expect(tabs.count == 3 && tabs.allSatisfy { $0.frame.minY == 0 }
                   && bar.overflowForTesting.isHidden && bar.rowsForTesting.isEmpty,
                   "Widening must restore all tabs in a single row and dismiss the popup")
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        try expect(tabs[0].menu(for: click) == nil, "Project tabs must not add a context menu")
        tabs[1].clickForTesting()
        tabs[1].clickCloseForTesting()
        try expect(selected == [1] && closed == [1], "Active tab must support collapse and close")
        configure(0)
        try expect(heading.project?.name == "AlphaProject" && heading.project?.changes == 2,
                   "The headings must switch to the current project and its change count")
        heading.closeButton.performClick(nil)
        try expect(closed.last == 0, "The restored close button must target the active project")
        configure(nil)
        try expect(split.header == nil && split.firstPaneRect.height == split.bounds.height,
                   "A collapsed project must leave no stale heading or gap")
        try expect(panel.lastTransitionForTesting == "collapse-instant" && !panel.columnsForTesting.showsSecond,
                   "Collapsing returns to the start page")
        configure(2)
        try expect(!panel.columnsForTesting.showsSecond && heading.pullButton.isHidden
                   && heading.project?.name == "GammaToolkit" && heading.columnDivider == split.bounds.width,
                   "A non-repository must have a full-width folder heading and no Git actions")
        sidebar.setProjects([], active: nil)
        sidebar.view.layoutSubtreeIfNeeded()
        try expect(bar.visibleTabsForTesting.isEmpty && bar.overflowForTesting.isHidden,
                   "Empty windows must not offer stale tabs")

        let prevPanelPalette = Theme.palette
        defer {
            Theme.apply(prevPanelPalette)
            panel.refreshAppearance()
        }
        Theme.apply(Theme.palette.id == ThemePalette.githubLight.id ? .paperLight : .githubLight)
        panel.refreshAppearance()
        let divColor = panel.columnsForTesting.dividerColorForTesting.usingColorSpace(.sRGB)
        let expectedColor = Theme.divider.usingColorSpace(.sRGB)
        try expect(divColor != nil && expectedColor != nil
                   && abs(divColor!.redComponent - expectedColor!.redComponent) < 0.02
                   && abs(divColor!.greenComponent - expectedColor!.greenComponent) < 0.02
                   && abs(divColor!.blueComponent - expectedColor!.blueComponent) < 0.02,
                   "refreshAppearance must update ProjectColumnsView divider color")

        print("  [PASS] testProjectTabBarAndActivePanel")
    }

    static func testSVGPreviewTransparentCheckerboard() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 64 64">
          <rect x="32" y="0" width="32" height="32" fill="#0066cc"/>
        </svg>
        """
        guard let renderedSVG = SVGPreviewView.render(svg) else {
            throw Failure(description: "Failed to render test SVG")
        }
        let preview = SVGPreviewView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        preview.show([SVGPreviewView.Pane(
            title: nil, image: renderedSVG,
            caption: SVGPreviewView.caption(name: "icon.svg", image: renderedSVG, bytes: svg.utf8.count),
            note: nil)])
        preview.layoutSubtreeIfNeeded()

        guard let imagePreview = preview.subviews.compactMap({ $0 as? ImagePreviewView }).first,
              let scrollView = imagePreview.subviews.compactMap({ $0 as? NSScrollView }).first,
              let canvas = scrollView.documentView else {
            throw Failure(description: "SVGPreviewView did not host an ImagePreviewView canvas")
        }
        let imageFrame = imagePreview.imageFrameForTesting
        try expect(imageFrame.width >= 32 && imageFrame.height >= 32,
                   "Expected non-trivial rendered SVG frame, got \(imageFrame)")

        func renderCanvas(dirtyRect: NSRect) throws -> NSBitmapImageRep {
            let width = max(1, Int(ceil(canvas.bounds.width)))
            let height = max(1, Int(ceil(canvas.bounds.height)))
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
                throw Failure(description: "Could not allocate bitmap for SVG checkerboard test")
            }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            canvas.draw(dirtyRect)
            return bitmap
        }

        func sampleTile(_ bitmap: NSBitmapImageRep, col: Int, row: Int) throws -> NSColor {
            let vx = imageFrame.minX + (CGFloat(col) + 0.5) * 8
            let vy = imageFrame.minY + (CGFloat(row) + 0.5) * 8
            let px = Int(floor(vx))
            let py = bitmap.pixelsHigh - 1 - Int(floor(vy))
            guard let color = bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else {
                throw Failure(description: "Could not sample pixel at (\(px), \(py))")
            }
            return color
        }

        func isNeutral(_ color: NSColor, around target: CGFloat, tolerance: CGFloat = 0.04) -> Bool {
            abs(color.redComponent - target) < tolerance
                && abs(color.greenComponent - target) < tolerance
                && abs(color.blueComponent - target) < tolerance
                && abs(color.redComponent - color.greenComponent) < 0.02
                && abs(color.greenComponent - color.blueComponent) < 0.02
        }

        let full = try renderCanvas(dirtyRect: canvas.bounds)
        // Bottom-left quadrant of the SVG (rows 0..3, cols 0..3 in AppKit unflipped coords) is transparent.
        let c00 = try sampleTile(full, col: 0, row: 0)
        let c10 = try sampleTile(full, col: 1, row: 0)
        let c01 = try sampleTile(full, col: 0, row: 1)
        let c11 = try sampleTile(full, col: 1, row: 1)

        let white: CGFloat = 1.0
        let gray: CGFloat = CGFloat(0xd9) / 255.0
        let matchesWhiteGray =
            (isNeutral(c00, around: gray) && isNeutral(c11, around: gray)
             && isNeutral(c10, around: white) && isNeutral(c01, around: white))
            || (isNeutral(c00, around: white) && isNeutral(c11, around: white)
                && isNeutral(c10, around: gray) && isNeutral(c01, around: gray))
        try expect(matchesWhiteGray,
                   "Transparent SVG background must render light gray/white checkerboard, got c00=\(c00) c10=\(c10) c01=\(c01) c11=\(c11)")

        // Top-right quadrant contains the opaque #0066cc rect from the SVG.
        let opaque = try sampleTile(full, col: 5, row: 5)
        try expect(opaque.blueComponent > 0.65 && opaque.redComponent < 0.15,
                   "Opaque SVG content must draw over the checkerboard, got \(opaque)")

        // Partial dirty-rect redraw starting on an odd tile must preserve checkerboard phase.
        let partialRect = NSRect(x: imageFrame.minX + 8, y: imageFrame.minY + 8,
                                 width: 16, height: 16)
        let partial = try renderCanvas(dirtyRect: partialRect)
        let p11 = try sampleTile(partial, col: 1, row: 1)
        let p21 = try sampleTile(partial, col: 2, row: 1)
        try expect(abs(p11.redComponent - c11.redComponent) < 0.03
                   && abs(p21.redComponent - c10.redComponent) < 0.03,
                   "Partial dirtyRect redraw shifted checkerboard phase: p11=\(p11) vs c11=\(c11), p21=\(p21) vs c10=\(c10)")

        // Standalone ImagePreviewView (scrollView.minY == 28, not a multiple of 8)
        // must lock checkerboard tiles strictly to imageFrame.origin with no edge shift.
        let standalone = ImagePreviewView(frame: NSRect(x: 0, y: 0, width: 200, height: 180))
        standalone.updateVectorImage(renderedSVG, caption: "icon.svg")
        standalone.layoutSubtreeIfNeeded()
        guard let stScroll = standalone.subviews.compactMap({ $0 as? NSScrollView }).first,
              let stCanvas = stScroll.documentView else {
            throw Failure(description: "Standalone ImagePreviewView missing canvas")
        }
        let stFrame = standalone.imageFrameForTesting
        let stW = max(1, Int(ceil(stCanvas.bounds.width)))
        let stH = max(1, Int(ceil(stCanvas.bounds.height)))
        guard let stBitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: stW, pixelsHigh: stH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let stCtx = NSGraphicsContext(bitmapImageRep: stBitmap) else {
            throw Failure(description: "Could not allocate bitmap for standalone ImagePreviewView")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = stCtx
        stCanvas.draw(stCanvas.bounds)
        NSGraphicsContext.restoreGraphicsState()
        func sampleOffset(_ dx: CGFloat, _ dy: CGFloat) throws -> NSColor {
            let px = Int(floor(stFrame.minX + dx))
            let py = stBitmap.pixelsHigh - 1 - Int(floor(stFrame.minY + dy))
            guard let c = stBitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else {
                throw Failure(description: "Could not sample standalone pixel at (\(px), \(py))")
            }
            return c
        }
        // Pixels at dx=1 and dx=7 (within tile 0) must both be gray; dx=9 and dx=15 (tile 1) must both be white.
        let t0Left = try sampleOffset(1, 4)
        let t0Right = try sampleOffset(7, 4)
        let t1Left = try sampleOffset(9, 4)
        let t1Right = try sampleOffset(15, 4)
        try expect(isNeutral(t0Left, around: gray) && isNeutral(t0Right, around: gray)
                   && isNeutral(t1Left, around: white) && isNeutral(t1Right, around: white),
                   "Standalone ImagePreviewView checkerboard shifted from imageFrame.origin: t0=(\(t0Left), \(t0Right)) t1=(\(t1Left), \(t1Right))")

        print("  [PASS] testSVGPreviewTransparentCheckerboard")
    }

    static func testMemoryAndLifecycleFixes() throws {
        // L1: Saving an untitled or modified document via completeSaveAs must detach
        // the layout manager before releasing ownership so DocumentStore does not leak it.
        let dir = try tempDir("memory-lifecycle")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pane = EditorPaneViewController()
        pane.view.frame = NSRect(x: 0, y: 0, width: 640, height: 400)
        pane.onTabOpened = { [weak pane] url in
            guard let pane else { return }
            DocumentStore.shared.registerOpen(url, owner: pane)
        }
        pane.onTabClosed = { [weak pane] url in
            guard let pane else { return }
            DocumentStore.shared.unregisterOpen(url, owner: pane)
        }
        defer { pane.prepareForClose() }

        pane.newUntitledFile()
        guard let untitledDoc = pane.currentDocument else {
            throw Failure(description: "newUntitledFile did not create a currentDocument")
        }
        let untitledURL = untitledDoc.url
        untitledDoc.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "hello world\n")
        let savedURL1 = dir.appendingPathComponent("saved1.txt")
        try expect(pane.completeSaveAs(doc: untitledDoc, to: savedURL1),
                   "completeSaveAs of untitled doc should succeed")
        try expect(!DocumentStore.shared.documentIsCached(untitledURL),
                   "Untitled document must be evicted from DocumentStore after Save As")

        guard let savedDoc1 = pane.currentDocument else {
            throw Failure(description: "Expected saved1.txt to be active after Save As")
        }
        savedDoc1.storage.replaceCharacters(
            in: NSRange(location: savedDoc1.storage.length, length: 0), with: "modified 中文 🚀\n")
        savedDoc1.isModified = true
        let savedURL2 = dir.appendingPathComponent("saved2.txt")
        try expect(pane.completeSaveAs(doc: savedDoc1, to: savedURL2),
                   "completeSaveAs of modified doc should succeed")
        try expect(!DocumentStore.shared.documentIsCached(savedURL1),
                   "Modified source document must not leak in DocumentStore after Save As")

        // L1 (same-URL Save As): saving over the current URL must retain DocumentStore ownership.
        try expect(pane.completeSaveAs(doc: savedDoc1, to: savedURL2),
                   "completeSaveAs to same URL should succeed")
        try expect(DocumentStore.shared.isOpenInTab(savedURL2),
                   "completeSaveAs to same URL must not drop DocumentStore ownership")

        // L1 (duplicate-tab Save As): saving onto an already-open tab must not corrupt
        // an adjacent tab's saved selection or leak the source document.
        let neighborURL = dir.appendingPathComponent("neighbor.txt")
        let dupTargetURL = dir.appendingPathComponent("dupTarget.txt")
        try "0123456789\nabcdefghij\n".write(to: neighborURL, atomically: true, encoding: .utf8)
        try "target content\n".write(to: dupTargetURL, atomically: true, encoding: .utf8)
        pane.open(url: neighborURL)
        let neighborSelection = NSRange(location: 5, length: 3)
        pane.textViewForTesting.setSelectedRange(neighborSelection)
        pane.open(url: dupTargetURL)
        // Open tabs: [savedURL2, neighborURL, dupTargetURL]; Save As savedURL2 -> dupTargetURL.
        pane.activate(index: 0)
        guard let srcForDup = pane.currentDocument else {
            throw Failure(description: "Expected savedURL2 at index 0")
        }
        pane.textViewForTesting.setSelectedRange(NSRange(location: 0, length: 0))
        try expect(pane.completeSaveAs(doc: srcForDup, to: dupTargetURL),
                   "completeSaveAs onto already-open tab should succeed")
        try expect(!DocumentStore.shared.documentIsCached(savedURL2),
                   "Source document must be evicted after duplicate-tab Save As")
        pane.open(url: neighborURL)
        try expect(pane.textViewForTesting.selectedRange().location == neighborSelection.location,
                   "Duplicate-tab Save As must preserve adjacent tab's saved caret location, got \(pane.textViewForTesting.selectedRange())")

        // M1: Async currentSymbolName resolves off-main, updates on language override,
        // and does not return stale symbols after close + disk edit + reopen.
        var lastSymbol: String?
        pane.onCaretPositionChanged = { pos in lastSymbol = pos?.currentSymbol }
        let symFile = dir.appendingPathComponent("SymbolTest.swift")
        let symSrc1 = "func alphaSymbol() {\n    let x = 1\n}\n"
        try symSrc1.write(to: symFile, atomically: true, encoding: .utf8)
        pane.open(url: symFile)
        pane.textViewForTesting.setSelectedRange(NSRange(location: 25, length: 0))
        let waitSymbol: (String?, TimeInterval) -> Bool = { expected, timeout in
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if lastSymbol == expected { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return lastSymbol == expected
        }
        try expect(waitSymbol("alphaSymbol", 2.0),
                   "Async currentSymbolName should report alphaSymbol, got \(String(describing: lastSymbol))")
        // Language override to Python (which does not parse Swift `func`) must clear stale Swift symbol.
        pane.setLanguageSpec(SyntaxHighlighter.spec(forExtension: "py"))
        try expect(waitSymbol(nil, 2.0),
                   "Language override must invalidate cached symbol outline, got \(String(describing: lastSymbol))")
        pane.setLanguageSpec(SyntaxHighlighter.spec(forExtension: "swift"))
        try expect(waitSymbol("alphaSymbol", 2.0),
                   "Restoring Swift language must re-extract alphaSymbol, got \(String(describing: lastSymbol))")
        // Close tab, overwrite file on disk while another tab stays open, then reopen:
        if let symIdx = pane.openURLs.firstIndex(of: symFile) {
            pane.close(index: symIdx, reopenable: false, confirmed: true)
        }
        try "func betaSymbol() {\n    let y = 2\n}\n".write(to: symFile, atomically: true, encoding: .utf8)
        pane.open(url: symFile)
        pane.textViewForTesting.setSelectedRange(NSRange(location: 24, length: 0))
        try expect(waitSymbol("betaSymbol", 2.0),
                   "Reopening a closed/edited file must not hit stale cached symbol outline, got \(String(describing: lastSymbol))")
        pane.onCaretPositionChanged = nil

        // M2: Cached UTF-8 byte count stays exact across ASCII, CJK, and emoji edits.
        guard let activeDoc = pane.currentDocument else {
            throw Failure(description: "Expected active document")
        }
        try expect(activeDoc.utf8ByteCount == Int64(activeDoc.text.utf8.count),
                   "utf8ByteCount mismatch before edit")
        activeDoc.storage.replaceCharacters(
            in: NSRange(location: activeDoc.storage.length, length: 0), with: "追加🎉")
        try expect(activeDoc.utf8ByteCount == Int64(activeDoc.text.utf8.count),
                   "utf8ByteCount must update after text edit")

        // L3: MarkdownPreviewView.clear() must release static MarkdownSyntaxTree.inlineCache.
        let mdView = MarkdownPreviewView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        mdView.show(markdown: "# Title\n\nParagraph with **bold** and `code`.\n",
                    documentURL: dir.appendingPathComponent("doc.md"))
        try expect(MarkdownSyntaxTree.inlineCacheCountForTesting > 0,
                   "Expected MarkdownSyntaxTree.inlineCache to populate during render")
        mdView.clear()
        try expect(MarkdownSyntaxTree.inlineCacheCountForTesting == 0,
                   "MarkdownPreviewView.clear() must release MarkdownSyntaxTree.inlineCache")

        // M3: DefinitionNavigator.resolve respects cancellation and candidate cap.
        let fileA = dir.appendingPathComponent("Caller.swift")
        let fileB = dir.appendingPathComponent("Callee.swift")
        let callerSrc = "let _ = uniqueCrossFileTarget()\n"
        try callerSrc.write(to: fileA, atomically: true, encoding: .utf8)
        try "func uniqueCrossFileTarget() {}\n".write(to: fileB, atomically: true, encoding: .utf8)
        let symOffset = (callerSrc as NSString).range(of: "uniqueCrossFileTarget").location
        let cancelled = CancellationToken()
        cancelled.cancel()
        try expect(DefinitionNavigator.resolve(
            text: callerSrc, sourceURL: fileA, projectRoot: dir, utf16Location: symOffset,
            cancellation: cancelled) == nil,
                   "DefinitionNavigator.resolve must abort when cancellation token is cancelled")
        try expect(DefinitionNavigator.resolve(
            text: callerSrc, sourceURL: fileA, projectRoot: dir, utf16Location: symOffset,
            maxCrossFileCandidates: 0) == nil,
                   "DefinitionNavigator.resolve must respect maxCrossFileCandidates cap")
        let resolved = DefinitionNavigator.resolve(
            text: callerSrc, sourceURL: fileA, projectRoot: dir, utf16Location: symOffset,
            maxCrossFileCandidates: 10)
        try expect(resolved?.url.lastPathComponent == "Callee.swift",
                   "DefinitionNavigator.resolve should still find cross-file declaration within cap")

        // M4: SVGPreviewView and ChangeFrameOverlay render via layers/subviews without backing bitmaps.
        let svgPreview = SVGPreviewView(frame: NSRect(x: 0, y: 0, width: 400, height: 220))
        let tinySVG = SVGPreviewView.render("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"16\" height=\"16\"><rect width=\"16\" height=\"16\" fill=\"#000\"/></svg>")
        svgPreview.show([
            SVGPreviewView.Pane(title: "Before", image: tinySVG, caption: "16 × 16", note: nil),
            SVGPreviewView.Pane(title: "After", image: tinySVG, caption: "16 × 16", note: "Updated"),
        ])
        svgPreview.layoutSubtreeIfNeeded()
        svgPreview.refreshFonts()
        try expect(svgPreview.wantsUpdateLayer,
                   "SVGPreviewView must keep wantsUpdateLayer == true (no backing bitmap)")
        let svgPictures = svgPreview.subviews.compactMap { $0 as? ImagePreviewView }
        let visibleLabels = svgPreview.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
        let flatLines = svgPreview.subviews.compactMap { $0 as? FlatView }.filter { !($0 is ImagePreviewView) }
        try expect(svgPictures.count == 2 && svgPictures[0].frame.maxX < svgPictures[1].frame.minX,
                   "SVGPreviewView must lay out two side-by-side ImagePreviewView panes")
        try expect(visibleLabels.map(\.stringValue) == ["Before", "After", "Updated"],
                   "SVGPreviewView must show title/note labels via NSTextField subviews, got \(visibleLabels.map(\.stringValue))")
        try expect(flatLines.count == 2 && flatLines.allSatisfy(\.wantsUpdateLayer),
                   "SVGPreviewView seam and divider must be layer-backed FlatViews")

        let hostScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        let docView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        hostScroll.documentView = docView
        let changeFrame = ChangeFrameOverlay(frame: hostScroll.bounds)
        changeFrame.scrollView = hostScroll
        hostScroll.addSubview(changeFrame)
        changeFrame.frame(rows: NSRect(x: 0, y: 20, width: 200, height: 40),
                          colour: Theme.green, animated: false, revealing: false)
        changeFrame.updateLayer()
        try expect(changeFrame.wantsUpdateLayer && changeFrame.layer?.contents == nil,
                   "ChangeFrameOverlay must render via border sublayers with no backing bitmap")
        let sublayers = changeFrame.layer?.sublayers ?? []
        try expect(sublayers.count == 2 && sublayers.allSatisfy { !$0.isHidden && $0.frame.width > 100 && $0.frame.height >= 36 },
                   "ChangeFrameOverlay updateLayer must size and show both glow and border sublayers")
        changeFrame.clear()
        changeFrame.updateLayer()
        try expect(sublayers.allSatisfy(\.isHidden),
                   "ChangeFrameOverlay.clear() must hide both border sublayers")

        // M5: DocumentStore eviction enforces maxCachedBytes when SVGDiffSides carries large payloads.
        let cleanBgURL = dir.appendingPathComponent("evictable-clean.txt")
        try "evict me\n".write(to: cleanBgURL, atomically: true, encoding: .utf8)
        _ = DocumentStore.shared.document(for: cleanBgURL)
        try expect(DocumentStore.shared.documentIsCached(cleanBgURL),
                   "Clean background file should start cached before SVG diff eviction test")
        let svgDiffURL = URL(string: "\(DocumentStore.diffScheme):///tmp/test.svg?path=test.svg")!
        let largePayload = Data(repeating: 0x41, count: 13 * 1024 * 1024)
        let svgDoc = DocumentStore.shared.setVirtualDocument(
            url: svgDiffURL, text: "+<svg/>", displayName: "test.svg (diff)",
            svgDiffSides: SVGDiffSides(before: largePayload, after: largePayload))
        try expect(svgDoc.estimatedMemoryCost >= 26 * 1024 * 1024,
                   "Document.estimatedMemoryCost must include SVGDiffSides payload bytes")
        try expect(!DocumentStore.shared.documentIsCached(cleanBgURL),
                   "setVirtualDocument with large SVGDiffSides must trigger DocumentStore eviction")
        DocumentStore.shared.releaseTransientMemory()

        // Tier 1: LineIndex in-place apply matches full rebuild across insert/delete/replace.
        let mutable = NSMutableString(string: "a\nbb\nccc\ndddd\n")
        var idx = LineIndex(mutable)
        let edits: [(NSRange, String)] = [
            (NSRange(location: 2, length: 3), "x\ny\nz\n"),
            (NSRange(location: 0, length: 4), ""),
            (NSRange(location: mutable.length - 5, length: 2), "hello\nworld"),
        ]
        for (range, rep) in edits {
            let clamped = NSRange(location: min(range.location, mutable.length),
                                  length: min(range.length, max(0, mutable.length - range.location)))
            let delta = (rep as NSString).length - clamped.length
            mutable.replaceCharacters(in: clamped, with: rep)
            idx.apply(editedRange: NSRange(location: clamped.location, length: (rep as NSString).length),
                      delta: delta, text: mutable)
            let fresh = LineIndex(mutable)
            try expect(idx.starts == fresh.starts && idx.length == fresh.length,
                       "In-place LineIndex.apply diverged from fresh rebuild: \(idx.starts) vs \(fresh.starts)")
        }

        // Tier 1: Binary-search GitLineChanges.change(at:in:) matches ranges and gaps.
        let sampleChanges = [
            GitLineChanges.Change(kind: .added, lines: 2...4, removed: [], added: ["a", "b", "c"]),
            GitLineChanges.Change(kind: .modified, lines: 10...12, removed: ["o"], added: ["n"]),
            GitLineChanges.Change(kind: .deleted, lines: 20...20, removed: ["d"], added: []),
        ]
        try expect(GitLineChanges.change(at: 1, in: sampleChanges) == nil
                   && GitLineChanges.change(at: 2, in: sampleChanges)?.kind == .added
                   && GitLineChanges.change(at: 4, in: sampleChanges)?.kind == .added
                   && GitLineChanges.change(at: 7, in: sampleChanges) == nil
                   && GitLineChanges.change(at: 11, in: sampleChanges)?.kind == .modified
                   && GitLineChanges.change(at: 20, in: sampleChanges)?.kind == .deleted
                   && GitLineChanges.change(at: 21, in: sampleChanges) == nil,
                   "Binary-search GitLineChanges.change(at:in:) returned wrong result")

        // Tier 1: LargeFilePreviewView.scan finds needle spanning 1 MB chunk boundary.
        let boundaryFile = dir.appendingPathComponent("chunk-boundary.log")
        var blob = Data(repeating: 0x61, count: 1024 * 1024 - 4) // 1 MB - 4 bytes of 'a'
        blob.append(Data("BOUNDARY_NEEDLE".utf8))
        blob.append(Data(repeating: 0x62, count: 1024))
        try blob.write(to: boundaryFile)
        let boundaryHit = LargeFilePreviewView.scan(
            url: boundaryFile, forQuery: "boundary_needle", startingAt: 0)
        try expect(boundaryHit == UInt64(1024 * 1024 - 4),
                   "LargeFilePreviewView.scan missed 1 MB boundary match: got \(String(describing: boundaryHit))")

        // Tier 2: Dynamic undo levels and MarkdownPreviewView document-backed render.
        try expect(EditorPaneViewController.undoLevels(forCharacterCount: 100_000) == 200
                   && EditorPaneViewController.undoLevels(forCharacterCount: 1_000_000) == 50
                   && EditorPaneViewController.undoLevels(forCharacterCount: 3_000_000) == 20,
                   "Dynamic undoLevels scaling mismatch")
        let mdFileURL = dir.appendingPathComponent("backed.md")
        try "# First\n\nSome **bold** and *italic* text.\n".write(to: mdFileURL, atomically: true, encoding: .utf8)
        let mdDoc = Document(url: mdFileURL)
        let backedMDView = MarkdownPreviewView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        backedMDView.show(document: mdDoc)
        try expect(backedMDView.renderedTextForTesting.contains("First")
                   && backedMDView.renderedTextForTesting.contains("bold")
                   && backedMDView.renderedTextForTesting.contains("italic"),
                   "Document-backed MarkdownPreviewView render failed")
        backedMDView.refreshFonts()
        try expect(backedMDView.renderedTextForTesting.contains("First"),
                   "Document-backed MarkdownPreviewView.refreshFonts must preserve content")
        backedMDView.clear()

        // Tier 2: Large diff (> maxMarkerKernLength) omits `.kern` consistently on +, -, and space lines.
        let lineBody = String(repeating: "x", count: 64) + "\n"
        var largeDiff = " " + lineBody + "+" + lineBody + "-" + lineBody
        while largeDiff.utf16.count <= DiffHighlighter.maxMarkerKernLength + 1024 {
            largeDiff += " " + lineBody
        }
        let diffStorage = NSTextStorage(string: largeDiff)
        _ = DiffHighlighter.applyWithLineNumbers(to: diffStorage)
        let lineStride = 1 + lineBody.utf16.count
        let spaceKern = diffStorage.attribute(.kern, at: 0, effectiveRange: nil)
        let plusKern = diffStorage.attribute(.kern, at: lineStride, effectiveRange: nil)
        let minusKern = diffStorage.attribute(.kern, at: lineStride * 2, effectiveRange: nil)
        try expect(spaceKern == nil && plusKern == nil && minusKern == nil,
                   "Large diff must omit .kern consistently across context/added/removed lines")

        // Tier 1/2: Document.reloadFromDiskIfLatest updates MarkdownPreviewView via show(document:).
        let liveMDURL = dir.appendingPathComponent("live-reload.md")
        try "# Before Reload\n".write(to: liveMDURL, atomically: true, encoding: .utf8)
        pane.open(url: liveMDURL)
        try expect(pane.markdownPreviewForTesting?.renderedTextForTesting.contains("Before Reload") == true,
                   "Initial Markdown preview should display original heading")
        try "# After Reload\n".write(to: liveMDURL, atomically: true, encoding: .utf8)
        let futureDate = Date().addingTimeInterval(5)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: liveMDURL.path)
        DocumentStore.shared.reloadExternalChanges(at: [liveMDURL])
        try expect(pane.markdownPreviewForTesting?.renderedTextForTesting.contains("After Reload") == true,
                   "External disk reload must update document-backed MarkdownPreviewView")

        print("  [PASS] testMemoryAndLifecycleFixes")
    }
}
