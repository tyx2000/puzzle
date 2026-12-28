import AppKit

/// Lightweight, strictly read-only Markdown viewer.
/// Renders parsed CommonMark/GFM blocks and inlines into a standard selectable
/// `NSTextView` without touching `PuzzleTextView` or live-editing hooks.
final class MarkdownPreviewView: FlatView, NSTextViewDelegate {
    var onOpenLink: ((URL) -> Void)?

    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private weak var sourceDocument: Document?
    private var renderedRevision = -1
    private var standaloneSource: String?
    private var currentDocumentURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        fillColor = Theme.editorBackground

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.editorBackground
        scrollView.borderType = .noBorder

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.usesFontPanel = false
        textView.drawsBackground = true
        textView.backgroundColor = Theme.editorBackground
        textView.textContainerInset = NSSize(width: 28, height: 24)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 720, height: CGFloat.greatestFiniteMagnitude)
        textView.linkTextAttributes = [
            .foregroundColor: Theme.cursor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        textView.delegate = self

        scrollView.documentView = textView
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        updateReadingInsets()
    }

    private func updateReadingInsets() {
        let maxColumn: CGFloat = 760
        let available = max(0, scrollView.contentSize.width)
        let horizontal = max(24, floor((available - maxColumn) / 2))
        if abs(textView.textContainerInset.width - horizontal) > 0.5 {
            textView.textContainerInset = NSSize(width: horizontal, height: 24)
        }
    }

    /// Display a read-only Markdown `Document` without copying its full text
    /// into a duplicate `String` buffer.
    func show(document: Document) {
        let rev = document.textRevision
        let changed = sourceDocument !== document
            || renderedRevision != rev
            || currentDocumentURL != document.url
        sourceDocument = document
        standaloneSource = nil
        renderedRevision = rev
        currentDocumentURL = document.url
        guard changed else { return }
        render(source: document.text)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func show(markdown: String, documentURL: URL) {
        let changed = standaloneSource != markdown || currentDocumentURL != documentURL
        sourceDocument = nil
        renderedRevision = -1
        standaloneSource = markdown
        currentDocumentURL = documentURL
        guard changed else { return }
        render(source: markdown)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func clear() {
        sourceDocument = nil
        renderedRevision = -1
        standaloneSource = nil
        currentDocumentURL = nil
        textView.textStorage?.setAttributedString(NSAttributedString())
        MarkdownSyntaxTree.releaseTransientMemory()
    }

    func refreshFonts() {
        fillColor = Theme.editorBackground
        scrollView.backgroundColor = Theme.editorBackground
        textView.backgroundColor = Theme.editorBackground
        textView.linkTextAttributes = [
            .foregroundColor: Theme.cursor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        if let source = sourceDocument?.text ?? standaloneSource, !source.isEmpty {
            render(source: source)
        }
    }

    var renderedTextForTesting: String { textView.string }

    private func render(source: String) {
        let rendered = Self.renderAttributedString(source, documentURL: currentDocumentURL)
        textView.textStorage?.setAttributedString(rendered)
        updateReadingInsets()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL {
            onOpenLink?(url)
            return true
        }
        if let str = link as? String, let url = Self.resolveLink(str, relativeTo: currentDocumentURL) {
            onOpenLink?(url)
            return true
        }
        return false
    }

    // MARK: - Renderer

    static func renderAttributedString(_ markdown: String, documentURL: URL?) -> NSAttributedString {
        let tree = MarkdownSyntaxTree.parse(markdown)
        let ns = markdown as NSString
        let out = NSMutableAttributedString()
        let baseSize = max(13, Settings.shared.fontSize + 1.5)
        let bodyFont = NSFont.systemFont(ofSize: baseSize, weight: .regular)
        let codeFont = Theme.editorFont()

        if tree.blocks.isEmpty {
            let p = NSMutableParagraphStyle()
            p.lineHeightMultiple = 1.5
            out.append(NSAttributedString(string: markdown, attributes: [
                .font: bodyFont,
                .foregroundColor: Theme.foreground,
                .paragraphStyle: p,
            ]))
            return out
        }

        // Sort inline nodes once so every block binary-searches its slice in O(log I).
        let inlines = tree.inlines.sorted {
            if $0.range.location != $1.range.location {
                return $0.range.location < $1.range.location
            }
            return $0.range.length > $1.range.length
        }

        func appendBlock(_ node: MarkdownNode, indent: CGFloat, inQuote: Bool) {
            switch node.type {
            case "section":
                for child in node.children { appendBlock(child, indent: indent, inQuote: inQuote) }

            case "atx_heading", "setext_heading":
                let level = headingLevel(of: node, in: ns)
                let scale: [CGFloat] = [1.75, 1.45, 1.25, 1.12, 1.05, 1.0]
                let factor = scale[min(max(level - 1, 0), scale.count - 1)]
                let font = NSFont.systemFont(ofSize: round(baseSize * factor), weight: .semibold)
                let p = NSMutableParagraphStyle()
                p.paragraphSpacingBefore = out.length == 0 ? 0 : (level <= 2 ? 18 : 12)
                p.paragraphSpacing = 6
                p.headIndent = indent
                p.firstLineHeadIndent = indent
                let contentRange = headingContentRange(of: node)
                let rendered = renderInline(range: contentRange, in: ns, allInlines: inlines,
                                            baseFont: font, color: Theme.foreground,
                                            paragraphStyle: p, documentURL: documentURL)
                out.append(rendered)
                out.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: p]))

            case "paragraph":
                let p = NSMutableParagraphStyle()
                p.lineHeightMultiple = 1.5
                p.paragraphSpacing = 10
                p.headIndent = indent
                p.firstLineHeadIndent = indent
                let contentRange = node.first("inline")?.range ?? node.range
                let color = inQuote ? Theme.dimText : Theme.foreground
                let rendered = renderInline(range: contentRange, in: ns, allInlines: inlines,
                                            baseFont: bodyFont, color: color,
                                            paragraphStyle: p, documentURL: documentURL)
                if inQuote {
                    out.append(NSAttributedString(string: "│ ", attributes: [
                        .font: bodyFont,
                        .foregroundColor: Theme.cursor.withAlphaComponent(0.6),
                        .paragraphStyle: p,
                    ]))
                }
                out.append(rendered)
                out.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont, .paragraphStyle: p]))

            case "fenced_code_block", "indented_code_block":
                let codeText = extractCodeBlockText(node, in: ns)
                let p = NSMutableParagraphStyle()
                p.lineHeightMultiple = 1.35
                p.paragraphSpacingBefore = 4
                p.paragraphSpacing = 10
                p.headIndent = indent + 12
                p.firstLineHeadIndent = indent + 12
                let bg = Theme.panelBackground
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: codeFont,
                    .foregroundColor: Theme.foreground,
                    .backgroundColor: bg,
                    .paragraphStyle: p,
                ]
                out.append(NSAttributedString(string: codeText + (codeText.hasSuffix("\n") ? "" : "\n"),
                                              attributes: attrs))

            case "block_quote":
                for child in node.children where child.type != "block_quote_marker" {
                    appendBlock(child, indent: indent + 14, inQuote: true)
                }

            case "list":
                var itemNumber = 1
                for item in node.children where item.type == "list_item" {
                    let ordered = item.children.contains {
                        $0.type == "list_marker_dot" || $0.type == "list_marker_parenthesis"
                    }
                    let taskChecked = item.children.contains { $0.type == "task_list_marker_checked" }
                    let taskUnchecked = item.children.contains { $0.type == "task_list_marker_unchecked" }
                    let marker: String
                    if taskChecked { marker = "☑ " }
                    else if taskUnchecked { marker = "☐ " }
                    else if ordered { marker = "\(itemNumber). "; itemNumber += 1 }
                    else { marker = "• " }

                    let p = NSMutableParagraphStyle()
                    p.lineHeightMultiple = 1.45
                    p.paragraphSpacing = 4
                    p.firstLineHeadIndent = indent + 8
                    p.headIndent = indent + 22
                    var prefixed = false
                    for child in item.children {
                        if child.type == "paragraph" {
                            let contentRange = child.first("inline")?.range ?? child.range
                            if !prefixed {
                                out.append(NSAttributedString(string: marker, attributes: [
                                    .font: bodyFont,
                                    .foregroundColor: Theme.dimText,
                                    .paragraphStyle: p,
                                ]))
                                prefixed = true
                            }
                            let rendered = renderInline(range: contentRange, in: ns, allInlines: inlines,
                                                        baseFont: bodyFont, color: Theme.foreground,
                                                        paragraphStyle: p, documentURL: documentURL)
                            out.append(rendered)
                            out.append(NSAttributedString(string: "\n", attributes: [.font: bodyFont, .paragraphStyle: p]))
                        } else if child.type == "list" || child.type == "fenced_code_block" || child.type == "block_quote" {
                            appendBlock(child, indent: indent + 18, inQuote: inQuote)
                        }
                    }
                }

            case "pipe_table":
                appendTable(node, in: ns, indent: indent, codeFont: codeFont, out: out)

            case "thematic_break":
                let p = NSMutableParagraphStyle()
                p.paragraphSpacingBefore = 8
                p.paragraphSpacing = 12
                p.headIndent = indent
                p.firstLineHeadIndent = indent
                out.append(NSAttributedString(string: String(repeating: "─", count: 48) + "\n", attributes: [
                    .font: bodyFont,
                    .foregroundColor: Theme.divider,
                    .paragraphStyle: p,
                ]))

            default:
                for child in node.children { appendBlock(child, indent: indent, inQuote: inQuote) }
            }
        }

        for block in tree.blocks {
            appendBlock(block, indent: 0, inQuote: false)
        }
        return out
    }

    private static func headingLevel(of node: MarkdownNode, in ns: NSString) -> Int {
        for child in node.children {
            switch child.type {
            case "atx_h1_marker", "setext_h1_underline": return 1
            case "atx_h2_marker", "setext_h2_underline": return 2
            case "atx_h3_marker": return 3
            case "atx_h4_marker": return 4
            case "atx_h5_marker": return 5
            case "atx_h6_marker": return 6
            default: continue
            }
        }
        let raw = ns.substring(with: node.range)
        let hashes = raw.prefix { $0 == "#" }.count
        return max(1, min(6, hashes == 0 ? 1 : hashes))
    }

    private static func headingContentRange(of node: MarkdownNode) -> NSRange {
        if let inline = node.first("inline") ?? node.first("heading_content") {
            return inline.range
        }
        return node.range
    }

    private static func extractCodeBlockText(_ node: MarkdownNode, in ns: NSString) -> String {
        if let content = node.first("code_fence_content") {
            return ns.substring(with: content.range)
        }
        return ns.substring(with: node.range)
    }

    private static func appendTable(_ node: MarkdownNode, in ns: NSString, indent: CGFloat,
                                    codeFont: NSFont, out: NSMutableAttributedString) {
        var rows: [(isHeader: Bool, cells: [String])] = []
        for child in node.children where child.type == "pipe_table_header" || child.type == "pipe_table_row" {
            let cells = child.children
                .filter { $0.type == "pipe_table_cell" }
                .map { ns.substring(with: $0.range).trimmingCharacters(in: .whitespacesAndNewlines) }
            if !cells.isEmpty {
                rows.append((child.type == "pipe_table_header", cells))
            }
        }
        guard !rows.isEmpty else { return }
        let colCount = rows.map(\.cells.count).max() ?? 0
        var widths = [Int](repeating: 3, count: colCount)
        for row in rows {
            for (i, cell) in row.cells.enumerated() {
                widths[i] = max(widths[i], cell.count)
            }
        }
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.35
        p.paragraphSpacing = 4
        p.headIndent = indent
        p.firstLineHeadIndent = indent
        let boldMono = NSFontManager.shared.convert(codeFont, toHaveTrait: .boldFontMask)

        for (idx, row) in rows.enumerated() {
            let formatted = (0..<colCount).map { i -> String in
                let text = i < row.cells.count ? row.cells[i] : ""
                return text.padding(toLength: widths[i], withPad: " ", startingAt: 0)
            }.joined(separator: "  │  ")
            out.append(NSAttributedString(string: formatted + "\n", attributes: [
                .font: row.isHeader ? boldMono : codeFont,
                .foregroundColor: Theme.foreground,
                .paragraphStyle: p,
            ]))
            if row.isHeader || idx == 0 {
                let sep = widths.map { String(repeating: "─", count: $0) }.joined(separator: "──┼──")
                out.append(NSAttributedString(string: sep + "\n", attributes: [
                    .font: codeFont,
                    .foregroundColor: Theme.divider,
                    .paragraphStyle: p,
                ]))
            }
        }
        out.append(NSAttributedString(string: "\n", attributes: [.font: codeFont]))
    }

    private static func renderInline(range: NSRange, in ns: NSString, allInlines: [MarkdownNode],
                                     baseFont: NSFont, color: NSColor,
                                     paragraphStyle: NSParagraphStyle,
                                     documentURL: URL?) -> NSAttributedString {
        guard range.length > 0, NSMaxRange(range) <= ns.length else { return NSAttributedString() }
        let result = NSMutableAttributedString()
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle,
        ]
        var cursor = range.location
        let end = NSMaxRange(range)

        // Binary-search the first inline node starting at or after `range.location`.
        var low = 0
        var high = allInlines.count
        while low < high {
            let mid = (low + high) / 2
            if allInlines[mid].range.location < range.location {
                low = mid + 1
            } else {
                high = mid
            }
        }
        for index in low..<allInlines.count {
            let node = allInlines[index]
            if node.range.location >= end { break }
            guard node.range.location >= cursor, NSMaxRange(node.range) <= end else { continue }
            if node.range.location > cursor {
                let gap = ns.substring(with: NSRange(location: cursor, length: node.range.location - cursor))
                result.append(NSAttributedString(string: gap, attributes: baseAttrs))
            }
            let raw = ns.substring(with: node.range)
            switch node.type {
            case "strong_emphasis":
                let inner = stripDelimiters(raw, chars: ["*", "_"])
                var attrs = baseAttrs
                attrs[.font] = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
                result.append(NSAttributedString(string: inner, attributes: attrs))
            case "emphasis":
                let inner = stripDelimiters(raw, chars: ["*", "_"])
                var attrs = baseAttrs
                attrs[.font] = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                result.append(NSAttributedString(string: inner, attributes: attrs))
            case "strikethrough":
                let inner = stripDelimiters(raw, chars: ["~"])
                var attrs = baseAttrs
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attrs[.foregroundColor] = Theme.dimText
                result.append(NSAttributedString(string: inner, attributes: attrs))
            case "code_span":
                let inner = stripDelimiters(raw, chars: ["`"]).trimmingCharacters(in: .whitespaces)
                var attrs = baseAttrs
                attrs[.font] = Theme.editorFont()
                attrs[.backgroundColor] = Theme.panelBackground
                result.append(NSAttributedString(string: " \(inner) ", attributes: attrs))
            case "inline_link":
                let label = node.first("link_text").map { ns.substring(with: $0.range) } ?? raw
                let dest = node.first("link_destination").map { ns.substring(with: $0.range) } ?? ""
                var attrs = baseAttrs
                attrs[.foregroundColor] = Theme.cursor
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if let resolved = resolveLink(dest, relativeTo: documentURL) {
                    attrs[.link] = resolved
                }
                result.append(NSAttributedString(string: label, attributes: attrs))
            case "uri_autolink":
                let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                var attrs = baseAttrs
                attrs[.foregroundColor] = Theme.cursor
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if let url = URL(string: trimmed) { attrs[.link] = url }
                result.append(NSAttributedString(string: trimmed, attributes: attrs))
            default:
                result.append(NSAttributedString(string: raw, attributes: baseAttrs))
            }
            cursor = NSMaxRange(node.range)
        }
        if cursor < end {
            let tail = ns.substring(with: NSRange(location: cursor, length: end - cursor))
            result.append(NSAttributedString(string: tail, attributes: baseAttrs))
        }
        return result
    }

    private static func stripDelimiters(_ text: String, chars: Set<Character>) -> String {
        var s = Substring(text)
        while let first = s.first, chars.contains(first) { s = s.dropFirst() }
        while let last = s.last, chars.contains(last) { s = s.dropLast() }
        return String(s)
    }

    static func resolveLink(_ destination: String, relativeTo documentURL: URL?) -> URL? {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil { return url }
        guard let base = documentURL?.deletingLastPathComponent() else { return nil }
        let pathOnly = trimmed.split(maxSplits: 1, whereSeparator: { $0 == "#" || $0 == "?" }).first.map(String.init) ?? trimmed
        let decoded = pathOnly.removingPercentEncoding ?? pathOnly
        guard !decoded.isEmpty else { return nil }
        return base.appendingPathComponent(decoded).standardizedFileURL
    }
}
