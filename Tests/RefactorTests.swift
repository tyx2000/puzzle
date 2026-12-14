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
            try testFoldRangeBadgesKeepTheirInkVisible()
            try testHoverNoFlight()
            try testReadOnlyMarkdownPreview()
            try testLargeFilePagedViewer()
            try testSymbolOutline()
            try testReadOnlyAutoSaveAndDocumentControls()
            try testMenubarStatusBarAndSettingsGUI()
            try testProjectTabBarAndActivePanel()
            print("ALL 8 REFACTOR TEST SUITES PASSED")
        } catch {
            fputs("TEST FAILED: \(error)\n", stderr)
            exit(1)
        }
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
