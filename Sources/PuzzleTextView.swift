import AppKit

/// View-space geometry for the active bracket pair. Keeping this independent
/// from TextKit makes viewport continuation and same-line behavior directly
/// regression-testable.
///
/// A pair on one row is one box round both ends. A pair over several rows is
/// one line around the ends and down their shared edge or indent guide.
struct BracketScopeGeometry: Equatable {
    /// A pair on one row: the box round both ends.
    let box: NSRect?
    /// A pair over several rows: each end as the line runs round it — its
    /// tint, half the line's width in — and where it runs down between them.
    let openingRing: NSRect?
    let closingRing: NSRect?
    let guideX: CGFloat
    /// The opening end stands in the guide's column, and is rounded along its
    /// bottom first, then up, back along its top and down its left side —
    /// which is the guide. Rounded the other way, as an end further in is,
    /// that side would be run up and then down, and the two would part in a
    /// point. Bracket or component tag, it is where the end stands that says.
    let opensAlongTheBottom: Bool

    /// The line is laid half of this inside the ends' tints, so it borders
    /// them from within.
    static let lineWidth: CGFloat = 1.5
    /// How far the line's corners round off, measured to its middle.
    static let cornerRadius: CGFloat = 4
    /// The ends' tints round their corners out to the line's outer edge, so
    /// where the line runs round one the two curves are one.
    static var tintCornerRadius: CGFloat { cornerRadius + lineWidth / 2 }

    /// The outline is anchored to the text, never to the viewport.
    ///
    /// It used to carry short horizontal caps drawn at the top and bottom edges
    /// of the visible rect, to say the scope continued past them. The text view
    /// scrolls by copying pixels and repainting only what is newly exposed, so
    /// those caps stayed behind at whatever height they were drawn: a single
    /// pair ended up looking like several, with stray ticks across the guide.
    ///
    /// `opening` and `closing` are the two ends as tinted, each the whole
    /// height of its line. `guideX` is where the line runs down between them:
    /// the shared left edge of aligned ends or the shallower indent guide.
    static func make(opening: NSRect, closing: NSRect, guideX: CGFloat,
                     visibleRect: NSRect) -> BracketScopeGeometry {
        let inside = lineWidth / 2
        if abs(opening.midY - closing.midY) < 0.5 {
            return BracketScopeGeometry(
                box: opening.union(closing).insetBy(dx: inside, dy: inside),
                openingRing: nil, closingRing: nil, guideX: guideX, opensAlongTheBottom: false)
        }
        let openingRing = opening.insetBy(dx: inside, dy: inside)
        return BracketScopeGeometry(
            box: nil, openingRing: openingRing,
            closingRing: closing.insetBy(dx: inside, dy: inside), guideX: guideX,
            opensAlongTheBottom: openingRing.minX - guideX <= 0.5)
    }

    /// Which way the line's colour runs, and between where: top to bottom over
    /// several rows, from the opening end to the closing one; left to right
    /// round a pair on one.
    var colourAxis: (vertical: Bool, from: CGFloat, to: CGFloat) {
        let bounds = path.boundingBoxOfPath
        return box == nil ? (true, bounds.minY, bounds.maxY) : (false, bounds.minX, bounds.maxX)
    }

    /// How far along the line's colour a point is: 0 at its start, 1 at its end.
    func colourFraction(at point: NSPoint) -> CGFloat {
        let axis = colourAxis
        guard axis.to > axis.from else { return 0 }
        return min(1, max(0, ((axis.vertical ? point.y : point.x) - axis.from) / (axis.to - axis.from)))
    }

    /// The line as drawn. Every turn is an arc, and where the line meets
    /// itself — setting out from an end it will come back round, or closing
    /// the closing end — it curves off or in the way the other part runs, so
    /// the two part or join as one line.
    var path: CGPath {
        let path = CGMutablePath()
        let radius = Self.cornerRadius
        func round(_ rect: NSRect) -> CGFloat { min(radius, rect.width / 2, rect.height / 2) }
        func arc(_ corner: NSPoint, _ toward: NSPoint, _ r: CGFloat) {
            path.addArc(tangent1End: corner, tangent2End: toward, radius: max(0, r))
        }
        if let box {
            let r = round(box)
            path.addRoundedRect(in: box, cornerWidth: r, cornerHeight: r)
            return path
        }
        guard let o = openingRing, let c = closingRing else { return path }
        let g = guideX
        let ro = round(o), rc = round(c)
        let (bottomLeft, bottomRight) = (NSPoint(x: o.minX, y: o.maxY), NSPoint(x: o.maxX, y: o.maxY))
        let (topLeft, topRight) = (NSPoint(x: o.minX, y: o.minY), NSPoint(x: o.maxX, y: o.minY))
        let onGuide = NSPoint(x: g, y: o.maxY), downGuide = NSPoint(x: g, y: c.maxY)
        if opensAlongTheBottom {
            // Set out from the left side, curving off it the way the line
            // will run down it at the last: along the bottom, up, back
            // along the top and down the left side...
            path.move(to: NSPoint(x: o.minX, y: o.maxY - ro))
            arc(bottomLeft, bottomRight, ro)
            arc(bottomRight, topRight, ro)
            arc(topRight, topLeft, ro)
            arc(topLeft, bottomLeft, ro)
            // ...which is the guide: the line runs straight on down it.
        } else {
            // Set out along the bottom, heading the way the line will pass
            // there at the last: up the left side, along the top, down the
            // right side, and back along the bottom on to the guide.
            path.move(to: NSPoint(x: o.minX + ro, y: o.maxY))
            arc(bottomLeft, topLeft, ro)
            arc(topLeft, topRight, ro)
            arc(topRight, bottomRight, ro)
            arc(bottomRight, onGuide, ro)
            arc(onGuide, downGuide, min(radius, o.maxX - ro - g))
        }
        // Down the guide and round the closing end: along its bottom, up its
        // right side and back along its top.
        let (closingLeft, closingRight) = (NSPoint(x: c.minX, y: c.maxY), NSPoint(x: c.maxX, y: c.maxY))
        let (closingTopLeft, closingTopRight) = (NSPoint(x: c.minX, y: c.minY), NSPoint(x: c.maxX, y: c.minY))
        arc(downGuide, closingRight, min(radius, c.maxX - rc - g))
        arc(closingRight, closingTopRight, rc)
        arc(closingTopRight, closingTopLeft, rc)
        // In the guide's column its left side is the guide: the line curves
        // down into it, running on the way it already does. Further in, it
        // closes its own left side and curves into its own bottom.
        arc(closingTopLeft, closingLeft, rc)
        if c.minX - g > 0.5 {
            arc(closingLeft, closingRight, rc)
        }
        return path
    }
}

/// NSTextView that paints the current-line band and keeps the caret the same
/// height as the text rather than the whole tall line box.
final class PuzzleTextView: NSTextView, PointerHoverRefreshing {
    /// Programmatic selection changes (opening/switching tabs) must not look
    /// like a user-selected line. The pane uses this callback to activate line
    /// UI only for real pointer/keyboard interaction.
    var onExplicitCaretInteraction: (() -> Void)?
    var onMarkedTextEnded: (() -> Void)?
    var onFoldingChanged: (() -> Void)?
    /// Return true to consume a Command-click and resolve its file/symbol.
    var onCommandClick: ((Int) -> Bool)?
    /// `nil` means Command was released or the pointer left the text.
    var onCommandHover: ((Int?) -> Void)?
    private var commandHoverTrackingArea: NSTrackingArea?
    private var commandModifierMonitor: Any?
    private(set) var commandHoverRange: NSRange? {
        didSet { if commandHoverRange != oldValue { needsDisplay = true } }
    }

