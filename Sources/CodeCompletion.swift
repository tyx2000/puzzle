import AppKit

/// The active pane owns the popup and verifies that both the reply and an
/// accepted edit still belong to the source and caret that requested them.
final class CodeCompletionController {
    private struct Context {
        let id = UUID()
        let revision: Int
        let caret: Int
        let prefix: String
        let replacement: NSRange
        let position: CodeCompletionPosition
        let trigger: String?
    }

    private static let identifierSeparators = CharacterSet.alphanumerics
        .union(.nonBaseCharacters).union(CharacterSet(charactersIn: "_")).inverted

    private weak var textView: PuzzleTextView?
    private weak var document: Document?
    private var route: LSPRoute?
    private var root: URL?
    private var client: LSPCompletionClient?
    private var list: CodeCompletionList?
    private var context: Context?
    private var debounce: DispatchWorkItem?
    private var reply: (contextID: UUID, items: [CodeCompletionItem])?
    private var pendingChoice: CodeCompletionItem?
    private var applyingCompletion = false

    init(textView: PuzzleTextView) { self.textView = textView }

    func activate(_ document: Document?, projectRoot: URL?) {
        guard Settings.shared.showCompletion, let document,
              document.url.isFileURL, !document.isReadOnly,
              let route = LanguageServerRegistry.route(for: document) else {
            self.document = nil
            self.route = nil
            root = nil
            releaseServer()
            return
        }
        dismiss()
        let previous = self.document
        let root = (projectRoot ?? document.url.deletingLastPathComponent()).resolvingSymlinksInPath()
        self.document = document
        self.route = route
        self.root = root
        let needsNewClient = client?.root != root
            || client?.spec.id != route.spec.id
            || (route.spec.hasLanguageSpecificInit && client?.initialLanguageId != route.languageId)
        if needsNewClient {
            client = nil
        } else if previous !== document {
            client?.closeDocument()
        }
    }

    func releaseServer() {
        dismiss()
        client = nil
        list = nil
    }

    func textDidChange(_ document: Document) {
        let visibleWord = list?.isVisible == true ? context?.replacement.location : nil
        guard !applyingCompletion, self.document === document, Settings.shared.showCompletion,
              let route,
              document.storage.length <= SyntaxHighlighter.maximumBytes,
              !document.undoManager.isUndoing, !document.undoManager.isRedoing,
              let textView, let window = textView.window, window.firstResponder === textView,
              let context = Self.context(for: document, in: textView, triggers: route.spec.triggers,
                                         continuingAt: visibleWord) else {
            dismiss()
            return
        }
        let continuesWord = visibleWord == context.replacement.location
        cancelRequest()
        pendingChoice = nil
        if continuesWord, let reply {
            let matches = reply.items.filter {
                context.prefix.isEmpty || $0.filterText.range(of: context.prefix,
                    options: [.anchored, .caseInsensitive]) != nil
            }
            if !matches.isEmpty, let (anchor, parent) = placement(for: context) {
                list?.show(matches, at: anchor, in: parent)
            } else {
                list?.hide()
            }
        } else {
            reply = nil
            list?.hide()
        }
        self.context = context
        let work = DispatchWorkItem { [weak self] in self?.request(context) }
        debounce = work
        let delay = continuesWord ? 65 : 110
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }

    @discardableResult
    func trigger() -> Bool {
        guard Settings.shared.showCompletion, let document, let route, let textView,
              let next = Self.context(for: document, in: textView, triggers: route.spec.triggers,
                                      continuingAt: nil, manual: true) else { return false }
        dismiss()
        context = next
        request(next)
        return true
    }

    func selectionDidChange() {
        // TextKit can report the new caret before its text-change notification.
        // Let the text-change path advance the session to that revision.
        guard let context, document?.textRevision == context.revision, !isCurrent(context) else { return }
        dismiss()
    }

