import AppKit

/// Low-memory, read-only chunked viewer for text files exceeding `Document.maxTextFileBytes`
/// (e.g. multi-hundred-MB logs or SQL dumps). Only one 256 KB slice is held in memory at a time.
final class LargeFilePreviewView: FlatView {
    static let chunkSize: UInt64 = 256 * 1024

    private let header = FlatView()
    private let infoLabel = NSTextField(labelWithString: "")
    private let prevButton = NSButton()
    private let nextButton = NSButton()
    private let pageField = NSTextField()
    private let searchField = NSTextField()
    private let findNextButton = NSButton()
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private let divider = FlatView()

    private var fileURL: URL?
    private var fileSize: UInt64 = 0
    private var currentPage: UInt64 = 0
    private var totalPages: UInt64 = 1
    var onPageChanged: ((_ page: UInt64, _ totalPages: UInt64, _ fileSize: UInt64) -> Void)?
    private var searchGeneration = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        fillColor = Theme.editorBackground

        header.translatesAutoresizingMaskIntoConstraints = false
        header.fillColor = Theme.barBackground
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.fillColor = Theme.divider

        infoLabel.font = Theme.uiFont(11)
        infoLabel.textColor = Theme.dimText
        infoLabel.lineBreakMode = .byTruncatingMiddle
        infoLabel.translatesAutoresizingMaskIntoConstraints = false

