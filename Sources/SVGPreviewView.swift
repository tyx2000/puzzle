import AppKit

/// The picture an SVG describes, drawn above the source that describes it.
///
/// Two panes when the buffer is a diff — what Git has on the left, what the
/// working tree has on the right — and one for an ordinary file.
///
/// Nothing here reads the file: the caller hands over the bytes it wants drawn,
/// which for an open file is the buffer rather than the disk, so the picture
/// follows the typing.
final class SVGPreviewView: FlatView {
    struct Pane {
        let title: String?
        let image: NSImage?
        /// What the picture is: its size in the document's own units, and what
        /// the source it came from weighs.
        let caption: String?
        /// Why there is no picture, or why the one shown is not current.
        let note: String?
    }

    private var panes: [Pane] = []
    private var pictures: [ImagePreviewView] = []
    private var titleLabels: [NSTextField] = []
    private var noteLabels: [NSTextField] = []
    private var dividers: [FlatView] = []
    /// The seam between the picture and the source under it, built as a 1pt
    /// `FlatView` so `SVGPreviewView` keeps `wantsUpdateLayer == true` and
    /// never allocates a large backing bitmap.
    private let bottomSeam = FlatView()

    /// Space around and between the pictures.
    private static let padding: CGFloat = 12
    private static let titleHeight: CGFloat = 16

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        fillColor = Theme.editorBackground
        bottomSeam.fillColor = Theme.border
        addSubview(bottomSeam)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private static func makeLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = Theme.uiFont(10.5)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.isHidden = true
        return label
    }

    func show(_ panes: [Pane]) {
        self.panes = panes
        if pictures.count != panes.count {
            pictures.forEach { $0.removeFromSuperview() }
            titleLabels.forEach { $0.removeFromSuperview() }
            noteLabels.forEach { $0.removeFromSuperview() }
            dividers.forEach { $0.removeFromSuperview() }
            pictures = panes.map { _ in
                let preview = ImagePreviewView()
                preview.imagePadding = 4
                addSubview(preview)
                return preview
            }
            titleLabels = panes.map { _ in
                let label = Self.makeLabel()
                addSubview(label)
                return label
            }
            noteLabels = panes.map { _ in
                let label = Self.makeLabel()
                addSubview(label)
                return label
            }
            dividers = (0..<max(0, panes.count - 1)).map { _ in
                let line = FlatView()
                line.fillColor = Theme.border
                addSubview(line)
                return line
            }
        }
        for index in panes.indices {
            let pane = panes[index]
            pictures[index].updateVectorImage(pane.image, caption: pane.caption ?? "")
            let titleLabel = titleLabels[index]
            if let title = pane.title {
                titleLabel.stringValue = title
                titleLabel.textColor = Theme.dimText
                titleLabel.isHidden = false
            } else {
                titleLabel.stringValue = ""
                titleLabel.isHidden = true
            }
            let noteLabel = noteLabels[index]
            if let note = pane.note {
                noteLabel.stringValue = note
                noteLabel.textColor = pane.image == nil ? Theme.dimText : Theme.yellow
                noteLabel.isHidden = false
            } else {
                noteLabel.stringValue = ""
                noteLabel.isHidden = true
            }
        }
        needsLayout = true
    }

    func clear() { show([]) }

    func refreshFonts() {
        fillColor = Theme.editorBackground
        bottomSeam.fillColor = Theme.border
        dividers.forEach { $0.fillColor = Theme.border }
        let font = Theme.uiFont(10.5)
        for index in panes.indices {
            titleLabels[index].font = font
            titleLabels[index].textColor = Theme.dimText
            noteLabels[index].font = font
            noteLabels[index].textColor = panes[index].image == nil ? Theme.dimText : Theme.yellow
        }
        pictures.forEach { $0.refreshFonts() }
    }

    /// Render SVG source. Nil when the text does not describe a picture — a
    /// half-typed tag, a file that is not SVG at all.
    static func render(_ text: String) -> NSImage? {
        render(Data(text.utf8))
    }

    /// The line under a picture: its size in the document's own units, and the
    /// weight of the source it was drawn from. `name` is carried for a file,
    /// whose tab shows one picture; the two sides of a diff share a name and
    /// leave it out.
    static func caption(name: String?, image: NSImage?, bytes: Int) -> String {
        var parts: [String] = []
        if let name { parts.append(name) }
        if let image {
            parts.append("\(trimmed(image.size.width)) × \(trimmed(image.size.height))")
        }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        return parts.joined(separator: "  ·  ")
    }

    /// `120` rather than `120.0`, and `4.5` kept: an SVG's units are its own.
    private static func trimmed(_ value: CGFloat) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%g", Double(value))
    }

    static func render(_ data: Data?) -> NSImage? {
        guard let data, !data.isEmpty, let image = NSImage(data: data),
              !image.representations.isEmpty,
              image.size.width > 0, image.size.height > 0,
              image.size.width.isFinite, image.size.height.isFinite else { return nil }
        return image
    }

    override func layout() {
        super.layout()
        bottomSeam.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        for (index, picture) in pictures.enumerated() {
            let fullRect = paneRect(at: index)
            if index > 0 {
                dividers[index - 1].frame = NSRect(
                    x: fullRect.minX - Self.padding / 2, y: fullRect.minY,
                    width: 1, height: fullRect.height)
            }
            titleLabels[index].frame = NSRect(
                x: fullRect.minX, y: fullRect.maxY - Self.titleHeight,
                width: fullRect.width, height: Self.titleHeight)
            noteLabels[index].frame = NSRect(
                x: fullRect.minX, y: fullRect.minY,
                width: fullRect.width, height: Self.titleHeight)
            var rect = fullRect
            let titleSpace = panes[index].title == nil ? 0 : Self.titleHeight + 4
            let noteSpace = panes[index].note == nil ? 0 : Self.titleHeight + 2
            rect.origin.y += noteSpace
            rect.size.height = max(0, rect.height - noteSpace - titleSpace)
            picture.frame = rect
        }
    }

    private func paneRect(at index: Int) -> NSRect {
        let padding = Self.padding
        let width = max(0, (bounds.width - padding * CGFloat(panes.count + 1))
                        / CGFloat(panes.count))
        return NSRect(x: padding + (width + padding) * CGFloat(index), y: padding,
                      width: width, height: max(0, bounds.height - 2 * padding))
    }

}