    func viewDidScroll() {
        guard list?.isVisible == true else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let context = self.context, self.isCurrent(context),
                  let list = self.list, list.isVisible else { return }
            guard let (anchor, window) = self.placement(for: context) else {
                self.dismiss()
                return
            }
            list.reposition(at: anchor, in: window)
        }
    }

    private func cancelRequest() {
        debounce?.cancel()
        debounce = nil
        if context != nil { client?.cancel() }
    }

    func dismiss() {
        cancelRequest()
        context = nil
        reply = nil
        pendingChoice = nil
        list?.hide()
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard let context,
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty else {
            return false
        }
        guard isCurrent(context) else {
            dismiss()
            return false
        }
        if event.keyCode == 53 {
            dismiss()
            return true
        }
        guard let list, list.isVisible else { return false }
        switch event.keyCode {
        case 125, 126:
            pendingChoice = nil
            list.moveSelection(by: event.keyCode == 125 ? 1 : -1)
        case 36, 48, 76:
            guard let item = list.selectedItem else { return false }
            return accept(item)
        default: return false
        }
        return true
    }

    private static func context(for document: Document, in textView: PuzzleTextView,
                                triggers: [LSPTrigger],
                                continuingAt wordStart: Int?, manual: Bool = false) -> Context? {
        let selection = textView.selectedRange()
        let caret = selection.location
        guard textView.isEditable, !textView.hasMarkedText(), selection.length == 0,
              textView.editorSelections.count == 1, (manual || caret > 0), caret <= document.storage.length else {
            return nil
        }
        let source = document.storage.mutableString
        let line = source.lineRange(for: selection)
        let beforeCaret = NSRange(location: line.location, length: caret - line.location)
        let previous = source.rangeOfCharacter(from: identifierSeparators, options: .backwards,
                                               range: beforeCaret)
        let start = previous.location == NSNotFound ? line.location : NSMaxRange(previous)
        let prefix = source.substring(with: NSRange(location: start, length: caret - start))
        guard prefix.first?.isNumber != true else { return nil }

        // Member/path access can be completed as soon as a registered trigger sequence is typed.
        let matchedTrigger = triggers.first { trigger in
            let len = (trigger.sequence as NSString).length
            guard start - line.location >= len else { return false }
            return source.substring(with: NSRange(location: start - len, length: len)) == trigger.sequence
        }
        let continuesWord = start == wordStart && !prefix.isEmpty
        guard manual || prefix.count >= 2 || continuesWord || matchedTrigger != nil else { return nil }
        let trigger = prefix.isEmpty ? matchedTrigger?.character : nil

        let afterCaret = NSRange(location: caret, length: NSMaxRange(line) - caret)
        let next = source.rangeOfCharacter(from: identifierSeparators, range: afterCaret)
        let end = next.location == NSNotFound ? NSMaxRange(line) : next.location
        return Context(revision: document.textRevision, caret: caret, prefix: prefix,
                       replacement: NSRange(location: start, length: end - start),
                       position: CodeCompletionPosition(offset: caret, in: document.lineIndex),
                       trigger: trigger)
    }

    private func isCurrent(_ context: Context) -> Bool {
        guard self.context?.id == context.id, document?.textRevision == context.revision,
              let textView, !textView.hasMarkedText(), textView.isEditable,
              textView.window?.firstResponder === textView else { return false }
        return textView.selectedRange() == NSRange(location: context.caret, length: 0)
            && textView.editorSelections.count == 1
    }

    private func request(_ context: Context) {
        guard self.context?.id == context.id else { return }
        debounce = nil
        guard isCurrent(context), let document, let route, let root else {
            dismiss()
            return
        }
        let text = document.storage.string
        guard text.utf8.count <= SyntaxHighlighter.maximumBytes else {
            dismiss()
            return
        }
        let needsNewClient = client == nil
            || client?.spec.id != route.spec.id
            || (route.spec.hasLanguageSpecificInit && client?.initialLanguageId != route.languageId)
        if needsNewClient {
            client = LSPCompletionClient(spec: route.spec, root: root, initialLanguageId: route.languageId)
        }
        let snapshot = LSPCompletionClient.Snapshot(
            url: document.url, languageId: route.languageId,
            revision: context.revision, text: text)
        client?.complete(snapshot, at: context.position, prefix: context.prefix,
                         trigger: context.trigger) { [weak self] items in
            self?.show(items, for: context)
        }
    }

    private func show(_ items: [CodeCompletionItem], for context: Context) {
        guard isCurrent(context) else { return }
        guard !items.isEmpty, let (anchor, window) = placement(for: context) else {
            dismiss()
            return
        }
        reply = (context.id, items)
        if let choice = pendingChoice {
            pendingChoice = nil
            if let updated = items.first(where: { $0.representsSameCompletion(as: choice) }) {
                _ = accept(updated)
                return
            }
        }
        let list = self.list ?? CodeCompletionList()
        self.list = list
        list.onAccept = { [weak self] item in _ = self?.accept(item) }
        list.show(items, at: anchor, in: window)
    }

    private func placement(for context: Context) -> (NSRect, NSWindow)? {
        guard let textView, let window = textView.window, window.isKeyWindow else { return nil }
        var anchor = textView.firstRect(forCharacterRange: NSRange(
            location: context.replacement.location, length: 0), actualRange: nil)
        let visible = window.convertToScreen(textView.convert(textView.visibleRect, to: nil))
            .insetBy(dx: -1, dy: -1)
        if !visible.contains(NSPoint(x: anchor.minX, y: anchor.midY)) {
            // Horizontal scrolling can hide the start of a word while the
            // caret is still visible. Keep the popup along that visible edge.
            let caret = textView.firstRect(forCharacterRange: NSRange(location: context.caret, length: 0),
                                           actualRange: nil)
            guard visible.contains(NSPoint(x: caret.minX, y: caret.midY)) else { return nil }
            anchor = caret
            anchor.origin.x = visible.minX + 1
        }
        return (anchor, window)
    }

    private func accept(_ item: CodeCompletionItem) -> Bool {
        guard let context, isCurrent(context), let document, let textView else {
            dismiss()
            return false
        }
        guard reply?.contextID == context.id else {
            // A selection made while the list refreshes uses the new response's
            // ranges, including any accompanying #include edit.
            pendingChoice = item
            if let debounce {
                debounce.cancel()
                request(context)
            }
            return true
        }
        let source = document.storage.string as NSString
        let index = document.lineIndex
        let replacement: NSRange
        if let edit = item.edit {
            guard edit.start.line == edit.end.line, let range = edit.range(in: index, text: source),
                  range.location <= context.caret, context.caret <= NSMaxRange(range) else {
                dismiss()
                return false
            }
            replacement = range
        } else {
            replacement = context.replacement
        }

        // Resolve every edit against the same snapshot before touching the
        // buffer. A clangd completion can also ask to insert an #include.
        var edits: [(range: NSRange, text: String)] = []
        var offsetBeforeReplacement = 0
        for edit in item.additionalEdits {
            guard let range = edit.range(in: index, text: source) else {
                dismiss()
                return false
            }
            edits.append((range, edit.text))
            if range.location < replacement.location {
                offsetBeforeReplacement += edit.text.utf16.count - range.length
            }
        }
        let end = NSMaxRange(replacement)
        var insertion = item.insertText
        var caretDelta = insertion.utf16.count
        var markAutomaticParenCloser = false
        if item.isCallable {
            let hasExistingOpenParen = end < source.length
                && source.character(at: end) == 0x28
                && !edits.contains(where: { $0.range.location == end })
            if hasExistingOpenParen {
                if insertion.hasSuffix("()") {
                    insertion.removeLast(2)
                } else if insertion.hasSuffix("(") {
                    insertion.removeLast(1)
                }
                caretDelta = insertion.utf16.count + 1
            } else if insertion.hasSuffix("()") {
                caretDelta = insertion.utf16.count - 1
                markAutomaticParenCloser = true
            } else if insertion.hasSuffix("(") {
                insertion += ")"
                caretDelta = insertion.utf16.count - 1
                markAutomaticParenCloser = true
            } else {
                insertion += "()"
                caretDelta = insertion.utf16.count - 1
                markAutomaticParenCloser = true
            }
        }
        edits.append((replacement, insertion))
        let caret = replacement.location + offsetBeforeReplacement + caretDelta
        edits.sort { $0.range.location < $1.range.location }
        for (left, right) in zip(edits, edits.dropFirst()) {
            guard left.range.location < right.range.location,
                  NSMaxRange(left.range) <= right.range.location else {
                dismiss()
                return false
            }
        }

        dismiss()
        applyingCompletion = true
        textView.breakUndoCoalescing()
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        defer {
            textView.breakUndoCoalescing()
            undo?.endUndoGrouping()
            applyingCompletion = false
        }
        for edit in edits.reversed() {
            textView.insertText(edit.text, replacementRange: edit.range)
        }
        if markAutomaticParenCloser {
            textView.markAutomaticCloser(")", at: caret)
        }
        textView.setSelectedRange(NSRange(location: caret, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        return true
    }
}

/// A child panel that leaves the caret and the input method in the editor.
private final class CodeCompletionList: NSPanel, NSTableViewDataSource, NSTableViewDelegate {
    private let surface = NSView()
    private let scroll = NSScrollView()
    private let table = CompletionTable()
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Completion"))
    private var items: [CodeCompletionItem] = []
    private var preferredWidth: CGFloat = 180
    var onAccept: ((CodeCompletionItem) -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        contentView = surface
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 8
        surface.layer?.borderWidth = 1
        surface.layer?.masksToBounds = true
        surface.addSubview(scroll)
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.documentView = table

        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(click)
        table.setAccessibilityLabel("Code completions")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var selectedItem: CodeCompletionItem? {
        items.indices.contains(table.selectedRow) ? items[table.selectedRow] : nil
    }

    func show(_ items: [CodeCompletionItem], at anchor: NSRect, in parent: NSWindow) {
        let opening = !isVisible || self.parent !== parent
        if opening {
            let font = Theme.editorFont()
            table.rowHeight = max(24, ceil(font.ascender - font.descender) + 8)
            let longest = items.prefix(40).map { Self.title(for: $0).size().width }.max() ?? 0
            preferredWidth = min(max(180, ceil(longest) + 24), 540)
            surface.layer?.backgroundColor = Theme.raisedSurface.cgColor
            surface.layer?.borderColor = Theme.raisedEdge.cgColor
        }
        updateItems(items, at: anchor, in: parent)
        guard opening else { return }
        if self.parent !== parent {
            self.parent?.removeChildWindow(self)
            parent.addChildWindow(self, ordered: .above)
        }
        orderFront(nil)
    }

    private func updateItems(_ items: [CodeCompletionItem], at anchor: NSRect, in parent: NSWindow) {
        let changed = self.items != items
        let priorSelection = selectedItem
        self.items = items
        reposition(at: anchor, in: parent)
        guard changed else { return }
        table.reloadData()
        guard !items.isEmpty else { return }
        let row = priorSelection.flatMap { selected in
            items.firstIndex { $0.representsSameCompletion(as: selected) }
        } ?? 0
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func reposition(at anchor: NSRect, in parent: NSWindow) {
        let visible = parent.screen?.visibleFrame
        let width = min(preferredWidth, (visible?.width ?? 548) - 8)
        let rows = min(items.count, 8,
                       max(1, Int(((visible?.height ?? 640) - 24) / table.rowHeight)))
        let size = NSSize(width: width, height: table.rowHeight * CGFloat(rows) + 8)
        let target = MarkdownLinkCard.frame(size: size, below: anchor, within: visible)
        if frame != target { setFrame(target, display: false) }
        let viewport = surface.bounds.insetBy(dx: 4, dy: 4)
        if scroll.frame != viewport { scroll.frame = viewport }
        scroll.hasVerticalScroller = items.count > rows
        let contentWidth = scroll.contentSize.width
        if table.frame.width != contentWidth { table.frame.size.width = contentWidth }
        if column.width != contentWidth { column.width = contentWidth }
    }

    func hide() {
        guard isVisible || parent != nil else { return }
        parent?.removeChildWindow(self)
        orderOut(nil)
        items.removeAll()
        table.reloadData()
    }

    func moveSelection(by delta: Int) {
        let row = min(max(0, table.selectedRow + delta), items.count - 1)
        guard items.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func click() {
        guard items.indices.contains(table.clickedRow) else { return }
        onAccept?(items[table.clickedRow])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        CompletionSelectionRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("CompletionCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
            ?? makeCell(identifier)
        let title = Self.title(for: items[row])
        cell.textField?.attributedStringValue = title
        cell.toolTip = title.size().width > column.width - 16 ? title.string : nil
        return cell
    }

    private func makeCell(_ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.textField = label
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private static func title(for item: CodeCompletionItem) -> NSAttributedString {
        let color: NSColor
        switch item.kind {
        case 2, 3, 4: color = Theme.syntaxFunction
        case 7, 8, 13, 22, 25: color = Theme.syntaxType
        case 14: color = Theme.syntaxKeyword
        case 20, 21: color = Theme.syntaxConstant
        case 5, 10: color = Theme.syntaxProperty
        default: color = Theme.foreground
        }
        let font = Theme.editorFont()
        let title = NSMutableAttributedString(string: item.label, attributes: [
            .font: font, .foregroundColor: color,
        ])
        let signature = item.label.hasSuffix(item.signature) ? "" : item.signature
        let detail = item.detail.isEmpty ? "" : "   " + item.detail
        title.append(NSAttributedString(string: signature + detail, attributes: [
            .font: font, .foregroundColor: Theme.dimText,
        ]))
        return title
    }
}

private final class CompletionTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class CompletionSelectionRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        Theme.selection.setFill()
        Theme.rowHighlightPath(in: bounds.insetBy(dx: 0, dy: 1)).fill()
    }
}