        configureButton(prevButton, title: "Prev", action: #selector(previousPage))
        configureButton(nextButton, title: "Next", action: #selector(nextPage))
        configureButton(findNextButton, title: "Find", action: #selector(findNextInFile))

        pageField.placeholderString = "Page #"
        pageField.font = Theme.uiFont(11)
        pageField.isBordered = true
        pageField.bezelStyle = .roundedBezel
        pageField.target = self
        pageField.action = #selector(jumpToEnteredPage)
        pageField.translatesAutoresizingMaskIntoConstraints = false
        pageField.widthAnchor.constraint(equalToConstant: 64).isActive = true

        searchField.placeholderString = "Search file…"
        searchField.font = Theme.uiFont(11)
        searchField.isBordered = true
        searchField.bezelStyle = .roundedBezel
        searchField.target = self
        searchField.action = #selector(findNextInFile)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 150).isActive = true

        let controls = NSStackView(views: [prevButton, pageField, nextButton, searchField, findNextButton])
        controls.orientation = .horizontal
        controls.spacing = 6
        controls.alignment = .centerY
        controls.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(infoLabel)
        header.addSubview(controls)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.editorBackground
        scrollView.borderType = .noBorder

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFontPanel = false
        textView.font = Theme.editorFont()
        textView.textColor = Theme.foreground
        textView.backgroundColor = Theme.editorBackground
        textView.textContainerInset = NSSize(width: 12, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                  height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = textView

        addSubview(header)
        addSubview(divider)
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 34),

            infoLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            infoLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -10),

            controls.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            controls.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            divider.topAnchor.constraint(equalTo: header.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func configureButton(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = Theme.uiFont(11)
        button.target = self
        button.action = action
    }

    func show(url: URL, fileSize: UInt64) {
        self.fileURL = url
        self.fileSize = fileSize
        self.totalPages = max(1, (fileSize + Self.chunkSize - 1) / Self.chunkSize)
        self.currentPage = 0
        loadPage(0)
    }

    func clear() {
        searchGeneration += 1
        fileURL = nil
        fileSize = 0
        currentPage = 0
        totalPages = 1
        textView.string = ""
        infoLabel.stringValue = ""
    }

    func refreshFonts() {
        fillColor = Theme.editorBackground
        header.fillColor = Theme.barBackground
        divider.fillColor = Theme.divider
        scrollView.backgroundColor = Theme.editorBackground
        textView.backgroundColor = Theme.editorBackground
        textView.font = Theme.editorFont()
        textView.textColor = Theme.foreground
        infoLabel.font = Theme.uiFont(11)
        infoLabel.textColor = Theme.dimText
    }

    @objc private func previousPage() {
        guard currentPage > 0 else { return }
        loadPage(currentPage - 1)
    }

    @objc private func nextPage() {
        guard currentPage + 1 < totalPages else { return }
        loadPage(currentPage + 1)
    }

    @objc private func jumpToEnteredPage() {
        let trimmed = pageField.stringValue.trimmingCharacters(in: .whitespaces)
        if let oneBased = UInt64(trimmed), oneBased >= 1 {
            loadPage(min(oneBased - 1, totalPages - 1))
        }
    }

    @objc private func findNextInFile() {
        guard let url = fileURL else { return }
        let query = searchField.stringValue
        guard !query.isEmpty, !query.utf8.isEmpty else { return }
        searchGeneration += 1
        let gen = searchGeneration
        let pageStart = currentPage * Self.chunkSize
        let selectedEnd = NSMaxRange(textView.selectedRange())
        let nsCurrent = textView.string as NSString
        if selectedEnd < nsCurrent.length {
            let localHit = nsCurrent.range(of: query, options: .caseInsensitive,
                                           range: NSRange(location: selectedEnd, length: nsCurrent.length - selectedEnd))
            if localHit.location != NSNotFound {
                textView.setSelectedRange(localHit)
                textView.scrollRangeToVisible(localHit)
                return
            }
        }
        let totalSize = fileSize
        let startOffset = min(totalSize, pageStart + Self.chunkSize)
        let needleLen = UInt64(query.utf8.count)
        infoLabel.stringValue = "Searching…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let foundOffset = Self.scan(url: url, forQuery: query, startingAt: startOffset, endOffset: nil)
                ?? Self.scan(url: url, forQuery: query, startingAt: 0, endOffset: min(totalSize, startOffset + needleLen))
            DispatchQueue.main.async {
                guard let self, self.searchGeneration == gen, self.fileURL == url else { return }
                if let offset = foundOffset {
                    let page = offset / Self.chunkSize
                    self.loadPage(page, extraBytes: needleLen + 64)
                    let ns = self.textView.string as NSString
                    let hit = ns.range(of: query, options: .caseInsensitive)
                    if hit.location != NSNotFound {
                        self.textView.setSelectedRange(hit)
                        self.textView.scrollRangeToVisible(hit)
                    }
                } else {
                    self.updateHeader()
                    NSSound.beep()
                }
            }
        }
    }

    func loadPage(_ page: UInt64, extraBytes: UInt64 = 0) {
        guard let url = fileURL else { return }
        currentPage = min(page, totalPages - 1)
        let offset = currentPage * Self.chunkSize
        let text = Self.readChunk(url: url, offset: offset, length: Self.chunkSize + extraBytes) ?? ""
        textView.string = text
        textView.font = Theme.editorFont()
        textView.textColor = Theme.foreground
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        updateHeader()
    }

    private func updateHeader() {
        let name = fileURL?.lastPathComponent ?? ""
        let totalStr = ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)
        infoLabel.stringValue = "\(name) · \(totalStr) · Read-Only · Page \(currentPage + 1) / \(totalPages)"
        pageField.stringValue = "\(currentPage + 1)"
        prevButton.isEnabled = currentPage > 0
        nextButton.isEnabled = currentPage + 1 < totalPages
        onPageChanged?(currentPage + 1, totalPages, fileSize)
    }

    /// Reads one bounded chunk from `url` without mapping or loading the rest of the file.
    static func readChunk(url: URL, offset: UInt64, length: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: offset)
            guard var data = try handle.read(upToCount: Int(length)), !data.isEmpty else { return "" }
            // Trim leading UTF-8 continuation bytes if we landed mid-codepoint.
            var start = 0
            while start < min(4, data.count), (data[start] & 0xC0) == 0x80 { start += 1 }
            if start > 0 { data = data.subdata(in: start..<data.count) }
            if let s = String(data: data, encoding: .utf8) { return s }
            // Trim up to 3 trailing bytes in case a multi-byte UTF-8 sequence was cut at chunk end.
            for drop in 1...min(3, data.count) {
                if let s = String(data: data.prefix(data.count - drop), encoding: .utf8) { return s }
            }
            return String(data: data, encoding: .isoLatin1)
        } catch {
            return nil
        }
    }

    /// Streams through the file in 1 MB blocks to locate `query` (case-insensitive ASCII/UTF-8)
    /// without loading the file into RAM.
    static func scan(url: URL, forQuery query: String, startingAt startOffset: UInt64,
                     endOffset: UInt64? = nil) -> UInt64? {
        guard !query.isEmpty,
              let needle = query.lowercased().data(using: .utf8), !needle.isEmpty,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let blockSize = 1024 * 1024
        let overlap = max(0, needle.count - 1)
        var offset = startOffset
        var buffer = Data(capacity: blockSize + overlap)
        var tailLength = 0
        do {
            try handle.seek(toOffset: offset)
            while true {
                let toRead: Int
                if let endOffset {
                    guard offset < endOffset else { break }
                    toRead = Int(min(UInt64(blockSize), endOffset - offset))
                } else {
                    toRead = blockSize
                }
                let result: (found: UInt64?, readCount: Int) = try autoreleasepool {
                    guard let raw = try handle.read(upToCount: toRead), !raw.isEmpty else {
                        return (nil, 0)
                    }
                    let prefixLen = tailLength
                    buffer.append(raw)
                    buffer.withUnsafeMutableBytes { buf in
                        guard let base = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                        for i in prefixLen..<buf.count {
                            let b = base[i]
                            if b >= 65 && b <= 90 { base[i] = b + 32 }
                        }
                    }
                    if let range = buffer.range(of: needle) {
                        return (offset - UInt64(prefixLen) + UInt64(range.lowerBound), raw.count)
                    }
                    if overlap > 0 {
                        let keep = min(overlap, buffer.count)
                        let drop = buffer.count - keep
                        if drop > 0 {
                            buffer.withUnsafeMutableBytes { buf in
                                guard let base = buf.baseAddress else { return }
                                memmove(base, base.advanced(by: drop), keep)
                            }
                            buffer.count = keep
                        }
                        tailLength = keep
                    } else {
                        buffer.removeAll(keepingCapacity: true)
                        tailLength = 0
                    }
                    return (nil, raw.count)
                }
                if let found = result.found { return found }
                guard result.readCount > 0 else { break }
                offset += UInt64(result.readCount)
            }
        } catch {
            return nil
        }
        return nil
    }

    static func scan(url: URL, for needle: Data, startingAt startOffset: UInt64) -> UInt64? {
        guard let str = String(data: needle, encoding: .utf8) else { return nil }
        return scan(url: url, forQuery: str, startingAt: startOffset, endOffset: nil)
    }

    var totalPagesForTesting: UInt64 { totalPages }
    var displayedTextForTesting: String { textView.string }
}
