import AppKit

/// A read-only history hint styled identically to `GitChangePopover`: raised
/// surface, subtle top/bottom/trailing edges, and a left accent stripe, hosted
/// inside a non-activating click-through `UnfoldingPopoverPanel`.
final class CommitDetailView: NSView {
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

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(fields: [Field], width: CGFloat, maxHeight: CGFloat, accent: NSColor = Theme.cursor) {
        self.accent = accent
        super.init(frame: .zero)
        clipsToBounds = true
        let contentX = GitChangeSurfaceView.accentWidth
        let contentWidth = max(1, width - contentX - 1)
        let labelFont = Theme.uiFont(9.5)
        let valueFont = Theme.uiFont(11)
        let labelWidth = ceil(fields.map {
            ($0.label as NSString).size(withAttributes: [.font: labelFont]).width
        }.max() ?? 0) + 4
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
            let value = NSRect(x: valueX, y: y + floor((height - min(natural, height - 4)) / 2),
                               width: valueWidth, height: min(natural, height - 4))
            lines.append((field.label, content, band, name, value))
            y += height
        }
        frame.size = NSSize(width: width, height: min(y + 1, maxHeight))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(fields.map { $0.label + " " + $0.value }.joined(separator: "\n"))
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private var lines: [(label: String, text: NSAttributedString, band: NSRect,
                         name: NSRect, value: NSRect)] = []

    override func draw(_ dirtyRect: NSRect) {
        Theme.raisedSurface.setFill()
        bounds.fill()
        let stripe = Theme.foreground.withAlphaComponent(Theme.palette.isDark ? 0.035 : 0.025)
        for (index, line) in lines.enumerated() {
            if !index.isMultiple(of: 2) {
                stripe.setFill()
                line.band.fill()
            }
            let baseline = SidebarCellDrawing.centeredBaseline(for: Theme.uiFont(11), in: line.name)
            SidebarCellDrawing.text(line.label, font: Theme.uiFont(9.5), color: Theme.dimText,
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
}