    /// Find-bar matches, drawn here (rather than as temporary attributes) so the
    /// bands are glyph-height instead of the full configured code row, and so they paint
    /// *above* the current-line band instead of being hidden by it.
    var searchMatches: [NSRange] = [] { didSet { needsDisplay = true } }
    var currentMatchIndex: Int? { didSet { needsDisplay = true } }
    var searchResultLineLocation: Int? {
        didSet {
            guard searchResultLineLocation != oldValue else { return }
            // A find result has its own row while the caret stays in place.
            // It must not inherit a flight toward the caret's previous row.
            endLineFlight()
            restingBand = nil
            needsDisplay = true
            // The badge still belongs to the caret's row.
            enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
    }

    /// The lines of the Git change whose diff panel is open, lit in the
    /// change's colour so the code the panel speaks of stands out beside it.
    /// Nil with no panel open, and for a deletion, which has no lines left.
    struct GitChangeHighlight: Equatable {
        let lines: NSRange
        let colour: NSColor
    }
    var gitChangeHighlight: GitChangeHighlight? {
        didSet { if gitChangeHighlight != oldValue { needsDisplay = true } }
    }
    static let gitChangeBandAlpha: CGFloat = 0.13
    static let gitChangeBarAlpha: CGFloat = 0.85
    static let gitChangeBarWidth: CGFloat = 2.5

    private(set) var bracketMatchRanges: [NSRange] = []
    /// The bracket pair beside a caret as the syntax tree has it, when there
    /// is a tree for the text as it stands; nil sends the text to be scanned.
    var bracketPairFinder: ((Int) -> [NSRange]?)?
    var enclosingBracketFinder: ((Int) -> BracketPair?)?
    var tagMatchesAreCurrent: (() -> Bool)?
    var scopeReplacementEdits: ((NSTextStorage) -> [Document.Edit]?)?
    private var jsxTagMatches: [JSXTagMatch] = []
    private var tagIndex = EnclosingRangeIndex<JSXTagMatch>([])
    private(set) var activeJSXTagMatch: JSXTagMatch?
    private var scopeAwaitingParse: ObjectIdentifier?

    func updateJSXTagMatches(_ matches: [JSXTagMatch]) {
        guard matches != jsxTagMatches else { return }
        jsxTagMatches = matches
        tagIndex = EnclosingRangeIndex(matches.map { ($0.extent, $0) })
        refreshBracketMatches()
    }

    func refreshBracketMatches() {
        let refreshed: [NSRange]
        let refreshedTag: JSXTagMatch?
        if editorSelections.count == 1, selectedRange().length == 0 {
            let caret = selectedRange().location
            if let pending = scopeAwaitingParse, pending == textStorage.map(ObjectIdentifier.init) {
                // The parser is debounced. Keep the surviving endpoints only
                // while the caret is still in the scope they describe.
                let start = bracketMatchRanges.first?.location ?? activeJSXTagMatch?.extent.lowerBound
                let end = bracketMatchRanges.last.map(NSMaxRange) ?? activeJSXTagMatch?.extent.upperBound
                if let start, let end, (start...end).contains(caret) { return }
                refreshed = []
                refreshedTag = nil
            } else {
                let adjacent = bracketPairFinder?(caret)
                    ?? BracketMatcher.ranges(in: string as NSString, caret: caret)
                if !adjacent.isEmpty {
                    refreshed = adjacent
                    refreshedTag = nil
                } else {
                    let bracket = enclosingBracketFinder?(caret)
                    let tag = jsxTagMatch(at: caret)
                    if let bracket, tag.map({ bracket.extent.count <= $0.extent.count }) ?? true {
                        refreshed = bracket.ranges
                        refreshedTag = nil
                    } else {
                        refreshed = []
                        refreshedTag = tag
                    }
                }
            }
        } else {
            refreshed = []
            refreshedTag = nil
        }
        guard refreshed != bracketMatchRanges
                || refreshedTag != activeJSXTagMatch
                || scopeLineStorage != textStorage.map(ObjectIdentifier.init) else { return }
        bracketMatchRanges = refreshed
        activeJSXTagMatch = refreshedTag
        needsDisplay = true
        syncScopeLine()
    }

    func scopeSyntaxDidChange() {
        scopeAwaitingParse = nil
        refreshBracketMatches()
    }

    func scopeStorageDidChange() {
        clearAdditionalSelections()
        scopeAwaitingParse = nil
        bracketMatchRanges = []
        activeJSXTagMatch = nil
        needsDisplay = true
        syncScopeLine()
    }

    /// Keep the displayed pair in the new coordinates before TextKit
    /// relayouts. Replacing an endpoint invalidates that pair.
    func scopeTextReplaced(in storage: NSTextStorage, range old: NSRange, delta: Int) {
        let id = ObjectIdentifier(storage)
        guard scopeLineStorage == id, let identity = scopeLineIdentity else { return }
        let exactEdits = scopeReplacementEdits?(storage)
        func moved(_ range: NSRange) -> NSRange? {
            guard let exactEdits else {
                return FoldingLayoutManager.moved(range, replacing: old, delta: delta)
            }
            var shift = 0
            for edit in exactEdits {
                if edit.range.location >= NSMaxRange(range) { break }
                if NSMaxRange(edit.range) > range.location { return nil }
                shift += edit.text.utf16.count - edit.range.length
            }
            return NSRange(location: range.location + shift, length: range.length)
        }

        let brackets = identity.brackets.compactMap(moved)
        let tag = identity.tag.flatMap { $0.movingRanges(moved) }
        bracketMatchRanges = brackets.count == 2 ? brackets : []
        activeJSXTagMatch = tag
        if bracketMatchRanges.isEmpty && tag == nil {
            scopeLineIdentity = nil
        } else {
            scopeLineIdentity = ScopeLineIdentity(storage: id, brackets: bracketMatchRanges, tag: tag)
            scopeLineTextLength = storage.length
        }
        scopeAwaitingParse = id
        needsDisplay = true
        scheduleScopeLineSync()
    }

    private func jsxTagMatch(at caret: Int) -> JSXTagMatch? {
        guard tagMatchesAreCurrent?() != false else { return nil }
        let containing = tagIndex.innermost(at: caret)
        if let previous = tagIndex.innermost(at: caret - 1), previous.extent.upperBound == caret,
           containing.map({ previous.extent.count < $0.extent.count }) ?? true {
            return previous
        }
        return containing
    }

    /// Bound AppKit's responsive-scrolling overdraw.
    ///
    /// By default the scroll view pre-renders a generous area around the viewport
    /// so flicks look smooth; measured, that cost ~21 MB of CoreAnimation backing
    /// store the moment the first document appeared. One screen of margin keeps
    /// scrolling smooth while capping the backing store.
    override func prepareContent(in rect: NSRect) {
        let visible = visibleRect
        guard !visible.isEmpty else { super.prepareContent(in: rect); return }
        super.prepareContent(in: visible.insetBy(dx: 0, dy: -visible.height))
    }

    /// Full-width tints for changed lines in a git diff.
    ///
    /// These are drawn rather than applied as `.backgroundColor` attributes:
    /// an attribute only paints behind the glyphs, so a line whose range happens
    /// to include the trailing newline stretched to full width while the final
    /// line of the buffer did not — the bands looked ragged.
    var diffBands: [(range: NSRange, color: NSColor)] = [] {
        didSet { needsDisplay = true }
    }

    /// File line number for each line of a diff buffer, `nil` for the headers
    /// that belong to no line. Empty for ordinary files, which are simply
    /// numbered from 1.
    var diffLineNumbers: [Int?] = [] {
        didSet { enclosingScrollView?.verticalRulerView?.needsDisplay = true }
    }

    private(set) var codeBlocks: [CodeBlock] = []

    private var foldingManager: FoldingLayoutManager? {
        layoutManager as? FoldingLayoutManager
    }

    func updateCodeBlocks(_ blocks: [CodeBlock], resetFolds: Bool) {
        codeBlocks = blocks
        foldingManager?.updateBlocks(blocks, resetFolds: resetFolds)
        refreshFoldingDisplay()
    }

    func isFolded(_ block: CodeBlock) -> Bool {
        foldingManager?.isFolded(block) ?? false
    }

    func toggleFold(_ block: CodeBlock) {
        guard codeBlocks.contains(block) else { return }
        if !isFolded(block) {
            // Never leave the insertion point inside glyphs that are about to
            // disappear. The source remains unchanged.
            setSelectedRange(NSRange(location: block.openerLocation, length: 0))
        }
        foldingManager?.toggle(block)
        refreshFoldingDisplay()
    }

    /// Open every fold hiding one of `ranges`, and say whether anything moved.
    ///
    /// A search result inside a fold has no geometry to mark — its glyphs are
    /// null — and a result nobody can see is not a result. Finding one opens
    /// the block it is in, which is what the user would have done by hand.
    @discardableResult
    func revealFolds(covering ranges: [NSRange]) -> Bool {
        guard let foldingManager, !ranges.isEmpty else { return false }
        var opened = false
        for block in codeBlocks where foldingManager.isFolded(block) {
            guard ranges.contains(where: {
                $0.length == 0 ? NSLocationInRange($0.location, block.hiddenRange)
                    : NSIntersectionRange($0, block.hiddenRange).length > 0
            }) else { continue }
            foldingManager.toggle(block)
            opened = true
        }
        if opened { refreshFoldingDisplay() }
        return opened
    }

    func unfoldAllCodeBlocks() {
        foldingManager?.unfoldAll()
        refreshFoldingDisplay()
    }

    @objc func foldAllCodeBlocks(_ sender: Any?) { foldCodeBlocks(atLevel: nil) }

    @objc func unfoldAllCodeBlocks(_ sender: Any?) { unfoldAllCodeBlocks() }

    @objc func foldCodeBlocksAtLevel(_ sender: NSMenuItem) { foldCodeBlocks(atLevel: sender.tag) }

    func foldCodeBlocks(atLevel level: Int?) {
        guard diffLineNumbers.isEmpty, let foldingManager else { return }
        let targets = codeBlocks.filter { level == nil || $0.depth + 1 == level }
        guard !targets.isEmpty else { return }
        func overlaps(_ selection: NSRange, _ hidden: NSRange) -> Bool {
            selection.length == 0
                ? NSLocationInRange(selection.location, hidden)
                : NSIntersectionRange(selection, hidden).length > 0
        }
        let currentSelections = editorSelections
        let relocated = currentSelections.map { selection -> NSRange in
            guard let covering = targets.first(where: { overlaps(selection, $0.hiddenRange) }) else {
                return selection
            }
            return NSRange(location: covering.openerLocation, length: 0)
        }
        if relocated != currentSelections {
            setEditorSelections(relocated)
        }
        foldingManager.restoreFoldedBlockIdentities(Set(targets.map(\.identity)))
        refreshFoldingDisplay()
    }

    private func refreshFoldingDisplay() {
        needsDisplay = true
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
        onFoldingChanged?()
    }

    struct FoldRangeLabel {
        private static let normalFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        static let gap: CGFloat = 7
        let title: String
        let font: NSFont
        let textSize: NSSize
        var width: CGFloat { ceil(textSize.width) + 12 }
        var reservedWidth: CGFloat { Self.gap + width }

        init(title: String) {
            self.title = title
            let size = min(11, Settings.shared.codeLineHeight - 2)
            font = size == 11 ? Self.normalFont : NSFont.systemFont(ofSize: size, weight: .medium)
            textSize = (title as NSString).size(withAttributes: [.font: font])
        }
    }

    var showsFoldRangeMarkers: Bool { diffLineNumbers.isEmpty }

    func foldRangeLabel(for hidden: NSRange) -> FoldRangeLabel {
        let index = lineIndexProvider?() ?? LineIndex(string)
        let first = index.line(at: hidden.location)
        let last = index.line(at: NSMaxRange(hidden) - 1)
        return FoldRangeLabel(title: first == last ? "\(first)" : "\(first)～\(last)")
    }

    struct FoldRangeMarker {
        let hidden: NSRange
        let label: FoldRangeLabel
        let bounds: NSRect
    }

    func foldRangeMarkers(in rect: NSRect) -> [FoldRangeMarker] {
        guard showsFoldRangeMarkers, let foldingManager, let container = textContainer,
              !foldingManager.foldedBlockIdentities.isEmpty else { return [] }
        let origin = textContainerOrigin
        let rows = NSRect(x: bounds.minX, y: rect.minY, width: bounds.width, height: rect.height)
        let glyphs = foldingManager.glyphRange(
            forBoundingRect: rows.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        guard glyphs.length > 0 else { return [] }
        var markers: [FoldRangeMarker] = []
        foldingManager.enumerateLineFragments(forGlyphRange: glyphs) { row, used, _, glyphs, _ in
            guard let hidden = foldingManager.foldFollowing(glyphs: glyphs) else { return }
            let label = self.foldRangeLabel(for: hidden)
            let height = min(16, row.height)
            let box = NSRect(x: origin.x + used.maxX - label.width,
                             y: (origin.y + row.midY - height / 2).rounded(.down),
                             width: label.width, height: height)
            if box.intersects(rect) {
                markers.append(FoldRangeMarker(hidden: hidden, label: label, bounds: box))
            }
        }
        return markers
    }

    private func foldRangeMarker(at point: NSPoint) -> FoldRangeMarker? {
        guard visibleRect.contains(point) else { return nil }
        let probe = NSRect(x: point.x, y: point.y, width: 1, height: 1)
        return foldRangeMarkers(in: probe).first { $0.bounds.contains(point) }
    }

    private func drawFoldRangeMarkers(in rect: NSRect) {
        let markers = foldRangeMarkers(in: rect)
        guard !markers.isEmpty else { return }
        let fill = Theme.foldRangeBadgeFill
        let ink = Theme.foldRangeBadgeInk
        for marker in markers {
            let box = marker.bounds
            // Drawing the previous title leaves its ink as the current fill.
            fill.setFill()
            Theme.rowHighlightPath(in: box).fill()
            let size = marker.label.textSize
            (marker.label.title as NSString).draw(
                at: NSPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2),
                withAttributes: [.font: marker.label.font, .foregroundColor: ink])
        }
    }

    /// A blame annotation, and the line it was read for, by where that line
    /// starts.
    struct InlineBlame: Equatable {
        var text: String
        var lineStart: Int
    }

    /// Blame annotation for one line, drawn past the end of its text while the
    /// caret is on it — and only then.
    ///
    /// A click moves the caret and draws at once; the selection change reaches
    /// whoever reads blame only when the mouse is let go. Drawn for "the
    /// caret's line", the previous line's author showed against the line just
    /// clicked, went away when the change arrived, and came back when the new
    /// line's had been read: one annotation shown twice.
    ///
    /// Deliberately drawn rather than inserted into the text storage: the
    /// storage is the document, shared across split panes, and putting
    /// decoration in it would dirty the buffer and land in saved files.
    var inlineBlame: InlineBlame? {
        didSet { if inlineBlame != oldValue { needsDisplay = true } }
    }

    /// Where the line that blame is drawn on for `caret` starts. At the end of
    /// a file that ends in a newline, that is the last line with text.
    func inlineBlameLineStart(at caret: Int) -> Int {
        let ns = string as NSString
        return ns.lineRange(for: NSRange(location: min(caret, max(ns.length - 1, 0)),
                                         length: 0)).location
    }

    /// Where the last draw put the annotation; nil when it drew none.
    private(set) var drawnInlineBlameRectForTesting: NSRect?

    private func drawInlineBlame() {
        drawnInlineBlameRectForTesting = nil
        guard let inlineBlame, !inlineBlame.text.isEmpty,
              let layoutManager, textContainer != nil else { return }
        let blame = inlineBlame.text
        let ns = string as NSString

        let caret = selectedRange().location
        guard caret <= ns.length else { return }
        let lineRange = ns.lineRange(for: NSRange(location: min(caret, max(ns.length - 1, 0)),
                                                  length: 0))
        // Read for another line: the caret has moved and the new line's has
        // not been asked for yet.
        guard lineRange.location == inlineBlame.lineStart else { return }
        // End of the line's text, excluding the newline itself.
        var end = NSMaxRange(lineRange)
        while end > lineRange.location {
            let c = ns.character(at: end - 1)
            if c == 0x0A || c == 0x0D { end -= 1 } else { break }
        }

        let inset = textContainerInset
        let tailGlyph = layoutManager.glyphIndexForCharacter(at: max(end - 1, lineRange.location))
        var frag = layoutManager.lineFragmentRect(forGlyphAt: tailGlyph, effectiveRange: nil)
        var x: CGFloat
        if end > lineRange.location {
            let used = layoutManager.lineFragmentUsedRect(forGlyphAt: tailGlyph,
                                                          effectiveRange: nil)
            x = used.maxX
        } else {
            // Empty line: start at the left margin.
            frag = layoutManager.lineFragmentRect(
                forGlyphAt: layoutManager.glyphIndexForCharacter(at: lineRange.location),
                effectiveRange: nil)
            x = frag.minX
        }

        let font = Theme.editorFont()
        let paragraph = NSMutableParagraphStyle()
        // Truncate rather than wrap or spill: this is drawn decoration, so a
        // second line would land on top of the next line of code.
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont(descriptor: font.fontDescriptor, size: font.pointSize - 1) ?? font,
            .foregroundColor: Theme.dimText.withAlphaComponent(0.75),
            .paragraphStyle: paragraph,
        ]
        let text = "    " + blame as NSString
        let size = text.size(withAttributes: attributes)

        // `code_line_height` owns the full row. Centre the annotation in the
        // same line fragment as the code, line number, active band and caret.
        let y = frag.midY - size.height / 2
        let originX = x + inset.width

        // Whatever room is left after the code, and no less.
        //
        // The annotation must never be moved left to make it fit: doing that
        // draws it straight over the code it is annotating. On a long line the
        // right answer is to truncate it, and if there isn't even room for that,
        // to draw nothing at all.
        let available = bounds.width - originX - inset.width
        let minimumUseful: CGFloat = 60
        guard available >= minimumUseful else { return }

        let width = min(size.width, available)
        let drawn = NSRect(x: originX, y: y + inset.height, width: width, height: size.height)
        text.draw(in: drawn, withAttributes: attributes)
        drawnInlineBlameRectForTesting = drawn
    }

