import AppKit
import ImageIO

/// An open file's buffer. Shared between editor panes so the same file opened in
/// two panes edits one buffer (Zed behavior) while each pane keeps its own tabs.
/// The two pictures an SVG diff is about: what Git has, and what the working
/// tree has. Either can be missing — a new file has no before, a deleted one
/// has no after.
struct SVGDiffSides: Equatable {
    let before: Data?
    let after: Data?
}

final class Document {
    static let structureDidChange = Notification.Name("PuzzleDocumentStructureDidChange")
    /// Posted when a current syntax tree becomes available, including on
    /// demand after eviction, or when the document stops being parsed.
    static let syntaxTreeDidChange = Notification.Name("PuzzleDocumentSyntaxTreeDidChange")
    static let didReloadFromDisk = Notification.Name("PuzzleDocumentDidReloadFromDisk")
    /// A diff released from memory has its content back.
    static let didRebuildDiff = Notification.Name("PuzzleDocumentDidRebuildDiff")

    private enum SaveError: LocalizedError {
        case readOnly
        case encodingFailure
        var errorDescription: String? {
            switch self {
            case .readOnly: return "This document is read-only and cannot be saved."
            case .encodingFailure: return "The document could not be encoded as UTF-8."
            }
        }
    }

    let url: URL
    let storage: NSTextStorage
    /// Detected language spec from URL; may be overridden manually by the user.
    private let detectedLanguageSpec: SyntaxHighlighter.LanguageSpec?
    var languageSpecOverride: SyntaxHighlighter.LanguageSpec?
    var languageSpec: SyntaxHighlighter.LanguageSpec? {
        languageSpecOverride ?? detectedLanguageSpec
    }
    var isModified = false
    /// User-toggled read-only lock to prevent accidental edits while viewing code.
    var isUserReadOnly = false
    var isUntitled: Bool { url.scheme == DocumentStore.untitledScheme }

    enum LineEnding: String {
        case lf = "LF"
        case crlf = "CRLF"
    }

    private var cachedLineEnding: LineEnding?
    private var cachedIndentation: (usesTabs: Bool, size: Int)?

    var lineEnding: LineEnding {
        if let cached = cachedLineEnding { return cached }
        let sampleLen = min(storage.length, 65_536)
        let prefix = storage.mutableString.substring(with: NSRange(location: 0, length: sampleLen))
        let detected: LineEnding = prefix.contains("\r\n") ? .crlf : .lf
        cachedLineEnding = detected
        return detected
    }

