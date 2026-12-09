import AppKit

/// App-level concerns only: the menu bar, and the set of open windows.
/// Everything per-window lives in `WorkspaceWindowController`.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var windows: [WorkspaceWindowController] = []
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var hasCompletedInitialActivation = false
    private let recentProjects: RecentProjects
    /// Rebuilt each time the menu opens, so it always reflects current history.
    private let recentMenu = NSMenu(title: "Recent")

    override convenience init() {
        self.init(recentProjects: .shared)
    }

    init(recentProjects: RecentProjects) {
        self.recentProjects = recentProjects
        super.init()
    }

    /// The window the menus should act on.
    private var activeController: WorkspaceWindowController? {
        if let key = NSApp.keyWindow?.windowController as? WorkspaceWindowController { return key }
        if let main = NSApp.mainWindow?.windowController as? WorkspaceWindowController { return main }
        return windows.last
    }

    /// Settings have to be in place before any view exists.
    ///
    /// Views cache the fonts and metrics they are built with, and `openFiles:`
    /// — how Finder and `pz` start the app with a project — runs *before*
    /// `applicationDidFinishLaunching`. Loading settings there meant a window
    /// opened that way was built against the defaults rather than the user's.
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before anything else can throw: a crash report names the frames but
        // not the exception, and the reason is what says which invariant went.
        ExceptionLog.install()
        prepareSettings()
    }

    /// Idempotent: `applicationDidFinishLaunching` still calls it in case a
    /// future entry point reaches that first.
    private func prepareSettings() {
        guard !settingsPrepared else { return }
        settingsPrepared = true
        Settings.shared.load()
        Theme.applyAppearance()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        prepareSettings()
        LauncherInstaller.installIfNeeded()
        // A settings.json written by an older build lacks options added since;
        // rewrite it with the full documented set, keeping the user's values.
        Settings.shared.upgradeFileIfNeeded()
        setupMenu()
        setupMemoryPressureHandling()
        // Diff buffers are synthetic, so nothing could read one back once it was
        // dropped and they were excluded from eviction entirely. With a way to
        // rebuild them from their URL they take part like every other buffer.
        WorkspaceWindowController.registerDiffContentProvider()

        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged),
            name: Settings.didChange, object: nil)

        // When the app is launched WITH a document (Finder open-with, or `pz`),
        // `application(_:openFiles:)` fires BEFORE this method and has already
        // made a window for it. Creating one unconditionally here left an extra
        // empty welcome window alongside the project.
        //
        // Launched with nothing to open, the windows open at the last quit
        // come back, with their projects. Asked for one project, that is all
        // the launch opens.
        if windows.isEmpty, !launchArgumentsOpenSomething {
            restoreSession()
        }
        let controller = frontmostWindow ?? makeWindow()
        NSApp.activate(ignoringOtherApps: true)
        applyLaunchArguments(to: controller)
    }

    // MARK: - Session

    /// The windows, front to back.
    private var orderedWindows: [WorkspaceWindowController] {
        let ordered = NSApp.orderedWindows.compactMap { window in
            windows.first { $0.window === window }
        }
        return ordered + windows.filter { listed in !ordered.contains { $0 === listed } }
    }
    private var frontmostWindow: WorkspaceWindowController? { orderedWindows.first }

    /// Kept for the next launch.
    private func saveSession(_ controllers: [WorkspaceWindowController]) {
        WindowSession.save(controllers.map(\.session))
    }

    /// The windows of the last quit, put back where they stood: made back to
    /// front, so the one that was in front is again. A window whose projects
    /// have all gone from disk is not made.
    private func restoreSession() {
        let screens = NSScreen.screens.map(\.visibleFrame)
        for session in WindowSession.load().reversed() {
            let present = session.projects.contains { path in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                    && isDirectory.boolValue
            }
            guard present else { continue }
            let controller = makeWindow(
                frame: WorkspaceWindowController.restorableFrame(session, screens: screens))
            controller.restore(session)
        }
    }

    func restoreSessionForTesting() { restoreSession() }
    func saveSessionForTesting() { saveSession(orderedWindows) }

    private var settingsPrepared = false
    var settingsPreparedForTesting: Bool { settingsPrepared }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting is not closing a window, and AppKit only sends
    /// `windowShouldClose` for the latter. Puzzle is not an NSDocument app, so
    /// nothing else reviews open buffers on the way out: without this, ⌘Q threw
    /// away every edit made since the last focus change, along with any document
    /// whose autosave had been held back by a change on disk.
    ///
    /// Cancelling one of those conflict questions cancels the quit, the same way
    /// it keeps a window open.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for controller in windows {
            guard controller.editor.confirmClose() else { return .terminateCancel }
        }
        // With no window left this is the quit that closing the last one
        // brings, which kept that window as it closed.
        if !windows.isEmpty { saveSession(orderedWindows) }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        windows.forEach { $0.editor.detachAllPanes() }
    }

    /// FSEvents normally delivers external Git changes while Puzzle is in the
    /// background. Refresh on activation as a fallback for coalesced/missed
    /// events and for repositories whose metadata directory was replaced.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard hasCompletedInitialActivation else {
            hasCompletedInitialActivation = true
            return
        }
        windows.forEach { $0.refreshExternalGitState() }
    }

    private func setupMemoryPressureHandling() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            self?.windows.forEach { $0.releaseTransientMemory() }
            DocumentStore.shared.releaseTransientMemory()
            FileIcons.releaseTransientMemory()
        }
        source.resume()
        memoryPressureSource = source
    }

    /// Finder and `pz` use the same routing as the in-app file picker.
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        // This can be the first delegate call of the process, before any
        // window — and therefore any cached colour — exists.
        prepareSettings()
        let handled = openURLs(filenames.map { URL(fileURLWithPath: $0) })
        NSApp.activate(ignoringOtherApps: true)
        sender.reply(toOpenOrPrint: handled ? .success : .failure)
    }

    /// Reuse an owning project before considering the requesting welcome
    /// window or creating a workspace. Every external/open-panel entry point
    /// goes through this method so it cannot create duplicate project windows.
    @discardableResult
    func openURLs(_ urls: [URL], from source: WorkspaceWindowController? = nil) -> Bool {
        var handled = false
        // Open explicitly selected folders before their files, regardless of
        // the order returned by a multiple-selection panel or Finder.
        let items = urls.compactMap { url -> (url: URL, isDirectory: Bool)? in
            var isDir: ObjCBool = false
            guard url.isFileURL,
                  FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
            return (url.standardizedFileURL.resolvingSymlinksInPath(), isDir.boolValue)
        }
        for item in items.filter(\.isDirectory) + items.filter({ !$0.isDirectory }) {
            let url = item.url
            let welcome = source.flatMap { $0.hasProject ? nil : $0 }
                ?? windows.first { !$0.hasProject }
            if item.isDirectory {
                // Already open somewhere: switch that window to it rather than
                // stacking a second copy of the same workspace.
                if let found = Self.projectIndex(matching: url,
                                                 in: windows.map(\.projects)) {
                    let target = windows[found.window]
                    target.activateProject(found.project)
                    target.window?.makeKeyAndOrderFront(nil)
                } else if let source, source.hasProject {
                    // Asked for from a window — its own `+`, or its file picker
                    // — so it joins that window's projects.
                    source.openProject(url)
                    source.window?.makeKeyAndOrderFront(nil)
                } else {
                    let target = welcome ?? makeWindow()
                    target.openProject(url)
                    target.window?.makeKeyAndOrderFront(nil)
                }
            } else {
                // A file inside an open project becomes a tab there, in that
                // project: the window switches to the project first, so the
                // tree, Git panel and search are showing the file's own
                // workspace rather than whichever one happened to be up.
                if let found = Self.projectIndex(owning: url,
                                                 in: windows.map(\.projects)) {
                    let target = windows[found.window]
                    target.activateProject(found.project)
                    target.editor.open(url: url)
                    target.window?.makeKeyAndOrderFront(nil)
                } else {
                    let target = welcome ?? makeWindow()
                    if target.projectURL == nil {
                        target.openProject(url.deletingLastPathComponent())
                    }
                    target.editor.open(url: url)
                    target.window?.makeKeyAndOrderFront(nil)
                }
            }
            handled = true
        }
        return handled
    }

    var windowsForTesting: [WorkspaceWindowController] { windows }

    /// The window holding this project, whether or not it is the one showing.
    func window(showingProject url: URL) -> WorkspaceWindowController? {
        Self.projectIndex(matching: url, in: windows.map(\.projects))
            .map { windows[$0.window] }
    }

    /// The window whose project contains this file.
    func window(containing file: URL) -> WorkspaceWindowController? {
        Self.projectIndex(owning: file, in: windows.map(\.projectURL)).map { windows[$0] }
    }

    /// Paths are compared symlink-resolved: `/tmp/x` and `/private/tmp/x` are
    /// the same project, and a plain string prefix would miss that.
    private static func normalized(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Which open project is exactly this folder.
    static func projectIndex(matching folder: URL, in roots: [URL?]) -> Int? {
        let target = normalized(folder)
        return roots.firstIndex { $0.map(normalized) == target }
    }

    /// Which open project contains this file — the deepest one wins, so a file
    /// inside a nested workspace lands in that workspace rather than its parent.
    /// The window whose projects own this file, and which of them it is. A
    /// window holds several projects now, so the answer is a pair; the deepest
    /// project still wins, as a nested workspace must keep its own files.
    static func projectIndex(owning file: URL,
                             in projects: [[URL]]) -> (window: Int, project: URL)? {
        let path = normalized(file)
        return projects.enumerated()
            .flatMap { index, roots in roots.map { (index, $0) } }
            .compactMap { index, root -> (Int, URL, Int)? in
                let rootPath = normalized(root)
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                guard path.hasPrefix(prefix) else { return nil }
                return (index, root, rootPath.count)
            }
            .max { $0.2 < $1.2 }
            .map { (window: $0.0, project: $0.1) }
    }

    /// The window holding exactly this project.
    static func projectIndex(matching url: URL,
                             in projects: [[URL]]) -> (window: Int, project: URL)? {
        let path = normalized(url)
        for (index, roots) in projects.enumerated() {
            if let match = roots.first(where: { normalized($0) == path }) {
                return (window: index, project: match)
            }
        }
        return nil
    }

    static func projectIndex(owning file: URL, in roots: [URL?]) -> Int? {
        let path = normalized(file)
        return roots.enumerated()
            .compactMap { index, root -> (Int, Int)? in
                guard let root else { return nil }
                let rootPath = normalized(root)
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                guard path.hasPrefix(prefix) else { return nil }
                return (index, rootPath.count)
            }
            .max { $0.1 < $1.1 }?.0
    }

    /// Clicking the dock icon with no windows open makes a fresh one.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { makeWindow() }
        return true
    }

    /// Rebuilt on every Dock right-click so changes made by any window appear
    /// immediately. Dock menus should stay action-focused, so they contain only
    /// the ten newest valid projects and no remove/clear management commands.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu(title: "Recent Projects")
        let recents = recentProjects.urls.prefix(10)
        if recents.isEmpty {
            let empty = NSMenuItem(title: "No Recent Projects", action: nil,
                                   keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return menu
        }
        for url in recents {
            let item = recentProjectMenuItem(for: url)
            menu.addItem(item)
        }
        return menu
    }

    // MARK: - Windows

    @discardableResult
    private func makeWindow(frame: NSRect? = nil) -> WorkspaceWindowController {
        let controller = WorkspaceWindowController()
        if let frame { controller.window?.setFrame(frame, display: false) }
        controller.onClose = { [weak self] closed in
            guard let self else { return }
            // The last window closing quits Puzzle: it is what the next
            // launch puts back, as ⌘Q's windows would be.
            if self.windows.count == 1, self.windows.first === closed {
                self.saveSession([closed])
            }
            self.windows.removeAll { $0 === closed }
        }
        controller.onOpenRequested = { [weak self, weak controller] urls in
            self?.openURLs(urls, from: controller)
        }
        windows.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    /// ⌘N — an empty window: the welcome screen with recent projects and an
    /// Open Folder button. Nothing is assumed about which project it is for.
    @objc func newWindow(_ sender: Any?) {
        _ = makeWindow()
    }

    // MARK: - Launch arguments

    /// A folder or a file named on the command line, or a folder in
    /// PUZZLE_OPEN: a launch for that, not for the last session.
    private var launchArgumentsOpenSomething: Bool {
        let named = CommandLine.arguments.dropFirst().contains {
            FileManager.default.fileExists(atPath: $0)
        }
        let preset = ProcessInfo.processInfo.environment["PUZZLE_OPEN"].map { !$0.isEmpty } ?? false
        return named || preset
    }

    private func applyLaunchArguments(to controller: WorkspaceWindowController) {
        let args = CommandLine.arguments
        let preset = args.dropFirst().first(where: {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue
        }) ?? ProcessInfo.processInfo.environment["PUZZLE_OPEN"]

        let fileArgs = args.dropFirst().filter {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && !isDir.boolValue
        }

        DispatchQueue.main.async {
            // No auto file-picker: with no arguments the window shows the
            // welcome screen (recent projects + an Open Folder button).
            // Skip if openFiles already gave this window a project.
            if let preset, !preset.isEmpty, !controller.hasProject {
                controller.openProject(URL(fileURLWithPath: preset))
            }
            for f in fileArgs { controller.editor.open(url: URL(fileURLWithPath: f)) }

            if let i = args.firstIndex(of: "--panel"), i + 1 < args.count {
                switch args[i + 1] {
                case "search":   controller.sidebar.showSearch()
                case "git":      controller.sidebar.showGit()
                case "settings": controller.openSettings()
                default:         controller.sidebar.showFiles()
                }
            }
            if let i = args.firstIndex(of: "--search"), i + 1 < args.count {
                controller.sidebar.showSearch()
                controller.sidebar.performSearch(args[i + 1])
            }
            if let i = args.firstIndex(of: "--find"), i + 1 < args.count {
                controller.editor.showFindBar(seed: args[i + 1])
            }
            // `--history N`: open the History tab and expand the Nth commit.
            if let i = args.firstIndex(of: "--history"), i + 1 < args.count,
                let n = Int(args[i + 1]) {
                controller.sidebar.showGit()
                controller.sidebar.showHistory()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    controller.sidebar.expandCommit(at: n)
                    // `--history-file M` also opens that file's diff.
                    if let j = args.firstIndex(of: "--history-file"), j + 1 < args.count,
                        let m = Int(args[j + 1]) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            controller.sidebar.openCommitFile(commitIndex: n, fileIndex: m)
                        }
                    }
                }
            }
            // `--diff <relative-path>`: show that file's git diff (scripting).
            if let i = args.firstIndex(of: "--diff"), i + 1 < args.count,
               let dir = controller.projectURL {
                let path = args[i + 1]
                if let entry = GitService.status(in: dir).entries.first(where: { $0.path == path }) {
                    controller.sidebar.showGit()
                    controller.showDiff(for: entry, in: dir)
                }
            }
            // `--windows N` opens N extra windows (scripting / screenshots).
            if let i = args.firstIndex(of: "--windows"), i + 1 < args.count,
               let extra = Int(args[i + 1]), extra > 1 {
                for _ in 1..<extra { self.newWindow(nil) }
            }
        }
    }

    // MARK: - Menu

    private func setupMenu() {
        NSApp.mainMenu = buildMainMenu()
    }

    /// Assembled separately from being installed so the arrangement can be
    /// checked without taking over the running application's menu bar.
    private func buildMainMenu() -> NSMenu {
        @discardableResult
        func command(_ title: String, _ action: Selector, _ key: String = "",
                     _ modifiers: NSEvent.ModifierFlags = [.command], in menu: NSMenu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            menu.addItem(item)
            return item
        }
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Puzzle", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…",
                        action: #selector(WorkspaceWindowController.showSettings(_:)),
                        keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Puzzle",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New Window",
                         action: #selector(newWindow(_:)), keyEquivalent: "n")
        fileMenu.addItem(withTitle: "Quick Open…",
                         action: #selector(WorkspaceWindowController.quickOpen(_:)),
                         keyEquivalent: "p")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Save",
                         action: #selector(WorkspaceWindowController.saveDocument(_:)), keyEquivalent: "s")
        fileMenu.addItem(.separator())
        // ⌘W closes the tab, as it does in every editor; the window needs the
        // shift. Closing the last tab still closes the window.
        fileMenu.addItem(withTitle: "Close Tab",
                         action: #selector(WorkspaceWindowController.closeTab(_:)),
                         keyEquivalent: "w")
        let closeWindow = NSMenuItem(title: "Close Window",
                                     action: #selector(NSWindow.performClose(_:)),
                                     keyEquivalent: "w")
        closeWindow.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(closeWindow)
        // ⇧⌘T is the browser's gesture for the same slip of the hand.
        fileMenu.addItem(withTitle: "Reopen Closed Tab",
                         action: #selector(WorkspaceWindowController.reopenClosedTab(_:)),
                         keyEquivalent: "T")
        fileMenuItem.submenu = fileMenu

        // Keep the menu actions and shortcuts alongside the workspace status bar.
        let openMenuItem = NSMenuItem()
        mainMenu.addItem(openMenuItem)
        let openMenu = NSMenu(title: "Open")
        openMenu.addItem(withTitle: "Open Project…",
                         action: #selector(WorkspaceWindowController.openFolder(_:)),
                         keyEquivalent: "o")
        openMenuItem.submenu = openMenu

        // Filled by the delegate when it is pulled down, and using the same
        // project-window matching as Open.
        let recentMenuItem = NSMenuItem()
        mainMenu.addItem(recentMenuItem)
        recentMenu.delegate = self
        recentMenuItem.submenu = recentMenu

        let terminalMenuItem = NSMenuItem()
        mainMenu.addItem(terminalMenuItem)
        let terminalMenu = NSMenu(title: "Terminal")
        terminalMenu.addItem(
            withTitle: "Open Project in Terminal",
            action: #selector(WorkspaceWindowController.openProjectInTerminal(_:)),
            keyEquivalent: "")
        terminalMenuItem.submenu = terminalMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        // Through the responder chain to the editor: with anything else
        // focused, a read-only file, or plain text, the item is unavailable.
        editMenu.addItem(withTitle: "Toggle Comment",
                         action: #selector(PuzzleTextView.toggleComment(_:)), keyEquivalent: "/")
        editMenu.addItem(withTitle: "Indent Lines",
                         action: #selector(PuzzleTextView.indentLines(_:)), keyEquivalent: "]")
        editMenu.addItem(withTitle: "Outdent Lines",
                         action: #selector(PuzzleTextView.outdentLines(_:)), keyEquivalent: "[")
        command("Move Lines Up", #selector(PuzzleTextView.moveLinesUp(_:)), "\u{F700}", [.option], in: editMenu)
        command("Move Lines Down", #selector(PuzzleTextView.moveLinesDown(_:)), "\u{F701}", [.option], in: editMenu)
        command("Insert Line Above", #selector(PuzzleTextView.insertLineAbove(_:)), "\r", [.command, .shift], in: editMenu)
        command("Select Next Occurrence", #selector(PuzzleTextView.selectNextOccurrence(_:)),
                "d", [.command, .shift], in: editMenu)
        command("Add Cursor Above", #selector(PuzzleTextView.addCursorAbove(_:)), "\u{F700}",
                [.command, .option], in: editMenu)
        command("Add Cursor Below", #selector(PuzzleTextView.addCursorBelow(_:)), "\u{F701}",
                [.command, .option], in: editMenu)
        command("Format Document", #selector(WorkspaceWindowController.formatDocument(_:)),
                "f", [.option, .shift], in: editMenu)
        command("Trigger Code Completion", #selector(WorkspaceWindowController.triggerCodeCompletion(_:)),
                " ", [.control, .shift], in: editMenu)
        editMenu.addItem(.separator())
        // Markdown formatting. ⌘B is the sidebar's, as in Zed, so bold takes
        // ⇧⌘B; the others are what every editor uses.
        editMenu.addItem(withTitle: "Bold",
                         action: #selector(PuzzleTextView.toggleMarkdownBold(_:)),
                         keyEquivalent: "B")
        editMenu.addItem(withTitle: "Italic",
                         action: #selector(PuzzleTextView.toggleMarkdownItalic(_:)),
                         keyEquivalent: "i")
        editMenu.addItem(withTitle: "Code",
                         action: #selector(PuzzleTextView.toggleMarkdownCode(_:)),
                         keyEquivalent: "e")
        editMenu.addItem(withTitle: "Link",
                         action: #selector(PuzzleTextView.insertMarkdownLink(_:)),
                         keyEquivalent: "k")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Find in File…",
                         action: #selector(WorkspaceWindowController.findInFile(_:)), keyEquivalent: "f")
        let replaceItem = NSMenuItem(
            title: "Find and Replace…",
            action: #selector(WorkspaceWindowController.findAndReplace(_:)),
            keyEquivalent: "f")
        replaceItem.keyEquivalentModifierMask = [.command, .option]
        editMenu.addItem(replaceItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Go to Line…",
                         action: #selector(WorkspaceWindowController.goToLine(_:)),
                         keyEquivalent: "l")
        command("Go to Definition", #selector(WorkspaceWindowController.goToDefinition(_:)),
                "\u{F70F}", [], in: editMenu)
        command("Go to Matching Bracket", #selector(WorkspaceWindowController.goToMatchingBracket(_:)),
                "\\", [.command, .shift], in: editMenu)
        command("Go Back", #selector(WorkspaceWindowController.goBack(_:)),
                "\u{F702}", [.command, .option], in: editMenu)
        command("Go Forward", #selector(WorkspaceWindowController.goForward(_:)),
                "\u{F703}", [.command, .option], in: editMenu)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Find in Folder…",
                         action: #selector(WorkspaceWindowController.findInFolder(_:)), keyEquivalent: "F")
        editMenuItem.submenu = editMenu

        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "View")
        command("Soft Wrap Code", #selector(WorkspaceWindowController.toggleCodeWrapping(_:)),
                "z", [.option], in: viewMenu)
        let foldingItem = NSMenuItem(title: "Code Folding", action: nil, keyEquivalent: "")
        let foldingMenu = NSMenu(title: "Code Folding")
        command("Fold All", #selector(PuzzleTextView.foldAllCodeBlocks(_:)), "0",
                [.command, .option], in: foldingMenu)
        command("Unfold All", #selector(PuzzleTextView.unfoldAllCodeBlocks(_:)), "]",
                [.command, .option], in: foldingMenu)
        foldingMenu.addItem(.separator())
        for level in 1...9 {
            command("Fold Level \(level)", #selector(PuzzleTextView.foldCodeBlocksAtLevel(_:)),
                    in: foldingMenu).tag = level
        }
        foldingItem.submenu = foldingMenu
        viewMenu.addItem(foldingItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Show Files",
                         action: #selector(WorkspaceWindowController.showFiles(_:)), keyEquivalent: "1")
        viewMenu.addItem(withTitle: "Show Search",
                         action: #selector(WorkspaceWindowController.findInFolder(_:)), keyEquivalent: "2")
        viewMenu.addItem(withTitle: "Show Git",
                         action: #selector(WorkspaceWindowController.showGit(_:)), keyEquivalent: "3")
        viewMenu.addItem(withTitle: "Toggle Sidebar",
                         action: #selector(WorkspaceWindowController.toggleSidebar(_:)), keyEquivalent: "b")
        viewMenu.addItem(withTitle: "Show Markdown Source",
                         action: #selector(PuzzleTextView.toggleMarkdownSource(_:)),
                         keyEquivalent: "M")
        viewMenu.addItem(.separator())
        // A PDF's zoom, with a browser's keys: ⌘= or ⌘+ in, ⌘- out, ⌘0 back
        // to the page fitted to the pane. Greyed out for anything else.
        viewMenu.addItem(withTitle: "Zoom In",
                         action: #selector(WorkspaceWindowController.zoomInPreview(_:)),
                         keyEquivalent: "=")
        let zoomInPlus = NSMenuItem(title: "Zoom In",
                                    action: #selector(WorkspaceWindowController.zoomInPreview(_:)),
                                    keyEquivalent: "+")
        zoomInPlus.isHidden = true
        zoomInPlus.allowsKeyEquivalentWhenHidden = true
        viewMenu.addItem(zoomInPlus)
        viewMenu.addItem(withTitle: "Zoom Out",
                         action: #selector(WorkspaceWindowController.zoomOutPreview(_:)),
                         keyEquivalent: "-")
        viewMenu.addItem(withTitle: "Zoom to Fit",
                         action: #selector(WorkspaceWindowController.zoomPreviewToFit(_:)),
                         keyEquivalent: "0")
        viewMenu.addItem(.separator())
        // The shortcut every tabbed editor and browser uses; without it the
        // tabs could only be reached with the mouse.
        let nextTab = NSMenuItem(title: "Next Tab",
                                 action: #selector(WorkspaceWindowController.selectNextTab(_:)),
                                 keyEquivalent: "]")
        nextTab.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(nextTab)
        let previousTab = NSMenuItem(
            title: "Previous Tab",
            action: #selector(WorkspaceWindowController.selectPreviousTab(_:)),
            keyEquivalent: "[")
        previousTab.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(previousTab)
        viewMenuItem.submenu = viewMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize",
                           action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenuItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        // The application menu is visible. The workspace's status bar offers
        // the project, recent, window, search, and terminal actions in one click.
        //
        // Hidden, not deleted. A key equivalent is dispatched by walking the
        // main menu, so deleting the Edit menu takes ⌘C, ⌘V, ⌘X, ⌘A and ⌘Z
        // with it, in a text editor. Measured: a hidden top-level menu still
        // answers its shortcuts, an absent one does not.
        //
        // The application menu cannot be taken off at all. macOS renders
        // whichever menu is first under the process name whatever its own
        // title says, and that slot is where Quit lives.
        for item in [fileMenuItem, editMenuItem, viewMenuItem, windowMenuItem,
                     openMenuItem, recentMenuItem, terminalMenuItem] {
            item.isHidden = true
        }

        return mainMenu
    }

    func buildMainMenuForTesting() -> NSMenu { buildMainMenu() }

    // MARK: - App actions

    // MARK: - Open Recent

    /// Rebuild just before the submenu is shown.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        populateRecents(menu)
    }

    private func populateRecents(_ menu: NSMenu) {
        menu.removeAllItems()
        let recents = recentProjects.urls
        if recents.isEmpty {
            let empty = NSMenuItem(title: "No Recent Projects", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        for url in recents {
            menu.addItem(recentProjectMenuItem(for: url))

            // Hold ⌥ to remove this entry instead of opening it.
            let remove = NSMenuItem(title: "Remove “\(url.lastPathComponent)” from Recent",
                                    action: #selector(removeRecent(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = url
            remove.isAlternate = true
            remove.keyEquivalentModifierMask = .option
            menu.addItem(remove)
        }
        menu.addItem(.separator())
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecents), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    private func recentProjectMenuItem(for url: URL) -> NSMenuItem {
        let item = NSMenuItem(title: url.lastPathComponent,
                              action: #selector(openRecent(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = url
        item.toolTip = url.path
        return item
    }

    /// Raise an existing project window when opening it again from Recents.
    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openURLs([url], from: activeController)
    }

    @objc private func removeRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        recentProjects.remove(url)
    }

    @objc private func clearRecents() { recentProjects.clear() }

    @objc private func settingsChanged() {
        // A theme saved into the file is painted at once: every view holds
        // tokens, which take the new palette's colours, and draws again.
        Theme.followSettings()
        // Fonts and metrics are baked into each cached highlighter's attribute
        // table, so the cache cannot survive a settings change.
        HighlightService.shared.evictUnused(keeping: [])
        // Re-apply fonts/metrics to every open window.
        DocumentStore.shared.reapplyDisplaySettings()
        windows.forEach { $0.refreshDisplay() }
    }

    @objc private func showAbout() {
        let alert = NSAlert()
        alert.messageText = "Puzzle"
        alert.informativeText = "A minimal native code editor.\nSwift + AppKit."
        alert.runModal()
    }
}
