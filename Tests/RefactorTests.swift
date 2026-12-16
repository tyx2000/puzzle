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
            print("ALL 11 REFACTOR TEST SUITES PASSED")
        } catch {
            fputs("TEST FAILED: \(error)\n", stderr)
            exit(1)
        }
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
        try expect(status.buttons.count == 3
                   && status.buttons[0] === status.openButton
                   && status.buttons[1] === status.searchButton
                   && status.buttons[2] === status.terminalButton,
                   "WorkspaceStatusBar should keep only Open, Search, and Terminal icon buttons")
        status.showGitStatus(branch: "main", changes: 3)
        try expect(!status.gitBranchButton.isHidden && status.gitBranchButton.labelText == "⎇ main •3",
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
        let colorGroups = SettingsWindowController.colorGroupsWithCommon()
        try expect(colorGroups.first?.title == "常用配色" && (colorGroups.first?.fields.count ?? 0) >= 6,
                   "Colors tab should lead with curated 常用配色 group")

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

        // 4. Settings GUI window sizing & theme override mutation
        let settings = Settings.shared
        let prevOverrides = settings.themeOverrides
        defer {
            settings.resetThemeOverrides()
            for (k, v) in prevOverrides { settings.setThemeOverride(k, rgb: v) }
        }
        settings.setThemeOverride("editor_background", rgb: 0x123456)
        try expect(settings.resolvedTheme.editorBackground == 0x123456,
                   "setThemeOverride must immediately affect resolvedTheme")
        settings.setThemeOverride("editor_background", rgb: nil)
        try expect(settings.themeOverrides["editor_background"] == nil,
                   "setThemeOverride(nil) must clear override")

        let win = SettingsWindowController.shared.window
        try expect(win != nil && (win?.frame.width ?? 0) >= 660,
                   "SettingsWindowController must create its GUI window with comfortable width")
        print("  [PASS] testMenubarStatusBarAndSettingsGUI")
    }

    static func testProjectTabBarAndActivePanel() throws {
        let panel = ProjectsPanelViewController(fileTree: FileTreeViewController())
        panel.view.frame = NSRect(x: 0, y: 0, width: 220, height: 500)

        let sampleProjects: [(name: String, branch: String, user: String, changes: Int, path: String)] = [
            (name: "AlphaProject", branch: "main", user: "alice", changes: 2, path: "/tmp/AlphaProject"),
            (name: "BetaService", branch: "dev", user: "bob", changes: 0, path: "/tmp/BetaService"),
            (name: "GammaToolkit", branch: "", user: "", changes: 0, path: "/tmp/GammaToolkit"),
        ]

        var selected: [Int] = []
        var closed: [Int] = []
        panel.onSelect = { selected.append($0) }
        panel.onClose = { closed.append($0) }

        // 1. All inactive: shown in wrapping horizontal ProjectTabBar, no activeRow below.
        panel.configure(projects: sampleProjects, active: nil)
        panel.view.layoutSubtreeIfNeeded()
        try expect(panel.lastTransitionForTesting == nil,
                   "Initial configure must not trigger open/collapse transition")
        try expect(panel.isTabBarShownForTesting, "Tab bar must be visible when inactive projects exist")
        try expect(panel.activeRowForTesting == nil, "No active row should be shown when active is nil")
        try expect(panel.tabBarForTesting.projectIndicesForTesting == [0, 1, 2],
                   "All inactive projects must appear in the tab bar")
        try expect(panel.tabBarForTesting.titlesForTesting == ["AlphaProject •2", "BetaService", "GammaToolkit"],
                   "Tab titles should reflect project names and dirty counts")
        let frames = panel.tabBarForTesting.tabFramesForTesting
        try expect(frames.count == 3, "Expected 3 tab frames")
        let uniqueRows = Set(frames.map { Int(round($0.minY)) })
        try expect(uniqueRows.count >= 2,
                   "Narrow sidebar (220pt) must wrap 3 project tabs onto multiple rows")

        // 2. Activate project 1: removed from tabs, expanded below with activeRow + Git columns.
        panel.configure(projects: sampleProjects, active: 1)
        panel.view.layoutSubtreeIfNeeded()
        try expect(panel.lastTransitionForTesting == "open-instant",
                   "Opening a project offscreen should record open-instant transition, got \(String(describing: panel.lastTransitionForTesting))")
        try expect(panel.isTabBarShownForTesting, "Tab bar remains visible for remaining inactive projects")
        try expect(panel.tabBarForTesting.projectIndicesForTesting == [0, 2],
                   "Active project (index 1) must be removed from top tabs")
        try expect(panel.activeRowForTesting != nil && panel.activeRowForTesting?.isActiveForTesting == true,
                   "Active project must be shown below in active ProjectRowView")
        try expect(panel.activeRowForTesting?.markerRectForTesting == nil,
                   "Active project row must not draw a leading marker bar")
        try expect(panel.columnsForTesting.showsSecond,
                   "Active Git repo project must show right Git column")
        panel.setSyncing(["/tmp/BetaService"])
        try expect(panel.activeRowForTesting?.isSyncingForTesting == true,
                   "setSyncing must update activeRow syncing state")

        // 3. Clicking activeRow or its ✕ collapses it back to tab (invokes onSelect, not onClose).
        panel.activeRowForTesting?.clickCloseForTesting()
        panel.activeRowForTesting?.clickForTesting()
        try expect(selected == [1, 1] && closed.isEmpty,
                   "Active row click and ✕ must collapse back to tab via onSelect, got selected=\(selected) closed=\(closed)")

        // 4. Clicking a top tab selects it; clicking a top tab's ✕ removes it via onClose.
        selected.removeAll()
        closed.removeAll()
        panel.tabBarForTesting.pillsForTesting[0].clickForTesting()
        panel.tabBarForTesting.pillsForTesting[1].clickCloseForTesting()
        try expect(selected == [0] && closed == [2],
                   "Top tab click must select project 0 and tab ✕ must close project 2, got selected=\(selected) closed=\(closed)")

        // 5. Collapsing back (active = nil) returns project 1 into the top tabs.
        panel.configure(projects: sampleProjects, active: nil)
        panel.view.layoutSubtreeIfNeeded()
        try expect(panel.lastTransitionForTesting == "collapse-instant",
                   "Collapsing a project offscreen should record collapse-instant transition, got \(String(describing: panel.lastTransitionForTesting))")
        try expect(panel.tabBarForTesting.projectIndicesForTesting == [0, 1, 2],
                   "Collapsed project must return to top tabs")
        try expect(panel.activeRowForTesting == nil,
                   "Active row must disappear after collapsing")

        // 6. Single project when active hides the empty tab bar completely.
        panel.configure(projects: [sampleProjects[2]], active: 0)
        panel.view.layoutSubtreeIfNeeded()
        try expect(!panel.isTabBarShownForTesting,
                   "Tab bar must be hidden when no inactive projects remain")
        try expect(!panel.columnsForTesting.showsSecond,
                   "Non-repo project must hide Git column")

        // 7. Empty projects list hides both tab bar and active row.
        panel.configure(projects: [], active: nil)
        panel.view.layoutSubtreeIfNeeded()
        try expect(!panel.isTabBarShownForTesting && panel.activeRowForTesting == nil,
                   "Empty projects list must hide both tab bar and active row")

        // 8. Wrapped pill rows keep compact vertical/horizontal gaps, and
        //    resizing width updates intrinsicContentSize and frame.height.
        let wrapProjects: [(name: String, branch: String, user: String, changes: Int, path: String)] = [
            (name: "AA", branch: "", user: "", changes: 0, path: "/tmp/AA"),
            (name: "BB", branch: "", user: "", changes: 0, path: "/tmp/BB"),
            (name: "MediumName", branch: "", user: "", changes: 0, path: "/tmp/MediumName"),
        ]
        panel.view.frame = NSRect(x: 0, y: 0, width: 170, height: 500)
        panel.configure(projects: wrapProjects, active: nil)
        panel.view.layoutSubtreeIfNeeded()
        panel.view.layoutSubtreeIfNeeded()
        let wrapFrames = panel.tabBarForTesting.tabFramesForTesting
        try expect(wrapFrames.count == 3 && wrapFrames[0].minY == wrapFrames[1].minY
                   && wrapFrames[2].minY > wrapFrames[0].minY,
                   "Expected AA and BB on row 0 and MediumName wrapped to row 1")
        try expect(abs(wrapFrames[1].minX - wrapFrames[0].maxX - ProjectTabBar.gap) < 0.5,
                   "Same-row project pills must be separated by ProjectTabBar.gap")
        try expect(abs(wrapFrames[2].minY - wrapFrames[0].maxY - ProjectTabBar.gap) < 0.5,
                   "Wrapped project pill rows must be separated by ProjectTabBar.gap")
        let twoRowHeight = ProjectTabBar.paddingY * 2 + ProjectTabBar.pillHeight * 2 + ProjectTabBar.gap + 1
        try expect(abs(panel.tabBarForTesting.frame.height - twoRowHeight) < 1,
                   "Tab bar frame height must match 2 wrapped pill rows (\(twoRowHeight)), got \(panel.tabBarForTesting.frame.height)")

        // Widen sidebar so all 3 fit on 1 row.
        panel.view.frame = NSRect(x: 0, y: 0, width: 420, height: 500)
        panel.view.layoutSubtreeIfNeeded()
        panel.view.layoutSubtreeIfNeeded()
        let oneRowHeight = ProjectTabBar.paddingY * 2 + ProjectTabBar.pillHeight + 1
        try expect(abs(panel.tabBarForTesting.frame.height - oneRowHeight) < 1,
                   "Widening sidebar must collapse tab bar back to 1 row (\(oneRowHeight)), got \(panel.tabBarForTesting.frame.height)")

        // 9. Hover reset clears pill hover state, and refreshAppearance updates column divider color.
        panel.tabBarForTesting.pillsForTesting[0].hoverForTesting(true)
        try expect(panel.tabBarForTesting.pillsForTesting[0].isHoveredForTesting,
                   "Pill should report hovered before reset")
        panel.resetHover()
        try expect(!panel.tabBarForTesting.pillsForTesting[0].isHoveredForTesting,
                   "resetHover must clear pill hover state")

        let prevOverrides = Settings.shared.themeOverrides
        defer {
            Settings.shared.resetThemeOverrides()
            for (k, v) in prevOverrides { Settings.shared.setThemeOverride(k, rgb: v) }
            panel.refreshAppearance()
        }
        Settings.shared.setThemeOverride("divider", rgb: 0x336699)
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
}