    // Blame sits on top of the glyphs, so it goes here rather than in
    // drawBackground alongside the bands.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // Over the active line's band and any selection, which both paint the
        // leading whitespace: under them, the marks vanished on the very line
        // being read. They sit only in that whitespace, so no glyph is covered.
        drawIndentMarkers(in: dirtyRect)
        // After the glyphs, not before: AppKit paints the selection background
        // over anything the view drew in `drawBackground`, which would swallow
        // the rule under whichever match the caret was left on.
        drawSearchUnderlines()
        drawCommandHoverUnderline()
        // Whatever made this draw may have moved the active pair — an edit, a
        // fold, a new font, a new theme — so the line follows it.
        scheduleScopeLineSync()
        drawInlineBlame()
        drawFoldRangeMarkers(in: dirtyRect)
        drawAdditionalCarets(in: dirtyRect)
    }

    func setCommandHoverRange(_ range: NSRange?) {
        commandHoverRange = range
    }

    private func drawCommandHoverUnderline() {
        guard let range = commandHoverRange,
              range.length > 0,
              NSMaxRange(range) <= (string as NSString).length,
              let layoutManager, let container = textContainer else { return }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range,
                                                   actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return }
        let inset = textContainerInset
        let notSelected = NSRange(location: NSNotFound, length: 0)
        Theme.purple.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        layoutManager.enumerateEnclosingRects(
            forGlyphRange: glyphRange,
            withinSelectedGlyphRange: notSelected,
            in: container
        ) { rect, _ in
            let y = floor(rect.maxY + inset.height - 0.5)
            path.move(to: NSPoint(x: rect.minX + inset.width, y: y))
            path.line(to: NSPoint(x: rect.maxX + inset.width, y: y))
        }
        path.stroke()
    }

    /// Columns of indentation on the line holding `location`, counted as the
    /// indent guides count them: a tab reaches the next stop.
    private func leadingColumns(ofLineAt location: Int) -> Int {
        let source = string as NSString
        let line = source.lineRange(for: NSRange(location: min(location, source.length), length: 0))
        let tabSize = max(1, Settings.shared.tabSize)
        var columns = 0
        var start = line.location
        // In a diff, a hunk's line starts with its mark — `+`, `-` or a
        // space — and the code is indented after it. The mark is one more
        // column of indentation, not the line's content: counted as content,
        // every pair's line ran out round the marks at the left edge.
        if isDiffBodyLine(at: line.location), start < min(location, NSMaxRange(line)) {
            columns = 1
            start += 1
        }
        for at in start..<min(location, NSMaxRange(line)) {
            switch source.character(at: at) {
            case 0x20: columns += 1
            case 0x09: columns += tabSize - columns % tabSize
            default: return columns
            }
        }
        return columns
    }

    private func lineStart(of location: Int) -> Int {
        let source = string as NSString
        return source.lineRange(for: NSRange(location: min(location, source.length), length: 0)).location
    }

    /// Where the first character of code on the line holding `location` is
    /// laid out: past its indentation and, in a diff, its mark.
    private func contentX(ofLineAt location: Int) -> CGFloat? {
        guard let layoutManager, let container = textContainer else { return nil }
        let source = string as NSString
        let line = source.lineRange(for: NSRange(location: min(location, source.length), length: 0))
        var at = line.location + (isDiffBodyLine(at: line.location) ? 1 : 0)
        while at < NSMaxRange(line), [0x20, 0x09].contains(source.character(at: at)) { at += 1 }
        guard at < NSMaxRange(line) else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: at, length: 1),
                                              actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: container).minX
            + textContainerOrigin.x
    }

    /// Whether the line starting at `location` is a line of a hunk in a diff
    /// buffer, which `diffLineNumbers` numbers; headers have no number.
    private func isDiffBodyLine(at location: Int) -> Bool {
        guard !diffLineNumbers.isEmpty else { return false }
        let line = (lineIndexProvider?() ?? LineIndex(string as NSString)).line(at: location)
        return line - 1 < diffLineNumbers.count && diffLineNumbers[line - 1] != nil
    }

    func bracketScopeGeometry(in viewport: NSRect? = nil) -> BracketScopeGeometry? {
        guard bracketMatchRanges.count == 2 else { return nil }
        return activeScope()?.geometry
    }

    private func activeScopeGeometry() -> BracketScopeGeometry? {
        activeScope()?.geometry
    }

    /// The active pair's contour, a component's as well as a bracket pair's.
    var activeScopeGeometryForTesting: BracketScopeGeometry? { activeScope()?.geometry }

    /// The active pair as drawn: its contour, and its ends' tints.
    ///
    /// The contour runs from the row holding the opening bracket — or a
    /// component's `<Button`, never its opening tag's final `>` — to the row
    /// holding the closing bracket, or a component's last `>`. A self-closing
    /// component is both ends at once: from its first row to its last.
    private func activeScope() -> (geometry: BracketScopeGeometry, tints: [NSRect],
                                   replacedGuideX: CGFloat?)? {
        let ends: [[NSRect]]
        let openingAt: Int, closingAt: Int
        if bracketMatchRanges.count == 2 {
            ends = bracketMatchRanges.map(scopeEndRows)
            (openingAt, closingAt) = (bracketMatchRanges[0].location, bracketMatchRanges[1].location)
        } else if let match = activeJSXTagMatch {
            ends = ([match.openingTagRange] + (match.closingTagRange.map { [$0] } ?? []))
                .map(scopeEndRows)
            (openingAt, closingAt) = (match.openingAngleRange.location,
                                      match.closingTerminatorRange.location)
        } else {
            return nil
        }
        let tints = ends.flatMap { $0 }
        guard let first = tints.first, let last = tints.last else { return nil }
        let halfStroke = BracketScopeGeometry.lineWidth / 2
        let guideX: CGFloat
        if first.minX == last.minX {
            // Follow the aligned frames even when the opening line starts
            // earlier with an operator, as in a multiline ternary.
            guideX = first.minX + halfStroke - 0.5
        } else {
            // The shallower line supplies the indent column. Diff markers may
            // be wider than a column, so use their laid-out code positions.
            let columns = min(leadingColumns(ofLineAt: openingAt),
                              leadingColumns(ofLineAt: closingAt))
            let endpoints = [openingAt, closingAt]
            guideX = endpoints.contains { isDiffBodyLine(at: lineStart(of: $0)) }
                ? endpoints.compactMap(contentX(ofLineAt:)).min()
                    .map(Self.guideX(beforeCharacterAt:)) ?? indentGuideX(columns: columns)
                : indentGuideX(columns: columns)
        }
        let columnCenter = guideX + 0.5
        let leftmostEdge = min(first.minX, last.minX) + halfStroke
        // Snap the connector to an endpoint in its column. The endpoints
        // themselves stay on the caret centers supplied by TextKit.
        let lineX = abs(columnCenter - leftmostEdge) <= 1
            ? leftmostEdge : min(columnCenter, leftmostEdge)
        let geometry = BracketScopeGeometry.make(opening: tints[0], closing: tints[tints.count - 1],
                                                 guideX: lineX, visibleRect: visibleRect)
        return (geometry, tints, geometry.box == nil ? guideX : nil)
    }

    override func drawBackground(in rect: NSRect) {
        // TextKit can redraw several separate background rectangles in one
        // pass. Never tint outside the rectangle whose ground was cleared.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: rect).addClip()
        super.drawBackground(in: rect)
        drawZebraStripes(in: rect)
        drawDiffBands()
        drawLineBands()
        drawGitChangeHighlight()
        drawScopeEndTint()
        drawAdditionalSelections()
    }

    /// A code span's box: as tall as the code's own type rather than its line
    /// — a heading's line has the room above it, and a background attribute
    /// filled that too — and only around what is drawn: the backtick of a span
    /// opening a line is laid out, hidden, with the line above, and its
    /// background ran across the whole of that line.
    private func drawDiffBands() {
        guard !diffBands.isEmpty, let layoutManager, let container = textContainer else { return }
        let inset = textContainerInset
        let visible = visibleRect
        let visibleContainerRect = visible.offsetBy(dx: -inset.width, dy: -inset.height)
        let visibleGlyphs = layoutManager.glyphRange(
            forBoundingRect: visibleContainerRect, in: container)
        let visibleCharacters = layoutManager.characterRange(
            forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        guard visibleCharacters.length > 0 else { return }
        let visibleEnd = NSMaxRange(visibleCharacters)

        // A horizontally scrolling text container is intentionally configured
        // with an unbounded width. Never turn that sentinel into a draw rect:
        // enormous fills escape normal clip/layer tiling and appear fixed while
        // the document scrolls. Use finite laid-out content/view coordinates.
        let laidOutWidth = layoutManager.usedRect(for: container).maxX
            + inset.width * 2
        let width = max(bounds.width, visible.maxX, laidOutWidth)
        let length = (string as NSString).length

        var low = 0
        var high = diffBands.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(diffBands[middle].range) <= visibleCharacters.location {
                low = middle + 1
            } else {
                high = middle
            }
        }

        var index = low
        while index < diffBands.count, diffBands[index].range.location < visibleEnd {
            let band = diffBands[index]
            index += 1
            let clamped = NSIntersectionRange(band.range, NSRange(location: 0, length: length))
            guard clamped.length > 0 else { continue }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: clamped,
                                                      actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            band.color.setFill()
            layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { fragRect, _, _, _, _ in
                var r = fragRect
                r.origin.x = 0
                r.size.width = width
                r = r.offsetBy(dx: 0, dy: inset.height)
                if r.intersects(visible.insetBy(dx: 0, dy: -r.height)) { r.fill() }
            }
        }
    }

    /// Every match gets a heavy rule under it, in the accent yellow for the one
    /// the ↑↓ buttons are on and in red for the rest. Underlining is the only
    /// marking that leaves the code exactly as it was: the glyphs keep their
    /// syntax colours, and a selection sitting on the match keeps its own.
    private func drawSearchUnderlines() {
        guard !searchMatches.isEmpty,
              let layoutManager, let container = textContainer else { return }
        let inset = textContainerInset
        let notSelected = NSRange(location: NSNotFound, length: 0)
        let visibleContainerRect = visibleRect.offsetBy(dx: -inset.width, dy: -inset.height)
        let visibleGlyphs = layoutManager.glyphRange(
            forBoundingRect: visibleContainerRect, in: container)
        let visibleCharacters = layoutManager.characterRange(
            forGlyphRange: visibleGlyphs, actualGlyphRange: nil)

        for (index, range) in searchMatches.enumerated() {
            let clamped = NSIntersectionRange(range,
                                              NSRange(location: 0, length: (string as NSString).length))
            guard clamped.length > 0,
                  NSIntersectionRange(clamped, visibleCharacters).length > 0,
                  // Hidden text — a fold that stayed shut, Markdown syntax the
                  // renderer suppressed — has no glyph run to underline, and
                  // asking for one back gives the whole line fragment.
                  foldingManager?.isCharacterHidden(at: clamped.location) != true
            else { continue }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: clamped,
                                                      actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            (index == self.currentMatchIndex
                ? Theme.currentMatchUnderline : Theme.matchUnderline).setFill()

            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphRange,
                withinSelectedGlyphRange: notSelected,
                in: container
            ) { enclosing, _ in
                self.underlineRect(for: enclosing).fill()
            }
        }
    }

    /// The rule for one run of matched glyphs, positioned off the text baseline
    /// rather than off the line fragment: the configured row is twice the
    /// height of the glyphs, and a rule at the bottom of the row would float
    /// halfway to the line below.
    private func underlineRect(for enclosing: NSRect) -> NSRect {
        guard let layoutManager, let container = textContainer else { return .zero }
        let inset = textContainerInset
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: enclosing.midX,
                                                          y: enclosing.midY),
                                             in: container)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline = fragment.minY + layoutManager.location(forGlyphAt: glyph).y
        let pen = Theme.matchUnderlineWidth
        // The row height is a setting: on a tight one the rule rides up against
        // the baseline rather than hanging into the line below.
        let top = min(baseline + Theme.matchUnderlineOffset, fragment.maxY - pen)
            + inset.height
        return NSRect(x: enclosing.minX + inset.width, y: top,
                      width: enclosing.width, height: pen)
    }

    /// The rules `drawSearchUnderlines` would fill, ignoring what is on screen.
    /// Keeps the highlight geometry checkable without a live scroll view.
    func matchHighlightRectsForTesting() -> [NSRect] {
        guard let layoutManager, let container = textContainer else { return [] }
        var rects: [NSRect] = []
        for range in searchMatches {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range,
                                                  actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphs,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { enclosing, _ in
                rects.append(self.underlineRect(for: enclosing))
            }
        }
        return rects
    }

    /// The line fragment the caret sits in, handling the trailing empty line —
    /// which lives in `extraLineFragmentRect` and is never visited by
    /// `enumerateLineFragments`, so the band used to be missing there.
    private func caretLineFragment(at resultLocation: Int? = nil) -> NSRect? {
        guard let layoutManager, let container = textContainer else { return nil }
        let ns = string as NSString
        let location = min(resultLocation ?? selectedRange().location, ns.length)

        // Source documents lay out on demand. In particular, an edit at EOF
        // invalidates the extra fragment, so make the caret's layout current
        // before reading either its ordinary or trailing-empty-line geometry.
        layoutManager.ensureLayout(forCharacterRange: NSRange(
            location: location, length: location < ns.length ? 1 : 0))

        // Caret past the final newline => the extra (empty) line fragment.
        if layoutManager.extraLineFragmentTextContainer === container,
           location == ns.length,
           ns.length == 0 || ns.character(at: ns.length - 1) == 0x0A {
            return layoutManager.extraLineFragmentRect
        }
        guard layoutManager.numberOfGlyphs > 0 else { return layoutManager.extraLineFragmentRect }
        let glyphIndex = min(layoutManager.glyphIndexForCharacter(at: location),
                             layoutManager.numberOfGlyphs - 1)
        return layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
    }

    /// Rect of the current-line band, in view coordinates. Shared by drawing and
    /// by the tests so they can't drift apart.
    /// False while the pane has no open document — otherwise the empty editor
    /// would show a stray band (the "row line" in the blank area).
    var showsCurrentLineBand = true {
        didSet {
            guard showsCurrentLineBand != oldValue else { return }
            if !showsCurrentLineBand {
                endLineFlight()
                restingBand = nil
            }
            needsDisplay = true
            enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
    }

    func currentLineBandRect() -> NSRect? {
        // Nothing is being worked on in a buffer that cannot be typed into, so
        // no line is the active one: a diff is read, not edited. The gutter
        // still marks the caret's number — that is where the pointer left
        // off, which is worth knowing while reading.
        guard isEditable else { return nil }
        if searchResultLineLocation == nil {
            guard showsCurrentLineBand,
                  selectedRanges.count == 1, selectedRange().length == 0 else { return nil }
        }
        guard let fragment = caretLineFragment(at: searchResultLineLocation) else { return nil }
        // The no-wrap container's width is an unbounded layout sentinel, not
        // drawable geometry. Feeding it to a fill loses the row's position and
        // height in Core Graphics. Paint the finite document canvas instead;
        // that covers the viewport after horizontal scrolling as well.
        return NSRect(x: bounds.minX,
                      y: fragment.minY + textContainerOrigin.y,
                      width: max(bounds.width, visibleRect.maxX - bounds.minX),
                      height: fragment.height)
    }

    /// The band behind the caret's line: the accent, faint — the colour the
    /// gutter's badge for that line is, so the two read as one mark.
    static var currentLineTint: NSColor {
        Theme.rowHighlightTint
    }

    private func drawLineBands() {
        let active = displayedCurrentLineBandRect()
        if let active {
            Theme.drawRowHighlights(in: [active])
        }
        for entry in hoverFadePool.entries where entry.alpha > 0.005 {
            if let active, abs(entry.rect.minY - active.minY) < 0.5, abs(entry.rect.height - active.height) < 0.5 {
                continue
            }
            Theme.drawRowHighlights(in: [entry.rect], alpha: entry.alpha)
        }
    }

    // MARK: - The caret's line, flying

    /// When the caret moves to another line, the band — and the gutter's
    /// badge with it — flies there from where it was drawn, the way a diff's
    /// frame moves from change to change: on the frame's curve, longer for a
    /// longer move. A move made while it is on its way starts from where it
    /// is. Typing that moves the caret puts it there at once: the line under
    /// the keys never trails them.
    private struct LineFlight {
        let from: NSRect
        let to: NSRect
        let started: CFTimeInterval
        let duration: TimeInterval
    }
    private var lineFlight: LineFlight?
    private var lineFlightTimer: Timer?
    /// Where the band was last put down, and the text's length then: a move
    /// that comes with an edit is not flown.
    private var restingBand: (rect: NSRect, length: Int, storage: ObjectIdentifier)?
    /// One position per animation tick, shared by drawing, the gutter, and
    /// invalidation. Sampling time again while drawing can paint beyond the
    /// rectangle the next tick knows it has to clear.
    private var displayedFlightBand: NSRect?
    /// Keep the whole painted path across redirects for one final cleanup
    /// when the band lands or its animation is interrupted.
    private var lineFlightDamage: NSRect?

    /// A step to the next line is quick enough to keep up with a held arrow
    /// key; a long move takes as long as a diff's frame scrolling to a change.
    static let lineFlightShortest: TimeInterval = 0.12
    static let lineFlightLongest: TimeInterval = ChangeFrameOverlay.scrollingMoveDuration
    static func lineFlightDuration(forDistance distance: CGFloat) -> TimeInterval {
        min(lineFlightLongest, lineFlightShortest + TimeInterval(abs(distance)) / 2000)
    }

    /// The band as drawn this moment: on its way to the caret's line, or on it.
    func displayedCurrentLineBandRect() -> NSRect? {
        guard let target = currentLineBandRect() else { return nil }
        guard lineFlight != nil, let displayedFlightBand else { return target }
        return NSRect(x: target.minX, y: displayedFlightBand.minY,
                      width: target.width, height: displayedFlightBand.height)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity,
                                    stillSelecting: Bool) {
        let shown = displayedCurrentLineBandRect()
        if !settingEditorSelections { clearAdditionalSelections() }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        flyBand(from: shown)
    }

    /// An edit puts the band on its line at once.
    /// AppKit's NSTextView can return `{storage.length, 0}` instead of
    /// `{NSNotFound, 0}` when there is no marked text. Input methods (such as
    /// WeType) that pass `markedRange()` back as `replacementRange` then insert
    /// the next composition at the very end of the document. Conform strictly
    /// to `NSTextInputClient.markedRange()`.
    override func markedRange() -> NSRange {
        let range = super.markedRange()
        return range.location != NSNotFound && range.length > 0
            ? range
            : NSRange(location: NSNotFound, length: 0)
    }

    override func unmarkText() {
        let wasMarked = hasMarkedText()
        super.unmarkText()
        if wasMarked { onMarkedTextEnded?() }
    }

    override func didChangeText() {
        super.didChangeText()
        endLineFlight()
        refreshHoverLine(animated: false)
    }

    /// The caret has moved — its line's band flies there from `shown`, if it
    /// was a move to another line rather than an edit, in a window on screen,
    /// with motion not turned down.
    private func flyBand(from shown: NSRect?) {
        let length = (string as NSString).length
        guard let storage = textStorage else {
            restingBand = nil
            endLineFlight()
            return
        }
        let identity = ObjectIdentifier(storage)
        let target = currentLineBandRect()
        defer { restingBand = target.map { ($0, length, identity) } }
        guard let target, let shown, restingBand?.length == length,
              restingBand?.storage == identity, window?.isVisible == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            endLineFlight()
            return
        }
        // Moving within the same row leaves a flight already on its way
        // alone, rather than restarting it on every horizontal keypress.
        if let restingBand, abs(restingBand.rect.minY - target.minY) < 0.5,
           abs(restingBand.rect.height - target.height) < 0.5 { return }
        guard abs(shown.minY - target.minY) > 0.5 else {
            endLineFlight()
            return
        }
        if let displayedFlightBand { setNeedsDisplay(displayedFlightBand.insetBy(dx: 0, dy: -1)) }
        lineFlight = LineFlight(from: shown, to: target, started: CACurrentMediaTime(),
                                duration: Self.lineFlightDuration(forDistance: abs(target.minY - shown.minY)))
        displayedFlightBand = shown
        lineFlightDamage = lineFlightDamage.map { $0.union(shown) } ?? shown
        if lineFlightTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                self?.advanceLineFlight()
            }
            RunLoop.main.add(timer, forMode: .common)
            lineFlightTimer = timer
        }
        advanceLineFlight()
    }

    /// One tick: the band drawn again where it was and where it is now, and
    /// the gutter, whose badge rides with it.
    private func advanceLineFlight() {
        guard let flight = lineFlight, let target = currentLineBandRect() else {
            endLineFlight()
            return
        }
        let progress = min(1, max(0, (CACurrentMediaTime() - flight.started) / flight.duration))
        let t = ChangeFrameOverlay.eased(CGFloat(progress))
        let now = NSRect(x: target.minX,
                         y: flight.from.minY + (flight.to.minY - flight.from.minY) * t,
                         width: target.width,
                         height: flight.from.height + (flight.to.height - flight.from.height) * t)
        for rect in [displayedFlightBand, now].compactMap({ $0 }) {
            setNeedsDisplay(rect.insetBy(dx: 0, dy: -1))
        }
        displayedFlightBand = now
        lineFlightDamage = lineFlightDamage.map { $0.union(now) } ?? now
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
        if CACurrentMediaTime() - flight.started >= flight.duration { endLineFlight() }
    }

    private func endLineFlight() {
        lineFlightTimer?.invalidate()
        lineFlightTimer = nil
        guard lineFlight != nil else { return }
        lineFlight = nil
        for rect in [lineFlightDamage, displayedFlightBand, currentLineBandRect()].compactMap({ $0 }) {
            setNeedsDisplay(rect.insetBy(dx: 0, dy: -1))
        }
        displayedFlightBand = nil
        lineFlightDamage = nil
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    /// The flight under way: where from, where to, and how long it takes.
    var lineFlightForTesting: (from: NSRect, to: NSRect, duration: TimeInterval)? {
        lineFlight.map { ($0.from, $0.to, $0.duration) }
    }

    /// The line under the pointer is lit the way the line being worked on is,
    /// wherever that one would be: code that can be typed into. Set by the
    /// pane with each document it shows.
    var showsHoverLineBand = false { didSet { refreshHoverLine(animated: false) } }

    /// The band across the line under the pointer, in view coordinates.
    private var hoverLineBand: NSRect?
    private lazy var hoverFadePool = HoverFadePool(
        canAnimate: { [weak self] in
            guard let self, self.window?.isVisible == true else { return false }
            return !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        onInvalidate: { [weak self] rects in
            guard let self else { return }
            for rect in rects {
                self.setNeedsDisplay(rect.insetBy(dx: 0, dy: -1))
            }
        }
    )
    var hoverLineBandForTesting: NSRect? { hoverLineBand }

    func displayedHoverLineBandRect() -> NSRect? { hoverLineBand }

    var hoverLineFlightForTesting: (from: NSRect, to: NSRect, duration: TimeInterval)? { nil }

    /// Where the pointer is now — after the code scrolled under it, say. Not
    /// while a scroller is dragged, which scrolls every line past it.
    func refreshHoverState() {
        refreshHoverLine(animated: true)
    }

    private func refreshHoverLine(animated: Bool) {
        guard let window else {
            setHoverLineBand(nil, animated: false)
            return
        }
        updateHoverLine(at: convert(window.pointerLocation, from: nil), animated: animated)
    }

    private func updateHoverLine(at point: NSPoint, animated: Bool = true) {
        let target = showsHoverLineBand && !PuzzleScroller.isDragging
            && !DividerGrip.isLit(in: window) ? lineBandRect(at: point) : nil
        setHoverLineBand(target, animated: animated)
    }

    private func setHoverLineBand(_ target: NSRect?, animated: Bool) {
        guard target != hoverLineBand else { return }
        hoverLineBand = target
        hoverFadePool.setTarget(target, animated: animated)
    }

    /// The band across the line at `point`, as wide as the current-line band;
    /// nil off the code, or below its last line.
    func lineBandRect(at point: NSPoint) -> NSRect? {
        guard visibleRect.contains(point), let layoutManager, let container = textContainer else {
            return nil
        }
        let origin = textContainerOrigin
        let y = point.y - origin.y
        var fragment = NSRect.zero
        if layoutManager.numberOfGlyphs > 0 {
            let glyph = layoutManager.glyphIndex(
                for: NSPoint(x: point.x - origin.x, y: y), in: container)
            fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        if !(fragment.minY...fragment.maxY).contains(y) || fragment.height == 0 {
            // Past a final newline, the empty line the caret can go to.
            let extra = layoutManager.extraLineFragmentRect
            guard layoutManager.extraLineFragmentTextContainer === container,
                  extra.height > 0, y >= extra.minY, y < extra.maxY else { return nil }
            fragment = extra
        }
        return NSRect(x: bounds.minX,
                      y: fragment.minY + origin.y,
                      width: max(bounds.width, visibleRect.maxX - bounds.minX),
                      height: fragment.height)
    }

    /// The open change's rows, as wide as the current-line band, or nil.
    func gitChangeBandRect() -> NSRect? {
        gitChangeHighlight.flatMap { rowsBandRect(for: $0.lines) }
    }

    /// The rows `lines` covers, as wide as the current-line band, or nil.
    func rowsBandRect(for lines: NSRange) -> NSRect? {
        guard let layoutManager else { return nil }
        let range = NSIntersectionRange(lines,
                                        NSRange(location: 0, length: (string as NSString).length))
        guard range.length > 0 else { return nil }
        layoutManager.ensureLayout(forCharacterRange: range)
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        var rows = NSRect.null
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in
            rows = rows.union(fragment)
        }
        guard !rows.isNull else { return nil }
        return NSRect(x: bounds.minX,
                      y: rows.minY + textContainerOrigin.y,
                      width: max(bounds.width, visibleRect.maxX - bounds.minX),
                      height: rows.height)
    }

    /// Where the code is seen from: the clip's left edge past the gutter it
    /// sets the text beside, however far the text is scrolled. The change's
    /// panel starts there, so its bar and the lines' bar make one line.
    var visibleCodeMinX: CGFloat {
        guard let clip = enclosingScrollView?.contentView else { return bounds.minX }
        let edge = convert(NSPoint(x: clip.bounds.minX + clip.contentInsets.left, y: 0), from: clip)
        return max(bounds.minX, edge.x)
    }

    /// A light band of the change's colour over its rows, under the text,
    /// and a bar of it down their left edge.
    private func drawGitChangeHighlight() {
        guard let lit = gitChangeHighlight, let band = gitChangeBandRect() else { return }
        lit.colour.withAlphaComponent(Self.gitChangeBandAlpha).setFill()
        band.fill(using: .sourceOver)
        lit.colour.withAlphaComponent(Self.gitChangeBarAlpha).setFill()
        NSRect(x: visibleCodeMinX, y: band.minY, width: Self.gitChangeBarWidth, height: band.height)
            .fill(using: .sourceOver)
    }

    private static let caretWidth: CGFloat = 2

    /// AppKit centers its 1pt insertion rect on the rounded layout position.
    /// The editor widens that rect at the same origin.
    private static func caretCenterX(at layoutX: CGFloat) -> CGFloat {
        layoutX.rounded() + (caretWidth - 1) / 2
    }

    /// The caret uses the complete configured code row, matching the active
    /// line background exactly — or, in rendered Markdown, the height of the
    /// line it is on: a heading's, or a line of prose, not the code row.
    func caretRect(from rect: NSRect) -> NSRect {
        var r = rect
        r.size.height = Theme.lineMetrics().target
        r.size.width = Self.caretWidth
        return r
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        super.drawInsertionPoint(in: caretRect(from: rect), color: color, turnedOn: flag)
    }

    /// Lay the caret's own line out before the caret is placed on it.
    ///
    /// Non-contiguous layout is on, so TextKit is free to leave a freshly
    /// edited line unlaid until something asks. NSTextView does not ask: it
    /// reads the insertion point's rect straight from the layout manager and
    /// gets the stale answer — which is why Return on an indented line drew the
    /// caret at column zero, on the line above, until the next keystroke forced
    /// the layout and it jumped to where it had been all along.
    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        if let layoutManager, layoutManager.allowsNonContiguousLayout {
            let source = string as NSString
            let caret = min(selectedRange().location, source.length)
            layoutManager.ensureLayout(
                forCharacterRange: source.lineRange(for: NSRange(location: caret, length: 0)))
        }
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
    }

    /// Home and End. AppKit binds them to the document ends, which in an editor
    /// is what ⌘↑ and ⌘↓ are for; every other editor on this machine puts them
    /// on the line's ends, and those keep their own bindings.
    override func scrollToBeginningOfDocument(_ sender: Any?) {
        let source = string as NSString
        let caret = min(selectedRange().location, source.length)
        var start = 0
        var contentEnd = 0
        source.getLineStart(&start, end: nil, contentsEnd: &contentEnd,
                            for: NSRange(location: caret, length: 0))
        var target = start
        while target < contentEnd,
              let scalar = UnicodeScalar(source.character(at: target)),
              CharacterSet.whitespaces.contains(scalar) {
            target += 1
        }
        // Whitespace-only lines have no text to target. Stay at their column
        // zero, without stepping across a newline or toggling on repeated Home.
        if target == contentEnd { target = start }
        let selection = NSRange(location: target, length: 0)
        setSelectedRange(selection)
        scrollRangeToVisible(selection)
    }

    override func scrollToEndOfDocument(_ sender: Any?) {
        moveToEndOfLine(sender)
    }

    /// Code buffers never accept rich-text `changeColor:` responder actions
    /// from `NSColorPanel` (settings swatches update text explicitly via the
    /// panel's target/action instead).
    override func changeColor(_ sender: Any?) {}

    override func mouseDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let point = convert(event.locationInWindow, from: nil)
        if modifiers.isEmpty, let marker = foldRangeMarker(at: point) {
            let foldedAtMarker = codeBlocks.filter { $0.hiddenRange == marker.hidden && isFolded($0) }
            if !foldedAtMarker.isEmpty {
                for block in foldedAtMarker { toggleFold(block) }
                updatePointerCursor(at: point)
                return
            }
        }
        if modifiers == [.option], isEditable, !hasMarkedText() {
            onExplicitCaretInteraction?()
            let offset = min(characterIndexForInsertion(at: point), textStorage?.length ?? 0)
            setEditorSelections([NSRange(location: offset, length: 0)] + editorSelections)
            window?.makeFirstResponder(self)
            return
        }
        if modifiers == [.command],
           let location = commandClickCharacterIndex(for: event),
           onCommandClick?(location) == true {
            return
        }
        onExplicitCaretInteraction?()
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard commandHoverTrackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
                      .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        commandHoverTrackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let commandModifierMonitor {
            NSEvent.removeMonitor(commandModifierMonitor)
            self.commandModifierMonitor = nil
        }
        if let scopeLineScrollObserver {
            NotificationCenter.default.removeObserver(scopeLineScrollObserver)
            self.scopeLineScrollObserver = nil
        }
        if let scopeLineMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(scopeLineMotionObserver)
            self.scopeLineMotionObserver = nil
        }
        guard window != nil else {
            clearCommandHover()
            setHoverLineBand(nil, animated: false)
            scopeLine?.finishDrawing()
            scopeLine?.isHidden = true
            return
        }
        scopeLineMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in self?.syncScopeLine() }
        if let clip = enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            scopeLineScrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak self] _ in
                self?.syncScopeLine()
                self?.refreshHoverLine(animated: false)
            }
        }
        scheduleScopeLineSync()
        // flagsChanged is normally delivered only to the first responder. A
        // local monitor also clears/starts the underline when focus is in the
        // sidebar or find bar while the pointer is stationary over code.
        commandModifierMonitor = NSEvent.addLocalMonitorForEvents(
            matching: .flagsChanged) { [weak self] event in
                self?.handleCommandModifierChange(event)
                return event
            }
    }

    deinit {
        lineFlightTimer?.invalidate()
        if let commandModifierMonitor { NSEvent.removeMonitor(commandModifierMonitor) }
        if let scopeLineScrollObserver { NotificationCenter.default.removeObserver(scopeLineScrollObserver) }
        if let scopeLineMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(scopeLineMotionObserver)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEditable {
            addCursorRect(visibleRect, cursor: .iBeam)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        updatePointerCursor(at: convert(event.locationInWindow, from: nil))
    }

    private func updatePointerCursor(at point: NSPoint) {
        if commandHoverRange != nil || foldRangeMarker(at: point) != nil {
            NSCursor.pointingHand.set()
        } else if isEditable {
            NSCursor.iBeam.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateCommandHover(with: event)
        let point = convert(event.locationInWindow, from: nil)
        updateHoverLine(at: point)
        updatePointerCursor(at: point)
    }
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateCommandHover(with: event)
        let point = convert(event.locationInWindow, from: nil)
        updateHoverLine(at: point)
        updatePointerCursor(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        clearCommandHover()
        setHoverLineBand(nil, animated: false)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        handleCommandModifierChange(event)
    }

    private func handleCommandModifierChange(_ event: NSEvent) {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
              let window, window.isKeyWindow else {
            clearCommandHover()
            return
        }
        let point = window.pointerLocation
        let local = convert(point, from: nil)
        guard bounds.contains(local) else {
            clearCommandHover()
            return
        }
        updateCommandHover(atWindowPoint: point)
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        guard NSEvent.modifierFlags.contains(.command), let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            self.updateCommandHover(atWindowPoint: window.pointerLocation)
        }
    }

    private func updateCommandHover(with event: NSEvent) {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .contains(.command) else {
            clearCommandHover()
            return
        }
        updateCommandHover(atWindowPoint: event.locationInWindow)
    }

    private func updateCommandHover(atWindowPoint point: NSPoint) {
        guard let location = characterIndex(atWindowPoint: point) else {
            clearCommandHover()
            return
        }
        onCommandHover?(location)
    }

    private func clearCommandHover() {
        onCommandHover?(nil)
        commandHoverRange = nil
    }

    private func commandClickCharacterIndex(for event: NSEvent) -> Int? {
        characterIndex(atWindowPoint: event.locationInWindow)
    }

    private func characterIndex(atWindowPoint windowPoint: NSPoint) -> Int? {
        guard let layoutManager, let textContainer, !string.isEmpty else { return nil }
        let local = convert(windowPoint, from: nil)
        let point = NSPoint(x: local.x - textContainerOrigin.x,
                            y: local.y - textContainerOrigin.y)
        let glyphRange = layoutManager.glyphRange(for: textContainer)
        guard glyphRange.length > 0 else { return nil }
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(
            for: point, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard NSLocationInRange(glyph, glyphRange) else { return nil }
        let line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph,
                                                       effectiveRange: nil)
        guard point.y >= line.minY, point.y <= line.maxY,
              point.x >= line.minX, point.x <= line.maxX + 2 else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    /// The editor gave up focus — clicked away from, or the window went
    /// inactive. What that is worth saving is the pane's business.
    var onLostFocus: (() -> Void)?
    var onGainedFocus: (() -> Void)?
    var canSplitRight: (() -> Bool)?
    var onSplitRight: (() -> Void)?

    /// The column the text is set in, centred, following the pane's width
    /// between its narrowest and widest. `nil` for source, which fills the pane: a line of code means
    /// something at column 120, and moving it would misrepresent the file.
    /// Rendered Markdown is prose, and prose read across a full-width window is
    /// hard to track from one line to the next.
    /// The insets the pane configured, before any centring.
    private var baseHorizontalInset: CGFloat = 6
    private var baseVerticalInset: CGFloat = 0
    func rememberBaseInset() {
        baseHorizontalInset = textContainerInset.width
        baseVerticalInset = textContainerInset.height
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyReadingInset()
    }

    /// Room above the text, left by the pane when the text above the caret
    /// got shorter by more than the view could scroll back up: the caret's
    /// line stays put, the page above it grows instead. The pane takes it back
    /// once it is out of sight.
    var topSlack: CGFloat = 0 {
        didSet {
            guard topSlack != oldValue else { return }
            applyReadingInset()
        }
    }

    private func applyReadingInset() {
        setInset(width: baseHorizontalInset, height: baseVerticalInset + topSlack)
    }

    private func setInset(width: CGFloat, height: CGFloat) {
        guard abs(textContainerInset.width - width) > 0.01
                || abs(textContainerInset.height - height) > 0.01 else { return }
        textContainerInset = NSSize(width: width, height: height)
        // Decorations are drawn from the inset, and the container's width is
        // derived from it, so both have to be redrawn from scratch.
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let gained = super.becomeFirstResponder()
        if gained { onGainedFocus?() }
        return gained
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
                if !additionalSelections.isEmpty { needsDisplay = true }
            onLostFocus?()
        }
        return resigned
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let cut = NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "")
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
        let splitRight = NSMenuItem(title: "Split Right", action: #selector(splitRightAction), keyEquivalent: "")
        for item in [cut, copy, paste, splitRight] {
            item.target = self
        }
        menu.items = [cut, copy, paste, .separator(), splitRight]
        return menu
    }

    @objc private func splitRightAction() { onSplitRight?() }

    /// VS Code's macOS folding shortcuts: ⌥⌘[ toggles the innermost block at
    /// the caret, and ⌥⌘] unfolds the pane.
    override func keyDown(with event: NSEvent) {
        onExplicitCaretInteraction?()
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !hasMarkedText(), event.keyCode == 53, modifiers.isEmpty, !additionalSelections.isEmpty {
            clearAdditionalSelections()
            refreshBracketMatches()
            return
        }
        if event.keyCode == 48, isEditable, !hasMarkedText() {
            if modifiers == [.shift] {
                outdentLines(nil)
                return
            }
            if modifiers.isEmpty, hasTextSelection {
                indentLines(nil)
                return
            }
        }
        if !hasMarkedText(), event.keyCode == 51, modifiers == [.shift] {
            deleteCurrentLine()
            return
        }
        // Return on the line, not in it: the caret can be anywhere and still
        // start a fresh line underneath.
        if !hasMarkedText(), event.keyCode == 36, modifiers == [.shift] || modifiers == [.command, .shift] {
            insertLines(above: modifiers.contains(.command))
            return
        }
        if !hasMarkedText(), event.keyCode == 2, modifiers == [.command] {   // D
            duplicateCurrentLine()
            return
        }
        if modifiers.contains([.command, .option]),
           let key = event.charactersIgnoringModifiers {
            if key == "[", let block = innermostBlock(at: selectedRange().location) {
                toggleFold(block)
                return
            }
            if key == "]" {
                unfoldAllCodeBlocks()
                return
            }
        }
        super.keyDown(with: event)
    }

    @discardableResult
    func deleteCurrentLine() -> Bool {
        editSelectedLines(.delete)
    }


    // MARK: - Line editing

    private var additionalSelections: [NSRange] = []
    private var settingEditorSelections = false
    private var verticalCursorColumn: Int?

    /// NSTextView accepts discontiguous text ranges, but keeps only one
    /// zero-length insertion point. Keep the other editor selections here.
    var editorSelections: [NSRange] {
        selectedRanges.map(\.rangeValue) + additionalSelections
    }

    func clearAdditionalSelections() {
        verticalCursorColumn = nil
        guard !additionalSelections.isEmpty else { return }
        additionalSelections.removeAll()
        needsDisplay = true
    }

    func setEditorSelections(_ ranges: [NSRange]) {
        verticalCursorColumn = nil
        let length = textStorage?.length ?? 0
        var valid: [NSRange] = []
        for candidate in ranges where candidate.location <= length && NSMaxRange(candidate) <= length {
            if !valid.contains(where: { overlapsSelection($0, candidate) }) { valid.append(candidate) }
        }
        guard let primary = valid.first else { return }
        additionalSelections = Array(valid.dropFirst())
        settingEditorSelections = true
        setSelectedRange(primary)
        settingEditorSelections = false
        needsDisplay = true
    }

    private func overlapsSelection(_ lhs: NSRange, _ rhs: NSRange) -> Bool {
        lhs.location == rhs.location || NSIntersectionRange(lhs, rhs).length > 0
            || (lhs.length == 0 && NSLocationInRange(lhs.location, rhs))
            || (rhs.length == 0 && NSLocationInRange(rhs.location, lhs))
    }

    private func drawAdditionalSelections() {
        guard !additionalSelections.isEmpty, let layoutManager, let textContainer,
              let length = textStorage?.length else { return }
        let origin = textContainerOrigin
        Theme.selection.setFill()
        for range in additionalSelections where range.length > 0 && NSMaxRange(range) <= length {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: textContainer
            ) { rect, _ in rect.offsetBy(dx: origin.x, dy: origin.y).fill() }
        }
    }

    private func drawAdditionalCarets(in dirtyRect: NSRect) {
        guard !additionalSelections.isEmpty, let window, window.firstResponder === self,
              let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        let visibleGlyphs = layoutManager.glyphRange(
            forBoundingRect: dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let visible = layoutManager.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        let storageLength = textStorage?.length ?? 0
        insertionPointColor.setFill()
        for range in additionalSelections where range.length == 0
            && ((range.location >= visible.location && range.location <= NSMaxRange(visible))
                || range.location == storageLength) {
            let screenRect = firstRect(forCharacterRange: range, actualRange: nil)
            let windowRect = window.convertFromScreen(screenRect)
            let rect = convert(windowRect, from: nil)
            let caret = caretRect(from: rect)
            if caret.height > 0, caret.intersects(dirtyRect) {
                caret.fill()
            }
        }
    }

    @discardableResult
    private func applyEditorEdits(_ edits: [LineEditing.Edit], selecting ranges: [NSRange]) -> Bool {
        guard isEditable, !hasMarkedText(), let storage = textStorage, !edits.isEmpty else { return false }
        let attributes = typingAttributes
        breakUndoCoalescing()
        guard shouldChangeText(inRanges: edits.map { NSValue(range: $0.range) },
                               replacementStrings: edits.map(\.text)) else { return false }
        storage.beginEditing()
        for edit in edits.reversed() {
            storage.replaceCharacters(in: edit.range, with: NSAttributedString(string: edit.text, attributes: attributes))
        }
        storage.endEditing()
        setEditorSelections(ranges)
        didChangeText()
        breakUndoCoalescing()
        scrollRangeToVisible(selectedRange())
        refreshBracketMatches()
        return true
    }

    private func replaceEditorSelections(_ text: (NSRange) -> String) {
        let original = editorSelections
        var shift = 0
        var carets: [NSRange: NSRange] = [:]
        let edits = original.sorted { $0.location < $1.location }.map { range in
            let edit = LineEditing.Edit(range: range, text: text(range))
            carets[range] = NSRange(location: range.location + shift + edit.text.utf16.count, length: 0)
            shift += edit.delta
            return edit
        }
        applyEditorEdits(edits, selecting: original.compactMap { carets[$0] })
    }

    private func deleteAtEditorSelections(backward: Bool) {
        let source = string as NSString
        let original = editorSelections
        let ranges = original.compactMap { range -> NSRange? in
            if range.length > 0 { return range }
            let index = range.location - (backward ? 1 : 0)
            guard index >= 0, index < source.length else { return nil }
            return source.rangeOfComposedCharacterSequence(at: index)
        }.sorted { $0.location < $1.location }
        var edits: [LineEditing.Edit] = []
        for range in ranges {
            if let previous = edits.last, NSMaxRange(previous.range) >= range.location {
                edits[edits.count - 1] = LineEditing.Edit(range: NSUnionRange(previous.range, range), text: "")
            } else {
                edits.append(LineEditing.Edit(range: range, text: ""))
            }
        }
        let carets = original.map { range in
            let removed = edits.reduce(0) { count, edit in
                count + min(edit.range.length, max(0, range.location - edit.range.location))
            }
            return NSRange(location: range.location - removed, length: 0)
        }
        applyEditorEdits(edits, selecting: carets)
    }

    override func paste(_ sender: Any?) {
        guard editorSelections.count > 1, let plain = NSPasteboard.general.string(forType: .string) else {
            super.paste(sender)
            return
        }
        replaceEditorSelections { _ in plain }
    }

    override func copy(_ sender: Any?) {
        let selections = editorSelections.filter { $0.length > 0 }
        guard editorSelections.count > 1, !selections.isEmpty else { super.copy(sender); return }
        let source = string as NSString
        let clipboard = selections.sorted { $0.location < $1.location }.map(source.substring(with:))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(clipboard.joined(separator: "\n"), forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard editorSelections.count > 1 else { super.cut(sender); return }
        guard isEditable, hasTextSelection else { return }
        copy(sender)
        replaceEditorSelections { _ in "" }
    }

    @objc func addCursorAbove(_ sender: Any?) { addCursor(up: true) }
    @objc func addCursorBelow(_ sender: Any?) { addCursor(up: false) }

    private func addCursor(up: Bool) {
        guard isEditable, !hasMarkedText() else { return }
        let selections = editorSelections
        let index = lineIndexProvider?() ?? LineIndex(string)
        let primary = selectedRange().location
        let column = verticalCursorColumn ?? (primary - index.start(ofLine: index.line(at: primary)))
        let offsets = selections.map(\.location)
        guard let outer = up ? offsets.min() : offsets.max() else { return }
        let line = index.line(at: outer) + (up ? -1 : 1)
        guard (1...index.lineCount).contains(line) else { return }
        let offset = index.offset(forLine: line, column: column, text: string as NSString)
        let caret = NSRange(location: offset, length: 0)
        revealFolds(covering: [caret])
        setEditorSelections([caret] + selections)
        verticalCursorColumn = column
        scrollRangeToVisible(caret)
    }

    @objc func selectNextOccurrence(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return }
        let source = string as NSString
        let primary = selectedRange()
        let separators = CharacterSet.alphanumerics
            .union(.nonBaseCharacters).union(CharacterSet(charactersIn: "_")).inverted
        if primary.length == 0 {
            let offset = primary.location
            let before = source.rangeOfCharacter(from: separators, options: .backwards,
                                                 range: NSRange(location: 0, length: offset))
            let after = source.rangeOfCharacter(from: separators,
                                                range: NSRange(location: offset, length: source.length - offset))
            let start = before.location == NSNotFound ? 0 : NSMaxRange(before)
            let end = after.location == NSNotFound ? source.length : after.location
            if end > start {
                setEditorSelections([NSRange(location: start, length: end - start)] + additionalSelections)
            }
            return
        }
        let needle = source.substring(with: primary)
        let selections = editorSelections
        let wholeWord = needle.rangeOfCharacter(from: separators) == nil
        func isBoundary(at offset: Int) -> Bool {
            offset < 0 || offset >= source.length
                || source.rangeOfCharacter(from: separators,
                     range: source.rangeOfComposedCharacterSequence(at: offset)).location != NSNotFound
        }
        let after = NSMaxRange(primary)
        for segment in [after..<source.length, 0..<after] {
            var start = segment.lowerBound
            while start + primary.length <= segment.upperBound {
                let candidate = source.range(of: needle, options: .literal,
                    range: NSRange(location: start, length: segment.upperBound - start))
                guard candidate.location != NSNotFound else { break }
                let end = NSMaxRange(candidate)
                if (!wholeWord || (isBoundary(at: candidate.location - 1) && isBoundary(at: end))),
                   !selections.contains(where: { overlapsSelection($0, candidate) }) {
                    revealFolds(covering: [candidate])
                    setEditorSelections([candidate] + selections)
                    scrollRangeToVisible(candidate)
                    return
                }
                start = end
            }
        }
    }

    private var hasTextSelection: Bool {
        editorSelections.contains { $0.length > 0 }
    }

    override func insertTab(_ sender: Any?) {
        if isEditable, !hasMarkedText(), editorSelections.count > 1, !hasTextSelection {
            replaceEditorSelections { _ in "\t" }
            return
        }
        guard isEditable, !hasMarkedText(), hasTextSelection else {
            super.insertTab(sender)
            return
        }
        indentLines(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else {
            super.insertBacktab(sender)
            return
        }
        outdentLines(sender)
    }

    @objc func indentLines(_ sender: Any?) { shiftLineIndent(right: true) }
    @objc func outdentLines(_ sender: Any?) { shiftLineIndent(right: false) }

    private func shiftLineIndent(right: Bool) {
        guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
        let source = storage.mutableString
        let selections = editorSelections
        var starts = IndexSet()
        for selection in selections {
            var start = source.lineRange(for: NSRange(location: selection.location, length: 0)).location
            // When a selection ends at the start of a line, that line was not selected.
            let last = selection.location + max(0, selection.length - 1)
            repeat {
                starts.insert(start)
                start = NSMaxRange(source.lineRange(for: NSRange(location: start, length: 0)))
            } while start <= last && start < source.length
        }

        let edits: [LineEditing.Edit] = starts.compactMap { start in
            let indent = indentOfLine(at: start)
            if right {
                return LineEditing.Edit(range: NSRange(location: start, length: 0), text: indentUnit(matching: indent))
            }
            let spaces = indent.prefix(max(1, Settings.shared.tabSize)).prefix(while: { $0 == " " }).count
            let length = spaces + (indent.dropFirst(spaces).first == "\t"
                                   && spaces < Settings.shared.tabSize ? 1 : 0)
            guard length > 0 else { return nil }
            return LineEditing.Edit(range: NSRange(location: start, length: length), text: "")
        }
        guard !edits.isEmpty else { return }

        func shifted(_ offset: Int, includeInsertion: Bool) -> Int {
            var result = offset
            for edit in edits {
                let start = edit.range.location
                if start > offset { break }
                if start < offset || includeInsertion {
                    result += edit.text.utf16.count - min(edit.range.length, offset - start)
                }
            }
            return result
        }

        let newSelections = selections.map { selection in
            let start = shifted(selection.location, includeInsertion: selection.length == 0)
            let end = shifted(NSMaxRange(selection), includeInsertion: selection.length == 0)
            return NSRange(location: start, length: end - start)
        }
        applyEditorEdits(edits, selecting: newSelections)
    }

    /// The whitespace a new line inherits from the line at `location`: its own
    /// leading run of spaces and tabs, cut at the caret when the caret is still
    /// inside that run, so splitting an indent does not duplicate it.
    private func carriedIndent(at location: Int) -> String {
        let source = string as NSString
        let line = source.lineRange(for: NSRange(location: location, length: 0))
        var end = line.location
        let limit = min(NSMaxRange(line), source.length)
        while end < limit {
            let character = source.character(at: end)
            guard character == 0x20 || character == 0x09 else { break }
            end += 1
        }
        end = min(end, max(location, line.location))
        guard end > line.location else { return "" }
        return source.substring(with: NSRange(location: line.location,
                                              length: end - line.location))
    }

    /// Where the line at `location` stops carrying text, before whatever
    /// terminates it. Inserting here appends to the line rather than to the one
    /// below, and works the same on a final line with no terminator at all.
    private func endOfLineContent(at location: Int) -> Int {
        let source = string as NSString
        let line = source.lineRange(for: NSRange(location: location, length: 0))
        var end = NSMaxRange(line)
        if end > line.location, source.character(at: end - 1) == 0x0A { end -= 1 }
        if end > line.location, source.character(at: end - 1) == 0x0D { end -= 1 }
        return end
    }

    /// Whether source brackets pair while typing and indent on Return.
    ///
    /// Off for prose — a Markdown paragraph ending in a bracket is not opening
    /// a block — and for files with no language at all.
    var usesBracketIndent = true

    /// The characters that open a block, and what closes each of them.
    private static let brackets: [(open: Character, close: Character)] =
        [("{", "}"), ("[", "]"), ("(", ")")]

    private struct AutomaticCloser {
        let storage: ObjectIdentifier
        let character: Character
    }

    private static let automaticCloserAttribute = NSAttributedString.Key("PuzzleAutomaticCloser")

    // TextKit moves temporary attributes with the buffer. The marker belongs
    // to this storage, including when the layout manager moves to another tab.
    func markAutomaticCloser(_ character: Character, at location: Int) {
        guard let storage = textStorage, location >= 0, location < storage.length else { return }
        let marker = AutomaticCloser(storage: ObjectIdentifier(storage), character: character)
        layoutManager?.addTemporaryAttribute(Self.automaticCloserAttribute, value: marker,
                                             forCharacterRange: NSRange(location: location, length: 1))
    }

    /// Clear automatic-closer markers before switching or detaching storage on
    /// the shared layout manager so edits in another tab cannot shift them.
    func clearAutomaticClosers() {
        guard let storage = textStorage, storage.length > 0 else { return }
        layoutManager?.removeTemporaryAttribute(
            Self.automaticCloserAttribute,
            forCharacterRange: NSRange(location: 0, length: storage.length))
    }

    private func automaticCloser(at location: Int) -> Character? {
        guard let storage = textStorage, location >= 0, location < storage.length,
              let marker = layoutManager?.temporaryAttribute(Self.automaticCloserAttribute,
                  atCharacterIndex: location, effectiveRange: nil) as? AutomaticCloser,
              marker.storage == ObjectIdentifier(storage),
              let scalar = UnicodeScalar(storage.mutableString.character(at: location)),
              marker.character == Character(scalar) else { return nil }
        return marker.character
    }

    /// One level of indentation, in whatever the line is already written in: a
    /// tab where the indent is tabs, `tab_size` spaces otherwise.
    private func indentUnit(matching indent: String) -> String {
        indent.contains("\t") ? "\t" : String(repeating: " ", count: max(1, Settings.shared.tabSize))
    }

    /// The bracket the line opens with, reading back from `location` over any
    /// trailing whitespace. Nil when the line ends on anything else.
    private func openerEndingLine(before location: Int) -> Character? {
        guard usesBracketIndent else { return nil }
        let source = string as NSString
        let line = source.lineRange(for: NSRange(location: location, length: 0))
        var index = min(location, NSMaxRange(line))
        while index > line.location {
            let character = source.character(at: index - 1)
            guard character == 0x20 || character == 0x09 else { break }
            index -= 1
        }
        guard index > line.location,
              let scalar = UnicodeScalar(source.character(at: index - 1)) else { return nil }
        let previous = Character(scalar)
        return Self.brackets.first { $0.open == previous }?.open
    }

    /// True when `closer` is the next thing after `location`, give or take
    /// spaces: the caret is sitting between a pair.
    private func closerFollows(_ closer: Character, after location: Int) -> Bool {
        let source = string as NSString
        var index = location
        while index < source.length {
            let character = source.character(at: index)
            if character == 0x20 || character == 0x09 { index += 1; continue }
            guard let scalar = UnicodeScalar(character) else { return false }
            return Character(scalar) == closer
        }
        return false
    }

    /// Pair a typed opener at the caret. A manually typed closer still
    /// dedents an otherwise empty line, as it did before pairing.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let selection = selectedRange()
        if !hasMarkedText(), editorSelections.count > 1,
           replacementRange.location == NSNotFound || replacementRange == selection,
           let typed = (string as? String) ?? (string as? NSAttributedString)?.string {
            replaceEditorSelections { _ in typed }
            return
        }
        guard usesBracketIndent, isEditable, !hasMarkedText(), selection.length == 0,
              let typed = (string as? String) ?? (string as? NSAttributedString)?.string,
              typed.count == 1, let character = typed.first,
              let storage = textStorage else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let caret = min(selection.location, storage.length)
        let targetsCaret = replacementRange.location == NSNotFound || replacementRange == selection
        if targetsCaret, let pair = Self.brackets.first(where: { $0.open == character }) {
            let oldLength = storage.length
            breakUndoCoalescing()
            super.insertText(typed + String(pair.close), replacementRange: NSRange(location: caret, length: 0))
            if textStorage === storage, storage.length == oldLength + 2 {
                let marker = AutomaticCloser(storage: ObjectIdentifier(storage), character: pair.close)
                let closer = NSRange(location: caret + 1, length: 1)
                layoutManager?.addTemporaryAttribute(Self.automaticCloserAttribute, value: marker,
                                                     forCharacterRange: closer)
                setSelectedRange(NSRange(location: closer.location, length: 0))
            }
            breakUndoCoalescing()
            return
        }
        guard Self.brackets.contains(where: { $0.close == character }) else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        if targetsCaret, automaticCloser(at: caret) == character {
            layoutManager?.removeTemporaryAttribute(Self.automaticCloserAttribute,
                                                    forCharacterRange: NSRange(location: caret, length: 1))
            setSelectedRange(NSRange(location: caret + 1, length: 0))
            return
        }
        let source = storage.mutableString
        let line = source.lineRange(for: NSRange(location: caret, length: 0))
        let prefix = source.substring(with: NSRange(location: line.location,
                                                    length: caret - line.location))
        guard !prefix.isEmpty,
              prefix.allSatisfy({ $0 == " " || $0 == "\t" }) else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let unit = indentUnit(matching: prefix)
        guard prefix.hasSuffix(unit) else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let dedented = String(prefix.dropLast(unit.count))
        super.insertText(dedented + typed,
                         replacementRange: NSRange(location: line.location,
                                                   length: caret - line.location))
    }

    /// A new line inherits the indentation of the one it came from, and one
    /// level more when that line opened a block. Splitting a pair puts the
    /// closer on a line of its own, which is what every editor does:
    ///
    ///     if x {|}        →      if x {
    ///                                |
    ///                            }
    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() {
            super.insertNewline(sender)
            return
        }
        if editorSelections.count > 1 {
            let source = string as NSString
            replaceEditorSelections { range in
                let indent = carriedIndent(at: range.location)
                let unit = openerEndingLine(before: range.location) == nil ? "" : indentUnit(matching: indent)
                return LineEditing.newline(for: LineEditing.line(at: range.location, in: source), in: source)
                    + indent + unit
            }
            return
        }
        let caret = min(selectedRange().location, (string as NSString).length)
        let indent = carriedIndent(at: caret)
        guard let opener = openerEndingLine(before: caret) else {
            guard !indent.isEmpty else {
                super.insertNewline(sender)
                return
            }
            insertText("\n" + indent, replacementRange: selectedRange())
            return
        }
        let inner = indent + indentUnit(matching: indent)
        let closer = Self.brackets.first { $0.open == opener }!.close
        guard closerFollows(closer, after: caret) else {
            insertText("\n" + inner, replacementRange: selectedRange())
            return
        }
        // The closer goes to its own line at the outer indent, and the caret
        // stays on the empty line between them.
        let text = "\n" + inner + "\n" + indent
        let replaced = selectedRange()
        insertText(text, replacementRange: replaced)
        setSelectedRange(NSRange(location: replaced.location + 1 + (inner as NSString).length,
                                 length: 0))
        scrollRangeToVisible(selectedRange())
    }

    /// Shift-Return: open a line under the current one, indented like it, from
    /// anywhere on the line. No need to walk the caret to the end first.
    @discardableResult
    func insertLineBelow() -> Bool { insertLines(above: false) }

    @objc func insertLineAbove(_ sender: Any?) { insertLines(above: true) }

    @discardableResult
    private func insertLines(above: Bool) -> Bool {
        let source = string as NSString
        let locations = editorSelections.map { LineEditing.line(at: $0.location, in: source).location }
        var edits: [LineEditing.Edit] = []
        var carets: [Int: NSRange] = [:]
        var shift = 0
        for location in Set(locations).sorted() {
            let line = LineEditing.line(at: location, in: source)
            let newline = LineEditing.newline(for: line, in: source)
            let end = LineEditing.contentEnd(of: line, in: source)
            var indent = indentOfLine(at: location)
            if !above, openerEndingLine(before: end) != nil { indent += indentUnit(matching: indent) }
            let insertion = above ? location : end
            let text = above ? indent + newline : newline + indent
            let relativeCaret = (above ? indent : text).utf16.count
            carets[location] = NSRange(location: insertion + relativeCaret + shift, length: 0)
            let edit = LineEditing.Edit(range: NSRange(location: insertion, length: 0), text: text)
            edits.append(edit)
            shift += edit.delta
        }
        return applyEditorEdits(edits, selecting: locations.compactMap { carets[$0] })
    }

    /// Command-D: copy the caret's line — or every line the selection touches —
    /// underneath itself, leaving the caret in the same spot of the copy.
    @discardableResult
    func duplicateCurrentLine() -> Bool {
        editSelectedLines(.duplicate)
    }

    @objc func moveLinesUp(_ sender: Any?) { _ = editSelectedLines(.move(up: true)) }
    @objc func moveLinesDown(_ sender: Any?) { _ = editSelectedLines(.move(up: false)) }

    private func editSelectedLines(_ action: LineEditing.Action) -> Bool {
        let plan = LineEditing.plan(action, selections: editorSelections, source: string as NSString)
        return applyEditorEdits(plan.edits, selecting: plan.selections)
    }

    /// ⌘/'s comment for the language on screen. Nil for plain text, and then
    /// the command is unavailable.
    var commentSyntax: CommentToggle.Syntax?

    /// Comment the lines the selection touches, or uncomment them — see
    /// `CommentToggle` for the rule. One edit, so one ⌘Z takes it back.
    @objc func toggleComment(_ sender: Any?) {
        guard isEditable, let syntax = commentSyntax else {
            NSSound.beep()
            return
        }
        let source = string as NSString
        let selection = selectedRange()
        let start = min(selection.location, source.length)
        var end = min(NSMaxRange(selection), source.length)
        // Whole lines dragged over end at the start of the next one, which
        // is not part of what was chosen.
        if end > start, source.character(at: end - 1) == 0x0A { end -= 1 }
        let block = source.lineRange(for: NSRange(location: start, length: end - start))
        let original = source.substring(with: block)
        let edits = CommentToggle.edits(for: original, syntax: syntax)
        guard !edits.isEmpty else { return }
        let replacement = CommentToggle.apply(edits, to: original)
        guard shouldChangeText(in: block, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: block, with: replacement)
        didChangeText()
        // The selection keeps to the text it was on, whatever went in or out
        // in front of it.
        let isCaret = selection.length == 0
        let from = block.location
            + CommentToggle.map(selection.location - block.location, through: edits,
                                carryingAtPoint: isCaret)
        let to = isCaret ? from : block.location
            + CommentToggle.map(NSMaxRange(selection) - block.location, through: edits)
        setSelectedRange(NSRange(location: from, length: max(0, to - from)))
        refreshBracketMatches()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleComment(_:)) {
            return isEditable && commentSyntax != nil
        }
        switch item.action {
        case #selector(indentLines(_:)), #selector(outdentLines(_:)),
             #selector(moveLinesUp(_:)), #selector(moveLinesDown(_:)), #selector(insertLineAbove(_:)):
            return isEditable && !hasMarkedText()
        case #selector(selectNextOccurrence(_:)), #selector(addCursorAbove(_:)), #selector(addCursorBelow(_:)):
            return isEditable && !hasMarkedText()
        case #selector(foldAllCodeBlocks(_:)), #selector(foldCodeBlocksAtLevel(_:)):
            return diffLineNumbers.isEmpty && !codeBlocks.isEmpty
        case #selector(unfoldAllCodeBlocks(_:)):
            return foldingManager?.foldedBlockIdentities.isEmpty == false
        case #selector(splitRightAction):
            return canSplitRight?() ?? false
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    override func deleteBackward(_ sender: Any?) {
        if !additionalSelections.isEmpty, !hasMarkedText() {
            deleteAtEditorSelections(backward: true)
            return
        }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if !additionalSelections.isEmpty, !hasMarkedText() {
            deleteAtEditorSelections(backward: false)
            return
        }
        super.deleteForward(sender)
    }

    private func indentOfLine(at location: Int) -> String {
        carriedIndent(at: endOfLineContent(at: location))
    }

    private func innermostBlock(at location: Int) -> CodeBlock? {
        codeBlocks
            .filter { NSLocationInRange(location, $0.fullRange) }
            .max { $0.depth < $1.depth }
    }

    /// Keep the caret rect consistent when AppKit asks for it.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(rect.insetBy(dx: -1, dy: -2), avoidAdditionalLayout: flag)
    }

    // MARK: - Reading aids

    /// Line numbers, for which rows the stripes go on, from the document's
    /// index — counting newlines here would walk the file on every draw.
    var lineIndexProvider: (() -> LineIndex?)?

    /// The file's indent step, kept for the text it was worked out from.
    private var indentUnitCache: (storage: ObjectIdentifier, length: Int, unit: Int)?

    /// What the last background draw put down, for the tests.
    private(set) var drawnReadingAidsForTesting = (stripes: [NSRect](), guides: [NSRect](),
                                                   dots: [NSRect]())
    private(set) var drawnActiveIndentGuidesForTesting: [NSRect] = []

    /// The code rows a draw of `rect` covers, numbered from the document's
    /// index — or nil where the reading aids are not drawn: rendered
    /// Markdown, whose lines are prose of many heights, and diffs, whose
    /// lines carry bands of their own.
    private func readingAidRows(in rect: NSRect)
        -> (text: NSString, index: LineIndex, rows: [(row: NSRect, line: Int, startsLine: Bool)])? {
        guard diffBands.isEmpty,
              let layoutManager, let container = textContainer else { return nil }
        let text = string as NSString
        guard text.length > 0 else { return nil }
        let origin = textContainerOrigin
        let glyphs = layoutManager.glyphRange(
            forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        guard glyphs.length > 0 else { return nil }
        let index = lineIndexProvider?() ?? LineIndex(text)
        var rows: [(row: NSRect, line: Int, startsLine: Bool)] = []
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, glyphRange, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphRange,
                                                          actualGlyphRange: nil)
            let line = index.line(at: characters.location)
            rows.append((fragment.offsetBy(dx: origin.x, dy: origin.y), line,
                         characters.location == index.start(ofLine: line)))
        }
        return (text, index, rows)
    }

    /// Every other code line on a faint band, as settings.json asks — under
    /// everything, the active line's band and the selection included.
    private func drawZebraStripes(in rect: NSRect) {
        drawnReadingAidsForTesting.stripes = []
        guard Settings.shared.zebraStripes, let aid = readingAidRows(in: rect) else { return }
        Theme.stripedRow.setFill()
        for (row, line, _) in aid.rows where line % 2 == 0 {
            let band = NSRect(x: bounds.minX, y: row.minY, width: bounds.width, height: row.height)
            band.fill()
            drawnReadingAidsForTesting.stripes.append(band)
        }
    }

    /// The leading indentation marked with guides or dots, as settings.json
    /// asks, on each line's first row.
    private func drawIndentMarkers(in rect: NSRect) {
        drawnReadingAidsForTesting.guides = []
        drawnReadingAidsForTesting.dots = []
        drawnActiveIndentGuidesForTesting = []
        let settings = Settings.shared
        let markers = settings.indentMarkers
        guard markers != .none, let container = textContainer,
              let aid = readingAidRows(in: rect) else { return }
        let (text, index) = (aid.text, aid.index)
        let tabSize = settings.tabSize
        let unit = indentUnit(of: text, tabSize: tabSize)
        let column = Theme.characterWidth()
        let left = textContainerOrigin.x + container.lineFragmentPadding
        let dotSize = max(1.5, (column * 0.22).rounded())
        // The active pair's line takes the place of its column's guide along
        // the rows it runs down.
        let replaced: (x: CGFloat, top: CGFloat, bottom: CGFloat)? = markers == .guides
            && settings.bracketMatchStyle == .guide
            ? activeScope().flatMap { scope in
                guard let x = scope.replacedGuideX, let o = scope.geometry.openingRing,
                      let c = scope.geometry.closingRing else { return nil }
                return (x, o.maxY, c.maxY)
            } : nil
        let activeGuide = markers == .guides && settings.bracketMatchStyle == .background
            ? activeIndentGuide(in: index) : nil
        let ordinaryInk = markers == .guides ? Theme.indentGuide : Theme.gutter.withAlphaComponent(0.8)
        ordinaryInk.setFill()
        for (row, line, startsLine) in aid.rows where startsLine {
            let lead = Self.leadingColumns(of: text, line: line, index: index, tabSize: tabSize)
            switch markers {
            case .guides:
                // A blank line inside a block keeps the block's guides; one
                // between blocks takes the shallower of its neighbours, so a
                // guide stops where its block does.
                let indent = lead ?? min(
                    Self.neighbourIndent(of: text, from: line, step: -1, index: index, tabSize: tabSize),
                    Self.neighbourIndent(of: text, from: line, step: 1, index: index, tabSize: tabSize))
                var level = 0
                while level * unit < indent {
                    let mark = NSRect(x: indentGuideX(columns: level * unit), y: row.minY,
                                      width: 1, height: row.height)
                    if let replaced, mark.minX == replaced.x,
                       mark.midY > replaced.top, mark.midY < replaced.bottom {
                        level += 1
                        continue
                    }
                    // Blended: a plain fill copies the translucent colour in,
                    // and the stripe or band under it showed through as the
                    // code area's colour instead.
                    if let activeGuide, level * unit == activeGuide.column, activeGuide.lines.contains(line) {
                        Theme.activeIndentGuide.setFill()
                        mark.fill(using: .sourceOver)
                        ordinaryInk.setFill()
                        drawnActiveIndentGuidesForTesting.append(mark)
                    } else {
                        mark.fill(using: .sourceOver)
                    }
                    drawnReadingAidsForTesting.guides.append(mark)
                    level += 1
                }
            case .dots:
                guard let lead, lead > 0 else { continue }
                for position in 0..<lead {
                    let centre = left + (CGFloat(position) + 0.5) * column
                    let mark = NSRect(x: centre - dotSize / 2, y: row.midY - dotSize / 2,
                                      width: dotSize, height: dotSize)
                    NSBezierPath(ovalIn: mark).fill()
                    drawnReadingAidsForTesting.dots.append(mark)
                }
            case .none:
                break
            }
        }
    }

    private func activeIndentGuide(in index: LineIndex) -> (column: Int, lines: Range<Int>)? {
        let endpoints = scopeEndpoints
        guard endpoints.count == 2 else { return nil }
        let start = endpoints[0].location
        let end = endpoints[1].location
        let firstBodyLine = index.line(at: start) + 1
        let closingLine = index.line(at: end)
        guard firstBodyLine < closingLine else { return nil }
        let column = min(leadingColumns(ofLineAt: start), leadingColumns(ofLineAt: end))
        return (column, firstBodyLine..<closingLine)
    }

    /// Where the 1pt indent guide for that much indentation stands.
    ///
    /// Ordinary guides and scope outlines use the caret center for their
    /// indentation column. A scope replaces the guide in that column.
    func indentGuideX(columns: Int) -> CGFloat {
        Self.guideX(beforeCharacterAt: indentColumnX(columns: columns))
    }

    /// The left edge of the 1pt guide centered on the caret before `x`.
    static func guideX(beforeCharacterAt x: CGFloat) -> CGFloat {
        caretCenterX(at: x) - 0.5
    }

    /// Where a character that much indentation in starts.
    func indentColumnX(columns: Int) -> CGFloat {
        textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0)
            + CGFloat(columns) * Theme.characterWidth()
    }

    /// Columns of leading whitespace on a 1-based line, a tab reaching the
    /// next tab stop; nil for a line that is only whitespace.
    static func leadingColumns(of text: NSString, line: Int, index: LineIndex,
                               tabSize: Int) -> Int? {
        var location = index.start(ofLine: line)
        var columns = 0
        while location < text.length {
            switch text.character(at: location) {
            case 0x20: columns += 1
            case 0x09: columns += tabSize - columns % max(1, tabSize)
            case 0x0A, 0x0D: return nil
            default: return columns
            }
            location += 1
        }
        return nil
    }

    /// The indentation of the nearest line with text above or below.
    private static func neighbourIndent(of text: NSString, from line: Int, step: Int,
                                        index: LineIndex, tabSize: Int) -> Int {
        var other = line + step
        var looked = 0
        // Bounded: a run of blank lines longer than this draws no guides.
        while other >= 1, other <= index.lineCount, looked < 200 {
            if let lead = leadingColumns(of: text, line: other, index: index, tabSize: tabSize) {
                return lead
            }
            other += step
            looked += 1
        }
        return 0
    }

    /// The step the file indents by: the rise taken most often from one line
    /// with text to the next, over its first thousand lines — continuation
    /// lines aligned under a bracket rise by odd amounts, but less often.
    /// The setting's tab size when nothing in the file is indented.
    private func indentUnit(of text: NSString, tabSize: Int) -> Int {
        let key = (ObjectIdentifier(textStorage ?? NSTextStorage()), text.length)
        if let cached = indentUnitCache, cached.storage == key.0, cached.length == key.1 {
            return cached.unit
        }
        let unit = Self.indentUnit(of: text, tabSize: tabSize)
        indentUnitCache = (key.0, key.1, unit)
        return unit
    }

    static func indentUnit(of text: NSString, tabSize: Int, sampleLines: Int = 1000) -> Int {
        var rises: [Int: Int] = [:]
        var previous: Int?
        var location = 0
        var lines = 0
        while location < text.length, lines < sampleLines {
            let range = text.lineRange(for: NSRange(location: location, length: 0))
            var columns = 0
            var blank = true
            var cursor = range.location
            scan: while cursor < NSMaxRange(range) {
                switch text.character(at: cursor) {
                case 0x20: columns += 1
                case 0x09: columns += tabSize - columns % max(1, tabSize)
                case 0x0A, 0x0D: break scan
                default:
                    blank = false
                    break scan
                }
                cursor += 1
            }
            if !blank {
                if let previous, columns > previous { rises[columns - previous, default: 0] += 1 }
                previous = columns
            }
            location = NSMaxRange(range)
            lines += 1
        }
        let step = rises.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
        return min(max(step ?? tabSize, 1), 16)
    }

    // MARK: - The active pair: its ends tinted, its line drawn

    /// Where the ends' tint goes: around each end's glyphs and the whole
    /// height of its line, row by row — an opening tag whose attributes run
    /// over several lines is tinted on each, from its first character, not
    /// from the indentation before it.
    func scopeEndTintRects() -> [NSRect] {
        activeScope()?.tints ?? []
    }

    /// One end's rows as tinted, before the line has a say.
    private func scopeEndRows(_ range: NSRange) -> [NSRect] {
        guard let layoutManager, let container = textContainer else { return [] }
        let text = string as NSString
        let origin = textContainerOrigin
        var rects: [NSRect] = []
        if range.length > 0, NSMaxRange(range) <= text.length,
           foldingManager?.isCharacterHidden(at: range.location) != true {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, rowGlyphs, _ in
                var part = layoutManager.characterRange(
                    forGlyphRange: NSIntersectionRange(rowGlyphs, glyphs), actualGlyphRange: nil)
                while part.length > 0,
                      let c = UnicodeScalar(text.character(at: part.location)),
                      CharacterSet.whitespacesAndNewlines.contains(c) {
                    part = NSRange(location: part.location + 1, length: part.length - 1)
                }
                while part.length > 0,
                      let c = UnicodeScalar(text.character(at: NSMaxRange(part) - 1)),
                      CharacterSet.whitespacesAndNewlines.contains(c) {
                    part.length -= 1
                }
                guard part.length > 0 else { return }
                let raw = layoutManager.boundingRect(
                    forGlyphRange: layoutManager.glyphRange(forCharacterRange: part,
                                                            actualCharacterRange: nil),
                    in: container)
                let left = Self.caretCenterX(at: raw.minX + origin.x)
                let right = Self.caretCenterX(at: raw.maxX + origin.x)
                let stroke = BracketScopeGeometry.lineWidth
                rects.append(NSRect(x: left - stroke / 2, y: fragment.minY + origin.y,
                                    width: right - left + stroke, height: fragment.height))
            }
        }
        return rects
    }

    private(set) var drawnScopeTintsForTesting: [NSRect] = []
    private(set) var drawnScopeTintColoursForTesting: [NSColor] = []

    private var scopeEndpoints: [NSRange] {
        activeJSXTagMatch.map { [$0.openingAngleRange, $0.closingTerminatorRange] } ?? bracketMatchRanges
    }

    func matchingBracketDestination() -> Int? {
        refreshBracketMatches()
        let endpoints = scopeEndpoints
        guard endpoints.count == 2 else { return nil }
        let first = endpoints[0]
        let caret = selectedRange().location
        return (caret == first.location || caret == NSMaxRange(first)) ? endpoints[1].location : first.location
    }

    /// Use the enclosing rect for row height and position. Its width can
    /// include space reserved for a fold label after the last visible glyph.
    private func scopeBackgroundRects() -> [NSRect] {
        let endpoints = scopeEndpoints
        guard !endpoints.isEmpty, let layoutManager, let container = textContainer,
              let storage = textStorage else { return [] }
        let origin = textContainerOrigin
        var rects: [NSRect] = []
        for range in endpoints where NSMaxRange(range) <= storage.length
            && foldingManager?.isCharacterHidden(at: range.location) != true {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length == 1 else { continue }
            let glyph = layoutManager.cgGlyph(at: glyphs.location)
            let glyphFont = storage.attribute(.font, at: range.location, effectiveRange: nil)
                as? NSFont ?? font ?? Theme.editorFont()
            let advance = glyphFont.advancement(forCGGlyph: glyph).width
            guard advance > 0 else { continue }
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphs,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { rect, _ in
                var cell = rect.offsetBy(dx: origin.x, dy: origin.y)
                cell.size.width = min(rect.width, advance)
                rects.append(cell)
            }
        }
        return rects
    }

    /// A light wash behind both ends, so the pair is found at a glance —
    /// under the text, over the active line's band. Each is the line's own
    /// colour where it stands.
    private func drawScopeEndTint() {
        let settings = Settings.shared
        if settings.bracketMatchStyle == .background {
            let tints = scopeBackgroundRects()
            drawnScopeTintsForTesting = tints
            drawnScopeTintColoursForTesting = []
            guard !tints.isEmpty else { return }
            let color = Theme.hex(settings.bracketMatchBackground)
            drawnScopeTintColoursForTesting = Array(repeating: color, count: tints.count)
            color.setFill()
            for rect in tints { rect.fill() }
            return
        }
        guard settings.bracketMatchStyle == .guide,
              let scope = activeScope(), !scope.tints.isEmpty,
              let start = Theme.matchLineStart.usingColorSpace(.sRGB),
              let end = Theme.matchLineEnd.usingColorSpace(.sRGB) else {
            drawnScopeTintsForTesting = []
            drawnScopeTintColoursForTesting = []
            return
        }
        let colours = scope.tints.map { tint in
            start.blended(withFraction: scope.geometry.colourFraction(
                at: NSPoint(x: tint.midX, y: tint.midY)), of: end) ?? start
        }
        drawnScopeTintsForTesting = scope.tints
        drawnScopeTintColoursForTesting = colours
        for (rect, colour) in zip(scope.tints, colours) {
            colour.withAlphaComponent(0.14).setFill()
            let round = min(BracketScopeGeometry.tintCornerRadius, rect.width / 2, rect.height / 2)
            NSBezierPath(roundedRect: rect, xRadius: round, yRadius: round).fill()
        }
    }

    /// The active pair's line: solid, and coloured from the palette's first
    /// line hue at its opening end to its second at its closing one. A
    /// gradient layer over the text, shown only through the line's shape.
    private var scopeLine: ScopeLineOverlay?
    private var scopeLineScrollObserver: NSObjectProtocol?
    private var scopeLineMotionObserver: NSObjectProtocol?
    private var scopeLineSyncScheduled = false
    /// Text positions identify the active scope; viewport and font geometry
    /// do not. Relaying out the same scope must not restart its pen stroke.
    private struct ScopeLineIdentity: Equatable {
        let storage: ObjectIdentifier
        let brackets: [NSRange]
        let tag: JSXTagMatch?
    }
    private var scopeLineIdentity: ScopeLineIdentity?
    private struct ScopeLineDrawing: Equatable {
        let geometry: BracketScopeGeometry
        let viewport: NSRect
        let start: CGColor
        let end: CGColor
    }
    private var scopeLineDrawing: ScopeLineDrawing?
    private var scopeLineStorage: ObjectIdentifier?
    private var scopeLineTextLength = 0
    var scopeLineReduceMotionForTesting: Bool? {
        didSet { syncScopeLine() }
    }

    /// One sync for however many draws ask for it, after the draw: views are
    /// not to be added or moved while one is being drawn.
    private func scheduleScopeLineSync() {
        guard !scopeLineSyncScheduled else { return }
        scopeLineSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scopeLineSyncScheduled = false
            self.syncScopeLine()
        }
    }

    private func syncScopeLine() {
        let storage = textStorage.map(ObjectIdentifier.init)
        let length = textStorage?.length ?? 0
        let edited = storage == scopeLineStorage && length != scopeLineTextLength
        let identity = storage.flatMap { storage -> ScopeLineIdentity? in
            guard bracketMatchRanges.count == 2 || activeJSXTagMatch != nil else { return nil }
            return ScopeLineIdentity(storage: storage, brackets: bracketMatchRanges,
                                     tag: activeJSXTagMatch)
        }
        let changed = identity != scopeLineIdentity
        scopeLineIdentity = identity
        scopeLineStorage = storage
        scopeLineTextLength = length
        guard Settings.shared.bracketMatchStyle == .guide,
              window != nil, identity != nil, let geometry = activeScopeGeometry() else {
            scopeLine?.finishDrawing()
            scopeLine?.isHidden = true
            return
        }
        let overlay: ScopeLineOverlay
        if let existing = scopeLine {
            overlay = existing
        } else {
            overlay = ScopeLineOverlay(frame: bounds)
            overlay.autoresizingMask = [.width, .height]
            addSubview(overlay)
            scopeLine = overlay
        }
        if overlay.frame != bounds { overlay.frame = bounds }
        overlay.isHidden = false
        let drawing = ScopeLineDrawing(geometry: geometry, viewport: visibleRect,
                                       start: Theme.matchLineStart.cgColor, end: Theme.matchLineEnd.cgColor)
        if drawing != scopeLineDrawing {
            scopeLineDrawing = drawing
            updateScopeLine(overlay, drawing: drawing)
        }
        let reduceMotion = scopeLineReduceMotionForTesting
            ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if changed {
            overlay.reveal(animated: window?.isVisible == true && !reduceMotion && !edited)
        } else if reduceMotion || edited || window?.isVisible != true {
            overlay.finishDrawing()
        }
    }

    private func updateScopeLine(_ overlay: ScopeLineOverlay, drawing: ScopeLineDrawing) {
        let path = drawing.geometry.path
        // Only what is near the screen is given to the layer: a scope can run
        // for thousands of lines, and a layer that tall is not one to make.
        let viewport = drawing.viewport
        let near = viewport.insetBy(dx: -viewport.width, dy: -viewport.height)
        let clipped = path.boundingBoxOfPath.insetBy(dx: -2, dy: -2).intersection(near)
        let frame = clipped.isNull ? .zero : clipped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let gradient = overlay.gradient
        gradient.frame = frame
        overlay.shape.frame = gradient.bounds
        var shift = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
        overlay.shape.path = path.copy(using: &shift)
        gradient.colors = [drawing.start, drawing.end]
        // The colour runs over the whole line, not just the part near the
        // screen: the layer's own ends are not the line's.
        let axis = drawing.geometry.colourAxis
        func unit(_ value: CGFloat, _ origin: CGFloat, _ length: CGFloat) -> CGFloat {
            length > 0 ? (value - origin) / length : 0
        }
        if axis.vertical {
            gradient.startPoint = CGPoint(x: 0.5, y: unit(axis.from, frame.minY, frame.height))
            gradient.endPoint = CGPoint(x: 0.5, y: unit(axis.to, frame.minY, frame.height))
        } else {
            gradient.startPoint = CGPoint(x: unit(axis.from, frame.minX, frame.width), y: 0.5)
            gradient.endPoint = CGPoint(x: unit(axis.to, frame.minX, frame.width), y: 0.5)
        }
        CATransaction.commit()
    }

    var scopeLineDrawingAnimationForTesting: CABasicAnimation? {
        syncScopeLine()
        return scopeLine?.shape.animation(forKey: ScopeLineOverlay.drawingAnimationKey) as? CABasicAnimation
    }
    var scopeLineDrawingProgressForTesting: CGFloat {
        syncScopeLine()
        guard let shape = scopeLine?.shape else { return 1 }
        return (shape.presentation() ?? shape).strokeEnd
    }

    /// The line as it stands, for the tests: whether it shows, its path in the
    /// text view's coordinates, how many of its turns are curves and whether
    /// its ends are round, and its colours and where they run from and to.
    var scopeLineForTesting: (visible: Bool, path: CGRect, curves: Int, roundEnds: Bool,
                              colours: [CGColor], from: CGPoint, to: CGPoint) {
        syncScopeLine()
        guard let overlay = scopeLine, !overlay.isHidden, let path = overlay.shape.path else {
            return (false, .zero, 0, false, [], .zero, .zero)
        }
        let frame = overlay.gradient.frame
        let box = path.boundingBoxOfPath.offsetBy(dx: frame.minX, dy: frame.minY)
        var curves = 0
        path.applyWithBlock { element in
            if element.pointee.type == .addCurveToPoint || element.pointee.type == .addQuadCurveToPoint {
                curves += 1
            }
        }
        func point(_ unit: CGPoint) -> CGPoint {
            CGPoint(x: frame.minX + unit.x * frame.width, y: frame.minY + unit.y * frame.height)
        }
        return (true, box, curves, overlay.shape.lineCap == .round && overlay.shape.lineJoin == .round,
                (overlay.gradient.colors as? [CGColor]) ?? [],
                point(overlay.gradient.startPoint), point(overlay.gradient.endPoint))
    }
}