    var encodingDisplayName: String {
        switch textEncoding {
        case .utf8: return "UTF-8"
        case .utf16: return "UTF-16"
        case .isoLatin1: return "ISO-8859-1"
        default:
            let cf = CFStringConvertNSStringEncodingToEncoding(textEncoding.rawValue)
            if cf == CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue) { return "GB18030" }
            return "Text"
        }
    }

    func detectedIndentation() -> (usesTabs: Bool, size: Int) {
        if let cached = cachedIndentation { return cached }
        let sampleLen = min(storage.length, 65_536)
        let prefix = storage.mutableString.substring(with: NSRange(location: 0, length: sampleLen))
        let lines = prefix.split(separator: "\n", maxSplits: 120, omittingEmptySubsequences: true)
        var tabLines = 0
        var spaceLines = 0
        var minSpaces = Int.max
        for line in lines {
            if line.hasPrefix("\t") {
                tabLines += 1
            } else if line.hasPrefix(" ") {
                let count = line.prefix { $0 == " " }.count
                if count >= 2 {
                    spaceLines += 1
                    minSpaces = min(minSpaces, count)
                }
            }
        }
        let result: (usesTabs: Bool, size: Int)
        if tabLines > spaceLines {
            result = (true, Settings.shared.tabSize)
        } else {
            let detected = (spaceLines > 0 && minSpaces <= 8) ? minSpaces : Settings.shared.tabSize
            result = (false, detected)
        }
        cachedIndentation = result
        return result
    }

    private func invalidateTextMetadataCache() {
        cachedLineEnding = nil
        cachedIndentation = nil
    }

    @discardableResult
    func reloadWithEncoding(_ encoding: String.Encoding) -> Bool {
        guard url.isFileURL, !isVirtual, !isPreviewOnly,
              let data = try? Data(contentsOf: url),
              let decoded = String(data: data, encoding: encoding) else { return false }
        isApplyingExternalChange = true
        defer { isApplyingExternalChange = false }
        textEncoding = encoding
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: decoded)
        storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                              range: NSRange(location: 0, length: storage.length))
        invalidateLineIndex()
        invalidateTextMetadataCache()
        isModified = false
        hasDiskConflict = false
        lastLocalEditAt = nil
        recordDiskSync(byteSize: data.count)
        markUnhighlighted()
        HighlightService.shared.highlight(self)
        NotificationCenter.default.post(name: Self.didReloadFromDisk, object: self)
        return true
    }

    func convertLineEnding(to target: LineEnding) {
        guard !isReadOnly else { return }
        let current = storage.string
        let normalized = current.replacingOccurrences(of: "\r\n", with: "\n")
        let updated = target == .crlf ? normalized.replacingOccurrences(of: "\n", with: "\r\n") : normalized
        guard updated != current else { return }
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: updated)
        invalidateLineIndex()
        cachedLineEnding = target
        isModified = true
        markUnhighlighted()
        HighlightService.shared.highlight(self)
    }

    func saveAs(to destination: URL) throws {
        let data: Data
        let savedEncoding: String.Encoding
        if let encoded = storage.string.data(using: textEncoding) {
            data = encoded
            savedEncoding = textEncoding
        } else if let utf8 = storage.string.data(using: .utf8) {
            data = utf8
            savedEncoding = .utf8
        } else {
            throw SaveError.encodingFailure
        }
        try data.write(to: destination.resolvingSymlinksInPath(), options: .atomic)
        textEncoding = savedEncoding
        if isUntitled { isModified = false }
    }

    @discardableResult
    func revertToSaved() -> Bool {
        guard url.isFileURL, !isVirtual, !isPreviewOnly,
              let data = try? Data(contentsOf: url) else { return false }
        let decodedText: String
        if let s = String(data: data, encoding: textEncoding) {
            decodedText = s
        } else if let pair = Self.decodeText(data) {
            decodedText = pair.text
            textEncoding = pair.encoding
        } else {
            return false
        }
        isApplyingExternalChange = true
        defer { isApplyingExternalChange = false }
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: decodedText)
        storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                              range: NSRange(location: 0, length: storage.length))
        invalidateLineIndex()
        invalidateTextMetadataCache()
        isModified = false
        hasDiskConflict = false
        lastLocalEditAt = nil
        recordDiskSync(byteSize: data.count)
        markUnhighlighted()
        HighlightService.shared.highlight(self)
        NotificationCenter.default.post(name: Self.didReloadFromDisk, object: self)
        return true
    }

    /// True when the file isn't displayable text (binary: images, archives,
    /// object files…). Such documents show a placeholder and are read-only.
    private(set) var isUnsupported = false

    /// Image metadata, when the file is a previewable picture. Shown instead of
    /// the text view rather than being reported as an unsupported binary.
    private(set) var previewImage: PreviewImageSource?
    var isImage: Bool { previewImage != nil }

    /// True when the file is played rather than read. Unlike every other
    /// document, none of its bytes are loaded: AVFoundation streams them off
    /// disk itself, which is the only reason a two-gigabyte video can open.
    private(set) var isMedia = false
    /// Video gets the whole pane; audio gets a controls bar.
    private(set) var isVideoMedia = false

    /// PDFKit owns rendering; the text storage only holds the file caption.
    private(set) var isPDF = false
    /// SVG is source that is also a picture: the buffer is the file, and the
    /// pane draws what it describes above it.
    var isSVG: Bool {
        !isVirtual && Self.vectorImageExtensions.contains(url.pathExtension.lowercased())
    }

    /// True when a preview view owns the pane — the picture, the player — and
    /// the buffer holds a caption rather than the file. Everything that reads
    /// the buffer as source (definitions, blame, folding) has to skip these.
    /// Markdown files open in a dedicated, read-only preview pane.
    var isMarkdownPreview: Bool {
        !isVirtual && !isUnsupported && detectedLanguageSpec?.name == "markdown"
    }

    /// Large text files (> 16 MB) open in a read-only chunked viewer instead of loading into RAM.
    private(set) var isLargeText = false
    private(set) var largeFileByteSize: UInt64 = 0

    var isPreviewOnly: Bool { isImage || isMedia || isPDF || isMarkdownPreview || isLargeText }

    /// Image formats AppKit can decode and we're happy to preview.
    ///
    /// PSD decodes straight through ImageIO, which reads the flattened
    /// composite every Photoshop file carries. EPS and AI cannot be rendered at
    /// all on a modern Mac — see `EPSContainer` — so they are shown through the
    /// bitmap preview their container embeds, which is also what Finder draws.
    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff",
        "heic", "heif", "webp", "ico", "icns",
        "psd", "eps", "ai",
    ]
    /// SVG is a picture *and* its own source. It opens as text, with the
    /// picture drawn above it, so it is deliberately not an image extension.
    static let vectorImageExtensions: Set<String> = ["svg"]
    /// Media AVFoundation decodes on its own. Deliberately narrow: mkv, avi,
    /// webm and ogg would mean bundling ffmpeg or VLCKit — tens of megabytes
    /// into an app that ships at four — so they stay on the "unsupported
    /// binary" path instead of opening a player that fails.
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac",
    ]
    static let mediaExtensions: Set<String> = videoExtensions.union(audioExtensions)
    /// TextKit materialises several representations of a buffer. Refuse files
    /// large enough to turn one accidental click on a generated log into a
    /// hundreds-of-megabytes allocation spike.
    static let maxTextFileBytes = 16 * 1024 * 1024
    /// Compressed pictures need a little more input headroom; their decoded
    /// dimensions are bounded separately by `PreviewImageSource`.
    static let maxImageFileBytes = 32 * 1024 * 1024

    /// A generated, read-only buffer (a git diff) rather than a file on disk.
    /// Never saved, and coloured by the diff painter instead of tree-sitter.
    private(set) var isVirtual = false
    /// The two sides of an SVG diff, when this buffer is one: the picture as
    /// Git has it and the picture as the working tree has it. The diff text
    /// itself is what the buffer holds.
    var svgDiffSides: SVGDiffSides?

    /// Images, generated diffs and unreadable/unsupported files must never be
    /// written back from their display-only placeholder.
    var isReadOnly: Bool { isUnsupported || isVirtual || isPreviewOnly || isUserReadOnly }

    /// Preserve the encoding that was decoded instead of silently converting a
    /// Latin-1 or GBK source file to UTF-8 on its first save.
    private(set) var textEncoding: String.Encoding = .utf8
    /// Wall-clock ordering for last-write-wins synchronization. File-system
    /// modification dates are compared with the latest local text edit.
    private(set) var lastLocalEditAt: Date?
    private var lastKnownDiskModificationDate: Date?
    private var lastKnownDiskByteSize: Int?
    private var lastKnownFileIdentifier: AnyHashable?
    private var lastDiskSyncAt: Date?

    private static func diskMetadata(for url: URL) -> (date: Date?, size: Int?, id: AnyHashable?) {
        let resolved = url.resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey])
        let id = (values?.fileResourceIdentifier as? NSObject).map(AnyHashable.init)
        return (values?.contentModificationDate, values?.fileSize, id)
    }

    private func recordDiskSync(byteSize: Int, observedAt: Date = Date(),
                                metadata: (date: Date?, size: Int?, id: AnyHashable?)? = nil) {
        let meta = metadata ?? Self.diskMetadata(for: url)
        lastKnownDiskModificationDate = meta.date ?? Self.modificationDate(for: url)
        lastKnownDiskByteSize = byteSize
        lastKnownFileIdentifier = meta.id
        lastDiskSyncAt = observedAt
    }
    private(set) var isApplyingExternalChange = false
    /// Line starts, rebuilt lazily after an edit. Anything that needs to turn
    /// an offset into a line number goes through this.
    var lineIndex: LineIndex {
        if let cached = cachedLineIndex, cached.length == storage.length { return cached }
        let built = LineIndex(storage.string)
        cachedLineIndex = built
        return built
    }
    private var cachedLineIndex: LineIndex?
    private var cachedUTF8ByteCount: (revision: Int, count: Int64)?

    /// Exact UTF-8 byte length of the current text, cached per `textRevision`
    /// so caret moves and status updates do not rescan the entire buffer.
    var utf8ByteCount: Int64 {
        if let cached = cachedUTF8ByteCount, cached.revision == textRevision {
            return cached.count
        }
        let cf = storage.string as CFString
        let utf16Length = CFStringGetLength(cf)
        var byteCount: CFIndex = 0
        let converted = CFStringGetBytes(
            cf, CFRange(location: 0, length: utf16Length),
            CFStringBuiltInEncodings.UTF8.rawValue, 0, false, nil, 0, &byteCount)
        let result = converted == utf16Length ? Int64(byteCount) : Int64(storage.string.utf8.count)
        cachedUTF8ByteCount = (textRevision, result)
        return result
    }

    /// Called wherever the text changes wholesale. The length check above is a
    /// backstop: an edit that keeps the length can still move a newline.
    func invalidateLineIndex() { cachedLineIndex = nil }

    /// Fold one edit into the cached index. Called from the storage's own
    /// `didProcessEditing`, so the next reader — usually the gutter, on the
    /// very next draw — does not pay for a rebuild.
    func lineIndexApply(editedRange: NSRange, delta: Int) {
        guard cachedLineIndex != nil else { return }
        cachedLineIndex?.apply(editedRange: editedRange, delta: delta,
                               text: storage.mutableString)
    }

    /// Every edit to the buffer, wherever it came from — typing, a paste, a
    /// refreshed diff — reaches the index through here.
    private func observeStorageEdits() {
        markUnhighlighted()
        storageObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification,
            object: storage, queue: .main) { [weak self] notification in
            guard let self,
                  let storage = notification.object as? NSTextStorage,
                  storage.editedMask.contains(.editedCharacters) else { return }
            self.lineIndexApply(editedRange: storage.editedRange,
                                delta: storage.changeInLength)
            self.noteEdit(storage.editedRange, delta: storage.changeInLength)
        }
    }
    private var storageObserver: NSObjectProtocol?

    /// Bumped by every edit to the characters.
    private(set) var textRevision = 0

    /// The revision of the text the highlighter's syntax tree was last built
    /// from; nil when this buffer has never had one, or is not parsed any
    /// more. It stands when the tree itself goes to another document of the
    /// language: what was coloured from it is still right for this text.
    private(set) var syntaxTreeRevision: Int?
    /// Whether the syntax tree describes the text as it stands — not as it
    /// was before an edit the next parse has yet to catch up with.
    var syntaxTreeIsCurrent: Bool { syntaxTreeRevision == textRevision }

    func noteSyntaxTree(built: Bool, restored: Bool = false) {
        let revision = built ? textRevision : nil
        guard revision != syntaxTreeRevision || restored else { return }
        syntaxTreeRevision = revision
        NotificationCenter.default.post(name: Self.syntaxTreeDidChange, object: self)
    }

    /// What of the buffer the highlighter has still to colour, in its offsets
    /// now: all of it to begin with, then whatever each edit touched, until a
    /// pass colours it. Only edits put text here — nothing but the highlighter
    /// sets this buffer's attributes once it is built.
    private(set) var unhighlighted = IndexSet()

    /// All of the buffer, or `range` of it, to be coloured again.
    func markUnhighlighted(_ range: NSRange? = nil) {
        let length = storage.length
        guard let range else {
            unhighlighted = IndexSet(integersIn: 0..<length)
            return
        }
        let start = min(max(range.location, 0), length)
        let end = min(max(NSMaxRange(range), start), length)
        unhighlighted.insert(integersIn: start..<end)
    }

    func markHighlighted(_ range: NSRange) {
        guard range.length > 0 else { return }
        unhighlighted.remove(integersIn: range.location..<NSMaxRange(range))
    }

    /// Move what is waiting to be coloured with the text an edit moved, and
    /// add what it touched: the new text, or for a deletion the character
    /// where the text closed up.
    private func noteEdit(_ editedRange: NSRange, delta: Int) {
        textRevision += 1
        let length = storage.length
        let oldEnd = NSMaxRange(editedRange) - delta
        if delta != 0 { unhighlighted.shift(startingAt: oldEnd, by: delta) }
        if unhighlighted.last.map({ $0 >= length }) == true {
            unhighlighted.remove(integersIn: length..<Int.max)
        }
        if editedRange.length > 0 {
            markUnhighlighted(editedRange)
        } else if length > 0 {
            markUnhighlighted(NSRange(location: min(editedRange.location, length - 1), length: 1))
        }
    }

    /// Full-width line tints for a diff buffer (empty for normal files).
    var diffBands: [(range: NSRange, color: NSColor)] = []
    /// Per-line file line numbers for a diff buffer, so the gutter numbers the
    /// change as it sits in the file rather than counting the diff from 1.
    var diffLineNumbers: [Int?] = []
    /// Foldable blocks derived from the current source.
    private(set) var codeBlocks: [CodeBlock] = []
    /// JSX tag pairs extracted from the same TSX parse used for highlighting.
    /// Stored on the document so split panes share syntax metadata while each
    /// pane independently decides which pair its caret activates.
    private(set) var jsxTagMatches: [JSXTagMatch] = []
    private var bracketIndex = EnclosingRangeIndex<BracketPair>([])
    private var bracketIndexRevision: Int?

    @discardableResult
    func cacheBracketPairs(_ pairs: () -> [BracketPair]) -> Bool {
        guard bracketIndexRevision != textRevision else { return false }
        bracketIndex = EnclosingRangeIndex(pairs().map { ($0.extent, $0) })
        bracketIndexRevision = textRevision
        return true
    }

    func enclosingBracket(at caret: Int) -> BracketPair? {
        guard bracketIndexRevision == textRevision else { return nil }
        if let previous = bracketIndex.innermost(at: caret - 1), previous.closing == caret - 1 {
            return previous
        }
        return bracketIndex.innermost(at: caret)
    }
    /// Markdown syntax characters retained in storage but collapsed by each
    /// pane's layout manager when their line is not being edited.
    /// Tab label override (diffs show "file.swift (diff)" / "… @ abc1234").
    private(set) var displayName: String?

    /// Build an in-memory document (used for git diffs).
    deinit {
        if let storageObserver { NotificationCenter.default.removeObserver(storageObserver) }
    }

    init(virtualURL: URL, text: String, displayName: String? = nil) {
        defer { observeStorageEdits() }
        self.url = virtualURL
        self.detectedLanguageSpec = nil
        self.isVirtual = true
        self.displayName = displayName
        storage = NSTextStorage(string: text)
        storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                              range: NSRange(location: 0, length: storage.length))
    }

    init(untitledURL: URL, displayName: String) {
        defer { observeStorageEdits() }
        self.url = untitledURL
        self.detectedLanguageSpec = nil
        self.displayName = displayName
        storage = NSTextStorage(string: "")
        storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                              range: NSRange(location: 0, length: 0))
    }

    init(url: URL) {
        defer { observeStorageEdits() }
        self.url = url
        self.detectedLanguageSpec = SyntaxHighlighter.spec(for: url)
        self.lastKnownDiskModificationDate = Self.modificationDate(for: url)

        let ext = url.pathExtension.lowercased()

        // Media is claimed ahead of the size gate on purpose. The limits below
        // bound what is read into a buffer, and a media file is never read: the
        // player is handed the URL and streams it. A successful size lookup
        // doubles as the existence check, so a missing file still falls through
        // to the unreadable-file message rather than to a player that fails.
        if Self.mediaExtensions.contains(ext),
           let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize {
            isMedia = true
            isVideoMedia = Self.videoExtensions.contains(ext)
            let bytes = ByteCountFormatter.string(
                fromByteCount: Int64(fileSize), countStyle: .file)
            storage = NSTextStorage(string: "\(url.lastPathComponent)  ·  \(bytes)")
            storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                                  range: NSRange(location: 0, length: storage.length))
            return
        }

        // Books take the media path for the same reason: the reader maps the
        // archive and inflates single chapters, so the whole-file limits below
        // would only stop a large book from opening at all.
        if ext == "pdf",
           let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize {
            isPDF = true
            let bytes = ByteCountFormatter.string(
                fromByteCount: Int64(fileSize), countStyle: .file)
            storage = NSTextStorage(string: "\(url.lastPathComponent)  ·  \(bytes)")
            storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                                  range: NSRange(location: 0, length: storage.length))
            return
        }

        let hasImageExtension = Self.imageExtensions.contains(ext)
        let byteLimit = hasImageExtension ? Self.maxImageFileBytes : Self.maxTextFileBytes
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize, fileSize > byteLimit {
            if !hasImageExtension,
               let handle = try? FileHandle(forReadingFrom: url) {
                defer { try? handle.close() }
                if let sample = try? handle.read(upToCount: 8192),
                   !Self.looksBinary(sample) {
                    isLargeText = true
                    largeFileByteSize = UInt64(fileSize)
                    let bytes = ByteCountFormatter.string(
                        fromByteCount: Int64(fileSize), countStyle: .file)
                    storage = NSTextStorage(string: "\(url.lastPathComponent)  ·  \(bytes)")
                    storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                                          range: NSRange(location: 0, length: storage.length))
                    return
                }
            }
            isUnsupported = true
            storage = NSTextStorage(string: Self.largeFileMessage(
                for: url, byteCount: fileSize, limit: byteLimit))
            storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                                  range: NSRange(location: 0, length: storage.length))
            return
        }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            isUnsupported = true
            storage = NSTextStorage(string: Self.unreadableMessage(for: url, error: error))
            storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                                  range: NSRange(location: 0, length: storage.length))
            return
        }
        // The file may have grown between the metadata lookup and the read.
        guard data.count <= byteLimit else {
            isUnsupported = true
            storage = NSTextStorage(string: Self.largeFileMessage(
                for: url, byteCount: data.count, limit: byteLimit))
            storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                                  range: NSRange(location: 0, length: storage.length))
            return
        }

        // Pictures preview as images, not as "unsupported binary". A corrupt
        // image must remain read-only instead of falling through to the very
        // permissive Latin-1 text decoder.
        if hasImageExtension {
            if let source = PreviewImageSource(url: url, data: data) {
                previewImage = source
                let size = "\(Int(source.pixelSize.width)) × \(Int(source.pixelSize.height))"
                let bytes = ByteCountFormatter.string(
                    fromByteCount: Int64(data.count), countStyle: .file)
                storage = NSTextStorage(
                    string: "\(url.lastPathComponent)  ·  \(size)  ·  \(bytes)")
                storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                                      range: NSRange(location: 0, length: storage.length))
                return
            }
            isUnsupported = true
            storage = NSTextStorage(
                string: Self.undisplayableImageMessage(for: url, data: data))
            storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                                  range: NSRange(location: 0, length: storage.length))
            return
        }

        var text: String
        if !Self.looksBinary(data), let decoded = Self.decodeText(data) {
            text = decoded.text
            textEncoding = decoded.encoding
        } else {
            isUnsupported = true
            text = Self.unsupportedMessage(for: url, byteCount: data.count)
        }
        let presentation = Self.presentation(of: data, text: text, url: url,
                                             spec: detectedLanguageSpec,
                                             isUnsupported: isUnsupported)
        isDisplayFormatted = presentation.isDisplayFormatted
        if presentation.isMinifiedPreview {
            isUnsupported = true
            isMinifiedPreview = true
        }
        storage = NSTextStorage(string: presentation.text)
        storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                              range: NSRange(location: 0, length: storage.length))
        recordDiskSync(byteSize: data.count)
    }

    /// What a file's bytes become on screen: the text for the buffer, plus the
    /// two flags that say the buffer is not simply the file.
    ///
    /// Opening a file and reloading one after an external write share this, and
    /// used not to. The reload checked the total size and nothing else, so a
    /// background build, a formatter or a code generator could rewrite a file
    /// that had opened as a bounded read-only preview and hand back a fully
    /// editable buffer holding the megabyte-long line the preview exists to
    /// keep out of TextKit.
    struct Presentation {
        let text: String
        let isDisplayFormatted: Bool
        let isMinifiedPreview: Bool
    }

    static func presentation(of data: Data, text decoded: String, url: URL,
                             spec: SyntaxHighlighter.LanguageSpec?,
                             isUnsupported: Bool) -> Presentation {
        // Minified JSON is unreadable for the same reason a browser refuses to
        // show it raw, so it is laid out before it reaches the buffer. This is
        // display only: `isModified` stays false, so nothing is written back
        // until the user edits the file themselves.
        var text = decoded
        var isDisplayFormatted = false
        let longestLine: Int
        if spec?.name == "json", !isUnsupported,
           Self.longestLineLength(in: data) > JSONFormatter.readableLineLength,
           data.count <= JSONFormatter.maxFormattedBytes,
           let formatted = JSONFormatter.pretty(text), formatted != text,
           JSONFormatter.worthFormatting(source: text, formatted: formatted) {
            text = formatted
            isDisplayFormatted = true
            // Measured again on the laid-out text: no amount of indenting
            // breaks a string, so one enormous value stays one enormous line.
            // A line TextKit can still lay out promptly is kept — that is the
            // whole point of formatting the file — and anything past that goes
            // back on the bounded preview path.
            let residual = Self.longestLineLength(inUTF8: text.utf8)
            longestLine = residual > JSONFormatter.maxFormattedLineLength ? residual : 0
        } else {
            longestLine = Self.longestLineLength(in: data)
        }
        // One enormous line — a source map, a minified bundle — is laid out by
        // TextKit as a single unit: 2.5 seconds of frozen main thread for a 5 MB
        // map, measured. Show a bounded prefix instead, read-only so the rest of
        // the file can never be lost by saving what is on screen.
        if longestLine > Self.maxDisplayLineLength, data.count > Self.minifiedPreviewLength {
            let prefix = String(text.prefix(Self.minifiedPreviewLength))
            return Presentation(
                text: Self.minifiedMessage(for: url, byteCount: data.count,
                                           longestLine: longestLine) + prefix,
                isDisplayFormatted: isDisplayFormatted, isMinifiedPreview: true)
        }
        return Presentation(text: text, isDisplayFormatted: isDisplayFormatted,
                            isMinifiedPreview: false)
    }

    /// Past this, a single line stops being something TextKit can lay out
    /// interactively.
    static let maxDisplayLineLength = 20_000
    /// How much of such a file is worth showing.
    static let minifiedPreviewLength = 200_000
    /// True when only a prefix is on screen.
    private(set) var isMinifiedPreview = false

    /// True when the buffer is an explanation instead of the file: a binary, a
    /// file too large to lay out, one that would not read, an EPS with nothing
    /// drawable inside it. These get a centred message rather than the text
    /// view, which would number the explanation from line 1 and put a caret in
    /// it. A minified preview is deliberately excluded — that buffer really is
    /// the file, just bounded.
    var isPlaceholder: Bool { isUnsupported && !isMinifiedPreview }
    /// True when the buffer holds a re-indented copy of the file rather than
    /// its bytes. The gutter's Git baseline is put through the same formatter,
    /// or every line of a minified file would be marked as changed.
    private(set) var isDisplayFormatted = false

    /// Longest run between newlines, straight off the bytes: a newline byte
    /// cannot appear inside a UTF-8 sequence, so this needs no decoding and
    /// costs a few milliseconds on a file that takes half a second to bridge.
    static func longestLineLength(in data: Data) -> Int {
        data.withUnsafeBytes { longestLineLength(inUTF8: $0) }
    }

    static func longestLineLength<Bytes: Sequence>(inUTF8 bytes: Bytes) -> Int
        where Bytes.Element == UInt8 {
        var longest = 0
        var current = 0
        for byte in bytes {
            if byte == 0x0A {
                longest = max(longest, current)
                current = 0
            } else {
                current += 1
            }
        }
        return max(longest, current)
    }

    private static func minifiedMessage(for url: URL, byteCount: Int,
                                        longestLine: Int) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        let lines = NumberFormatter.localizedString(
            from: NSNumber(value: longestLine), number: .decimal)
        return """
            \(url.lastPathComponent) · \(size) · longest line \(lines) characters

            This file is minified: laying it out in full would freeze the editor,
            so the first \(Self.minifiedPreviewLength / 1000) KB is shown and the
            buffer is read-only. The file on disk is untouched.

            """
    }

    /// A NUL byte in the first 8 KB is the classic "this is binary" signal —
    /// it's what git and grep use, and no valid source file contains one.
    private static func looksBinary(_ data: Data) -> Bool {
        data.prefix(8192).contains(0)
    }

    /// Why a file with a picture's extension is not on screen. An EPS that
    /// carries no preview is the one case with a real explanation — the file is
    /// not damaged and the editor is not refusing it; there is simply nothing
    /// on this operating system that can draw PostScript any more.
    private static func undisplayableImageMessage(for url: URL, data: Data) -> String {
        guard EPSContainer.isEPS(data) else {
            return unsupportedMessage(for: url, byteCount: data.count)
        }
        let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        return """
        No preview in this file

        \(url.lastPathComponent)
        \(size)

        This file holds PostScript with no embedded bitmap preview. macOS no
        longer renders PostScript, so neither Puzzle nor Preview nor Quick Look
        can show it. Re-saving it from the drawing program with a preview
        included — or as PDF — will open here.
        """
    }

    private static func unsupportedMessage(for url: URL, byteCount: Int) -> String {
        let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension.lowercased())"
        let size = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        return """
        Unsupported file type

        \(url.lastPathComponent)
        \(ext.isEmpty ? "No extension" : ext) · \(size)

        This file isn't text, so it can't be shown in the editor.
        """
    }

    private static func unreadableMessage(for url: URL, error: Error) -> String {
        """
        Unable to read file

        \(url.lastPathComponent)
        \(error.localizedDescription)

        This file is read-only in Puzzle to protect its existing contents.
        """
    }

    private static func largeFileMessage(for url: URL, byteCount: Int, limit: Int) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        let maximum = ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)
        return """
        Large file not loaded

        \(url.lastPathComponent)
        \(size) · Puzzle's in-memory editor limit is \(maximum)

        Open this file with a streaming or large-file editor to avoid excessive memory use.
        """
    }

    var name: String { url.lastPathComponent }
    var text: String { storage.string }

    /// This file's own undo history, shared by every pane that shows it and by
    /// nothing else. The window's single stack used to hold every tab's edits,
    /// so ⌘Z in one file undid the last edit made in another, out of sight.
    private(set) lazy var undoManager: UndoManager = {
        let manager = UndoManager()
        manager.levelsOfUndo = EditorPaneViewController.undoLevels(forCharacterCount: storage.length)
        return manager
    }()

    /// One replacement: a range of the text as it stands, and what goes there.
    struct Edit: Equatable {
        let range: NSRange
        let text: String
    }

    /// Exact edits available while TextKit processes the batched change.
    private(set) var replacementsInProgress: [Edit]?

    /// Posted on either side of `replace(_:)`. A pane showing the buffer breaks
    /// its typing's undo run before, and catches up with the new text after.
    static let willReplaceText = Notification.Name("PuzzleDocumentWillReplaceText")
    static let didReplaceText = Notification.Name("PuzzleDocumentDidReplaceText")

    /// Make `edits` — ascending, non-overlapping ranges of the current text —
    /// as one step that one ⌘Z in this file takes back. For edits made without
    /// a text view: a project replace reaches files no pane is showing.
    ///
    /// Returns the edits that undo it, as ranges of the new text.
    @discardableResult
    func replace(_ edits: [Edit], actionName: String = "Replace") -> [Edit] {
        guard !edits.isEmpty, !isReadOnly,
              edits.allSatisfy({ NSMaxRange($0.range) <= storage.length }) else { return [] }
        NotificationCenter.default.post(name: Self.willReplaceText, object: self)
        var undo: [Edit] = []
        var shift = 0
        replacementsInProgress = edits
        storage.beginEditing()
        for edit in edits {
            let range = NSRange(location: edit.range.location + shift, length: edit.range.length)
            let old = storage.mutableString.substring(with: range)
            storage.replaceCharacters(in: range, with: edit.text)
            let written = NSRange(location: range.location, length: (edit.text as NSString).length)
            // Inserted text takes the attributes of whatever it replaced; the
            // highlighter colours it on its next pass.
            storage.setAttributes(Theme.textAttributes(color: Theme.foreground), range: written)
            undo.append(Edit(range: written, text: old))
            shift += written.length - range.length
        }
        storage.endEditing()
        replacementsInProgress = nil
        markLocalEdit()
        undoManager.registerUndo(withTarget: self) { document in
            document.replace(undo, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        HighlightService.shared.scheduleHighlight(self)
        NotificationCenter.default.post(name: Self.didReplaceText, object: self)
        return undo
    }

    /// Refresh a generated diff without allocating a second document while an
    /// existing layout manager still owns the old one.
    /// Counts the times this buffer's content has been swapped out from under
    /// it, so a rebuild that started earlier can tell it is no longer wanted.
    private(set) var contentReplacements = 0

    func replaceVirtualContent(_ text: String, displayName: String?) {
        guard isVirtual else { return }
        contentReplacements += 1
        // An edited diff is the user's work, not a cached render. Re-opening
        // the same file must not throw it away behind their back; saving is
        // what turns it back into a plain rendered diff.
        guard !isModified else { return }
        self.displayName = displayName
        storage.setAttributedString(NSAttributedString(string: text))
        storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                              range: NSRange(location: 0, length: storage.length))
        undoManager.removeAllActions()
        invalidateLineIndex()
        diffBands.removeAll(keepingCapacity: false)
        diffLineNumbers.removeAll(keepingCapacity: false)
        codeBlocks.removeAll(keepingCapacity: false)
        jsxTagMatches.removeAll(keepingCapacity: false)
    }

    /// `refreshCodeBlocks`, unless the text is the one it last read.
    func refreshCodeBlocksIfEdited() {
        guard codeBlocksRevision != textRevision else { return }
        refreshCodeBlocks()
    }
    private var codeBlocksRevision = -1

    func refreshCodeBlocks() {
        codeBlocksRevision = textRevision
        let refreshed: [CodeBlock]
        if isVirtual || isUnsupported || isPreviewOnly {
            refreshed = []
        } else {
            refreshed = CodeBlockAnalyzer.analyze(
                text, language: languageSpec?.name)
        }
        guard refreshed != codeBlocks else { return }
        codeBlocks = refreshed
        NotificationCenter.default.post(
            name: Self.structureDidChange, object: self)
    }

    func updateJSXTagMatches(_ matches: [JSXTagMatch]) {
        guard matches != jsxTagMatches else { return }
        jsxTagMatches = matches
        NotificationCenter.default.post(
            name: Self.structureDidChange, object: self)
    }

    /// Approximate retained bytes used by this document. Attributed text costs
    /// more than its UTF-16 characters because syntax runs retain attributes,
    /// and SVG diffs carry raw before/after image data alongside the diff text.
    var estimatedMemoryCost: Int {
        let textCost = storage.length.multipliedReportingOverflow(by: 6)
        var total = textCost.overflow ? Int.max : textCost.partialValue
        if let sides = svgDiffSides {
            let svgBytes = (sides.before?.count ?? 0) + (sides.after?.count ?? 0)
            let sum = total.addingReportingOverflow(svgBytes)
            total = sum.overflow ? Int.max : sum.partialValue
        }
        let metaBytes = (cachedLineIndex?.lineCount ?? 0) * MemoryLayout<Int>.stride
            + codeBlocks.count * MemoryLayout<CodeBlock>.stride
            + jsxTagMatches.count * MemoryLayout<JSXTagMatch>.stride
            + diffBands.count * MemoryLayout<(range: NSRange, color: NSColor)>.stride
            + diffLineNumbers.count * MemoryLayout<Int?>.stride
        let sum = total.addingReportingOverflow(metaBytes)
        total = sum.overflow ? Int.max : sum.partialValue
        return max(total, 1024)
    }

    /// True when the disk changed underneath an edited buffer. Background saves
    /// defer this conflict; an explicit Save writes the current buffer.
    private(set) var hasDiskConflict = false

    /// The file changed on disk while this buffer had unsaved edits.
    static let didDetectDiskConflict = Notification.Name("PuzzleDocumentDiskConflict")

    /// Whoever is about to save has told the user and got an answer.
    func resolveDiskConflict() { hasDiskConflict = false }

    /// Throw the buffer away and take what is on disk. Only ever called after
    /// the user has been asked, since it destroys their unsaved edits.
    @discardableResult
    func discardEditsAndReloadFromDisk() -> Bool {
        isModified = false
        lastLocalEditAt = nil
        hasDiskConflict = false
        lastKnownDiskModificationDate = nil
        lastKnownDiskByteSize = nil
        lastKnownFileIdentifier = nil
        lastDiskSyncAt = nil
        return reloadFromDiskIfLatest()
    }

    /// Has the file changed since this buffer last read or wrote it? Checked at
    /// save time so a write cannot silently discard someone else's newer file.
    var diskChangedSinceLastSync: Bool {
        guard url.isFileURL, !isVirtual else { return false }
        guard let diskDate = Self.modificationDate(for: url) else { return false }
        guard let known = lastKnownDiskModificationDate else { return false }
        return diskDate > known
    }

    func save() throws {
        guard !isReadOnly else { throw SaveError.readOnly }
        // Keep the source encoding whenever the edited text can represent it.
        // If an edit introduces a character outside that encoding, UTF-8 is a
        // lossless fallback and becomes the document's encoding for later saves.
        let data: Data
        let savedEncoding: String.Encoding
        if let encoded = text.data(using: textEncoding) {
            data = encoded
            savedEncoding = textEncoding
        } else {
            guard let utf8 = text.data(using: .utf8) else {
                throw SaveError.encodingFailure
            }
            data = utf8
            savedEncoding = .utf8
        }
        // Written to the file the path leads to, not over the path itself.
        // An atomic write puts a new file where the name was, so a symbolic
        // link opened from the tree was replaced by a copy of what it pointed
        // at, and the file it pointed at never saw the edit.
        try data.write(to: url.resolvingSymlinksInPath(), options: .atomic)
        textEncoding = savedEncoding
        recordDiskSync(byteSize: data.count)
        lastLocalEditAt = nil
        isModified = false
        hasDiskConflict = false
    }

    func markLocalEdit(at date: Date = Date()) {
        // The line index is not dropped here: the storage observer has already
        // folded this edit into it, and a rebuild cost ~17ms a keystroke in an
        // 800 KB file.
        guard !isApplyingExternalChange else { return }
        if lastLocalEditAt.map({ date > $0 }) ?? true { lastLocalEditAt = date }
        isModified = true
    }

    /// Refresh clean buffers from disk while preserving unsaved local edits.
    @discardableResult
    func reloadFromDiskIfLatest(observedAt: Date = Date()) -> Bool {
        // A bounded preview is read-only, but it still tracks its file: the
        // build that minified it may well un-minify it again.
        guard url.isFileURL, !isReadOnly || isMinifiedPreview || isMarkdownPreview else { return false }
        let diskMeta = Self.diskMetadata(for: url)
        // Only fast-skip when mtime, byte size, and underlying file identity all
        // match AND the last sync was well after the file's mtime (avoiding the
        // racily-clean window on 1-second timestamp filesystems).
        if !isModified,
           let knownDate = lastKnownDiskModificationDate,
           let knownSize = lastKnownDiskByteSize,
           let knownID = lastKnownFileIdentifier,
           let syncedAt = lastDiskSyncAt,
           let diskDate = diskMeta.date,
           let diskSize = diskMeta.size,
           let diskID = diskMeta.id,
           diskDate == knownDate,
           diskSize == knownSize,
           diskID == knownID,
           abs(syncedAt.timeIntervalSince(diskDate)) >= 2.0 {
            return false
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= Self.maxTextFileBytes,
              !Self.looksBinary(data),
              let decoded = Self.decodeText(data) else { return false }

        let diskDate = diskMeta.date ?? Self.modificationDate(for: url) ?? observedAt
        // Put through the same decision the file would get if it were opened
        // now: a display-formatted buffer never equals the bytes on disk, and a
        // line too long to lay out is still too long to lay out when it arrives
        // from a background write rather than from the first read.
        let presentation = Self.presentation(of: data, text: decoded.text, url: url,
                                             spec: languageSpec, isUnsupported: false)
        let incoming = presentation.text
        if incoming == text {
            let stateChanged = isModified || lastLocalEditAt != nil
            recordDiskSync(byteSize: data.count, observedAt: observedAt,
                           metadata: (diskDate, data.count, diskMeta.id))
            lastLocalEditAt = nil
            isModified = false
            hasDiskConflict = false
            textEncoding = decoded.encoding
            return stateChanged
        }

        // Unsaved edits are the only copy that exists, so an external write
        // never replaces them. Record the conflict instead: the buffer keeps
        // what the user typed until an explicit save or reload.
        if isModified {
            // FSEvents also reports parent-directory changes and delayed events
            // from our own saves. Different buffer text alone is just an edit,
            // not evidence that the file on disk changed since the last sync.
            guard diskDate != lastKnownDiskModificationDate else { return false }
            hasDiskConflict = true
            recordDiskSync(byteSize: data.count, observedAt: observedAt,
                           metadata: (diskDate, data.count, diskMeta.id))
            NotificationCenter.default.post(name: Document.didDetectDiskConflict, object: self)
            return false
        }
        if let localEdit = lastLocalEditAt, diskDate < localEdit {
            // The local buffer is newer. Remember that this older disk version
            // has been observed; a subsequent external write gets a new date.
            recordDiskSync(byteSize: data.count, observedAt: observedAt,
                           metadata: (diskDate, data.count, diskMeta.id))
            return false
        }
        if let known = lastKnownDiskModificationDate,
           diskDate < known {
            return false
        }

        isApplyingExternalChange = true
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length),
                                  with: incoming)
        storage.setAttributes(Theme.textAttributes(color: Theme.foreground),
                              range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        isApplyingExternalChange = false
        recordDiskSync(byteSize: data.count, observedAt: observedAt,
                       metadata: (diskDate, data.count, diskMeta.id))
        // Every step in the history names ranges of the text just thrown away.
        // With one history per file this holds for a tab that is not on screen
        // too, and undoing one of them into the new text could raise.
        undoManager.removeAllActions()
        invalidateLineIndex()
        isDisplayFormatted = presentation.isDisplayFormatted
        isMinifiedPreview = presentation.isMinifiedPreview
        isUnsupported = presentation.isMinifiedPreview
        textEncoding = decoded.encoding
        lastKnownDiskModificationDate = diskDate
        lastLocalEditAt = nil
        isModified = false
        hasDiskConflict = false
        return true
    }

    /// A file's bytes as text, and the encoding they were read in — the one
    /// they are written back in.
    ///
    /// UTF-8 first. What is not UTF-8 used to be read as Latin-1 whatever it
    /// was, since Latin-1 has a character for every byte: a GBK file came up
    /// as rows of accented letters, and the first Chinese character typed
    /// into it could not be written in Latin-1, so the save fell back to
    /// UTF-8 — of the accented letters. Nothing could read the file after.
    /// The East Asian encodings are tried before Latin-1 now.
    private static func decodeText(_ data: Data) -> (text: String, encoding: String.Encoding)? {
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        if let legacy = eastAsianText(data) { return legacy }
        if let text = String(data: data, encoding: .isoLatin1) { return (text, .isoLatin1) }
        return nil
    }

    /// The encodings a file that is not UTF-8 is tried in before Latin-1:
    /// GB 18030 (which reads GBK and GB 2312), Big5, Shift JIS and EUC-KR.
    /// EUC-JP is left out — its bytes are too nearly GBK's to tell short
    /// Chinese from short Japanese.
    static let eastAsianEncodings: [String.Encoding] = {
        func encoding(_ name: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(name.rawValue)))
        }
        // Foundation's own Shift JIS, which is Windows' — the one files are
        // in. Core Foundation's constant of the same name is another, and
        // the detector does not know it: Japanese came back as GBK.
        return [encoding(.GB_18030_2000), encoding(.big5), .shiftJIS, encoding(.EUC_KR)]
    }()

    /// `data` in the East Asian encoding it is written in, if it is in one.
    ///
    /// Which one is the system's call: it weighs how likely the characters
    /// each reading gives are. Its answer is taken only when two things hold.
    /// The text goes back to the very bytes it came from, so saving leaves
    /// every character nobody touched as it was, even should the guess be
    /// wrong. And the text has a character only these scripts have: in
    /// Shift JIS every Latin-1 symbol byte is a half-width katakana on its
    /// own, and a C file whose one such byte is the © in its header would
    /// otherwise come up Japanese.
    private static func eastAsianText(_ data: Data) -> (text: String, encoding: String.Encoding)? {
        var converted: NSString?
        let candidates = eastAsianEncodings + [.isoLatin1]
        let found = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: candidates.map { NSNumber(value: $0.rawValue) },
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: false,
            ],
            convertedString: &converted, usedLossyConversion: nil)
        let encoding = String.Encoding(rawValue: found)
        guard eastAsianEncodings.contains(encoding), let text = converted as String?,
              text.unicodeScalars.contains(where: isEastAsian),
              text.data(using: encoding) == data else { return nil }
        return (text, encoding)
    }

    /// An ideograph, a kana or a hangul syllable — not the half-width forms.
    private static func isEastAsian(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF,       // hiragana, katakana
             0x3400...0x4DBF,       // ideographs, extension A
             0x4E00...0x9FFF,       // ideographs
             0xAC00...0xD7AF,       // hangul syllables
             0xF900...0xFAFF,       // compatibility ideographs
             0x20000...0x2FFFF:     // ideographs, extensions B and on
            return true
        default:
            return false
        }
    }

    /// When the file was last written. For a symbolic link that is the file
    /// it leads to: the link's own date never moves, and with it a file
    /// reached through one could change on disk without ever being seen to.
    static func modificationDate(for url: URL) -> Date? {
        let path = url.resolvingSymlinksInPath().path
        return (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate])
            as? Date
    }
}
