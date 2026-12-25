import AppKit

/// Interactive history detail popover styled identically to `GitChangePopover`:
/// raised surface, subtle top/bottom/trailing edges, and a left accent stripe,
/// hosted inside a non-activating `UnfoldingPopoverPanel`. Moving the pointer
/// into the popover keeps it open, and clicking any left-side field label copies
/// its right-side value to the clipboard.
final class CommitDetailView: NSView, NSViewToolTipOwner {
    struct Field {
        let label: String
        let value: String
    }

    static func fields(for commit: GitService.Commit, pending: Bool) -> [Field] {
        var fields: [Field] = []
        func append(_ label: String, _ value: String) {
            if !value.isEmpty { fields.append(Field(label: label, value: value)) }
        }
        append("Message", commit.subject)
        append("Commit ID", commit.graphID)
        append("Author", commit.author)
        append("Email", commit.email)
        append("Date", commit.absoluteDate)
        let refs = commit.refDecorations
        append("Branches", refs.filter { $0.kind != .tag }.map(\.name).joined(separator: ", "))
        append("Tags", refs.filter { $0.kind == .tag }.map(\.name).joined(separator: ", "))
        if pending { append("Status", "Not pushed") }
        return fields
    }

    let accent: NSColor
    var onPointerEntered: (() -> Void)?
    var onPointerExited: (() -> Void)?
    var onCopy: (String) -> Void = { value in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private struct Line {
        let label: String
        let rawValue: String
        let text: NSAttributedString
        let band: NSRect
        let name: NSRect
        let labelHit: NSRect
        let value: NSRect
    }

    private var lines: [Line] = []
    private var tracking: NSTrackingArea?
    private var hoveredLabelIndex: Int?
    private var pressedLabelIndex: Int?
    private var copiedLabelIndex: Int?
    private var copiedResetWork: DispatchWorkItem?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    deinit {
        copiedResetWork?.cancel()
        copiedResetWork = nil
    }

    init(fields: [Field], width: CGFloat, maxHeight: CGFloat, accent: NSColor = Theme.cursor) {
        self.accent = accent
        super.init(frame: .zero)
        clipsToBounds = true
        let contentX = GitChangeSurfaceView.accentWidth
        let contentWidth = max(1, width - contentX - 1)
        let labelFont = Theme.uiFont(9.5)
        let valueFont = Theme.uiFont(11)
        let copiedWidth = ceil(("Copied" as NSString).size(withAttributes: [.font: labelFont]).width)
        let labelWidth = ceil(max(copiedWidth, fields.map {
            ($0.label as NSString).size(withAttributes: [.font: labelFont]).width
        }.max() ?? 0)) + 4
        let labelX = contentX + 8
        let valueX = labelX + labelWidth + 12
        let valueWidth = max(1, contentX + contentWidth - valueX - 8)
        let pitch = max(Theme.treeRowHeight(), ceil(SidebarCellDrawing.lineHeight(for: valueFont)) + 4)
        var y: CGFloat = 1
        let maxContentHeight = max(pitch, maxHeight - 2)
        for (index, field) in fields.enumerated() {
            let content = NSAttributedString(string: field.value, attributes: [
                .font: valueFont,
                .foregroundColor: field.label == "Status" ? Theme.cursor : Theme.foreground,
            ])
            let natural = ceil(content.boundingRect(
                with: NSSize(width: valueWidth, height: maxContentHeight),
                options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
            // Reserve one line for each remaining field when a message wraps.
            let limit = max(pitch, maxContentHeight - (y - 1) - CGFloat(fields.count - index - 1) * pitch)
            let height = min(limit, max(pitch, natural + 8))
            let band = NSRect(x: contentX, y: y, width: contentWidth, height: height)
            let name = NSRect(x: labelX, y: y, width: labelWidth, height: pitch)
            let hitHeight = max(16, pitch - 4)
            let labelHit = NSRect(x: contentX + 4,
                                  y: y + floor((pitch - hitHeight) / 2),
                                  width: labelWidth + 8,
                                  height: hitHeight)
            let value = NSRect(x: valueX, y: y + floor((height - min(natural, height - 4)) / 2),
                               width: valueWidth, height: min(natural, height - 4))
            lines.append(Line(label: field.label, rawValue: field.value, text: content,
                              band: band, name: name, labelHit: labelHit, value: value))
            y += height
        }
        frame.size = NSSize(width: width, height: min(y + 1, maxHeight))
        for line in lines {
            addToolTip(line.labelHit, owner: self, userData: nil)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(fields.map { $0.label + " " + $0.value }.joined(separator: "\n"))
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func labelIndex(at point: NSPoint) -> Int? {
        lines.indices.first { lines[$0].labelHit.contains(point) }
    }

    private func setHoveredLabel(_ next: Int?) {
        guard hoveredLabelIndex != next else { return }
        hoveredLabelIndex = next
        needsDisplay = true
    }

    private func resetInteractionState() {
        copiedResetWork?.cancel()
        copiedResetWork = nil
        let hadCursor = hoveredLabelIndex != nil || pressedLabelIndex != nil
        let changed = hadCursor || copiedLabelIndex != nil
        hoveredLabelIndex = nil
        pressedLabelIndex = nil
        copiedLabelIndex = nil
        if hadCursor { NSCursor.arrow.set() }
        if changed { needsDisplay = true }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
                      .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if labelIndex(at: pt) != nil {
            PointerCursor.enter()
        } else {
            PointerCursor.leave(self, event: event)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointerEntered?()
        let pt = convert(event.locationInWindow, from: nil)
        let idx = labelIndex(at: pt)
        setHoveredLabel(idx)
        if idx != nil { PointerCursor.enter() }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let pt = convert(event.locationInWindow, from: nil)
        let idx = labelIndex(at: pt)
        setHoveredLabel(idx)
        if idx != nil {
            PointerCursor.enter()
        } else {
            PointerCursor.leave(self, event: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pressedLabelIndex = nil
        setHoveredLabel(nil)
        PointerCursor.leave(self, event: event)
        onPointerExited?()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        pressedLabelIndex = labelIndex(at: pt)
        if pressedLabelIndex != nil { needsDisplay = true }
    }

    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        let pt = convert(event.locationInWindow, from: nil)
        let idx = labelIndex(at: pt)
        setHoveredLabel(idx)
        if idx != nil {
            PointerCursor.enter()
        } else {
            PointerCursor.leave(self, event: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = pressedLabelIndex
        pressedLabelIndex = nil
        let pt = convert(event.locationInWindow, from: nil)
        let current = labelIndex(at: pt)
        setHoveredLabel(current)
        if current != nil {
            PointerCursor.enter()
        } else {
            PointerCursor.leave(self, event: event)
        }
        if let pressed, current == pressed, lines.indices.contains(pressed) {
            copyField(at: pressed)
        }
        needsDisplay = true
    }

    private func copyField(at index: Int) {
        guard lines.indices.contains(index) else { return }
        onCopy(lines[index].rawValue)
        copiedResetWork?.cancel()
        copiedLabelIndex = index
        needsDisplay = true
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.copiedResetWork = nil
            if self.copiedLabelIndex == index {
                self.copiedLabelIndex = nil
                self.needsDisplay = true
            }
        }
        copiedResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    override func viewDidHide() {
        super.viewDidHide()
        resetInteractionState()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { resetInteractionState() }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
              point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let idx = labelIndex(at: point), lines.indices.contains(idx) else { return "" }
        return "Copy \(lines[idx].label)"
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.raisedSurface.setFill()
        bounds.fill()
        let stripe = Theme.foreground.withAlphaComponent(Theme.palette.isDark ? 0.035 : 0.025)
        for (index, line) in lines.enumerated() {
            if !index.isMultiple(of: 2) {
                stripe.setFill()
                line.band.fill()
            }
            let isCopied = copiedLabelIndex == index
            let isPressed = pressedLabelIndex == index
            let isHovered = hoveredLabelIndex == index
            if isCopied {
                Theme.cursor.withAlphaComponent(Theme.palette.isDark ? 0.22 : 0.16).setFill()
                Theme.rowHighlightPath(in: line.labelHit).fill()
            } else if isPressed {
                Theme.foreground.withAlphaComponent(Theme.palette.isDark ? 0.20 : 0.16).setFill()
                Theme.rowHighlightPath(in: line.labelHit).fill()
            } else if isHovered {
                Theme.foreground.withAlphaComponent(Theme.palette.isDark ? 0.14 : 0.10).setFill()
                Theme.rowHighlightPath(in: line.labelHit).fill()
            }
            let baseline = SidebarCellDrawing.centeredBaseline(for: Theme.uiFont(11), in: line.name)
            let labelText = isCopied ? "Copied" : line.label
            let labelColor: NSColor = isCopied ? Theme.cursor
                : ((isHovered || isPressed) ? Theme.foreground : Theme.dimText)
            SidebarCellDrawing.text(labelText, font: Theme.uiFont(9.5), color: labelColor,
                                    baseline: baseline, in: line.name)
            line.text.draw(with: line.value, options: [.usesLineFragmentOrigin, .usesFontLeading,
                                                        .truncatesLastVisibleLine])
        }
        accent.setFill()
        NSRect(x: 0, y: 0, width: GitChangeSurfaceView.accentWidth, height: bounds.height).fill()
        Theme.raisedEdge.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    // MARK: - Testing surface
    var hoveredLabelIndexForTesting: Int? { hoveredLabelIndex }
    var copiedLabelIndexForTesting: Int? { copiedLabelIndex }
    func labelRectForTesting(at index: Int) -> NSRect {
        lines.indices.contains(index) ? lines[index].labelHit : .zero
    }
    func valueRectForTesting(at index: Int) -> NSRect {
        lines.indices.contains(index) ? lines[index].value : .zero
    }
    func hoverLabelForTesting(at index: Int?) { setHoveredLabel(index) }
    func clickLabelForTesting(at index: Int) { copyField(at: index) }
}