/// Holds the active pair's line over the text. It takes no clicks: they go
/// through to the text under it.
private final class ScopeLineOverlay: NSView {
    static let drawingAnimationKey = "scopeLineDrawing"
    let gradient = CAGradientLayer()
    /// The line's shape: the gradient shows only where it is stroked.
    let shape = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Round ends; the path rounds its own corners.
        shape.fillColor = nil
        shape.strokeColor = NSColor.black.cgColor
        shape.lineWidth = BracketScopeGeometry.lineWidth
        shape.lineCap = .round
        shape.lineJoin = .round
        shape.actions = ["strokeEnd": NSNull()]
        gradient.mask = shape
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// One continuous path, drawn by Core Animation without repainting text
    /// or laying out glyphs on each frame. A new scope replaces the old stroke.
    func reveal(animated: Bool) {
        finishDrawing()
        guard animated else { return }
        let drawing = CABasicAnimation(keyPath: "strokeEnd")
        drawing.fromValue = 0
        drawing.toValue = 1
        drawing.duration = 0.8
        drawing.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.75, 0.25, 1)
        drawing.beginTime = shape.convertTime(CACurrentMediaTime(), from: nil)
        shape.add(drawing, forKey: Self.drawingAnimationKey)
    }

    func finishDrawing() {
        shape.strokeEnd = 1
        shape.removeAnimation(forKey: Self.drawingAnimationKey)
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

