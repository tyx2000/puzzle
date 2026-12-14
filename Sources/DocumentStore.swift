import AppKit

/// Registry of open documents, keyed by URL.
final class DocumentStore {
    static let shared = DocumentStore()
    private var docs: [URL: Document] = [:]
    /// Pane identities currently holding each URL as an open tab. This is
    /// process-wide, unlike a window's local pane list.
    private var owners: [URL: Set<ObjectIdentifier>] = [:]
    /// Least-recently-used first.
    private var order: [URL] = []

    static let diffScheme = "puzzle-diff"
    static let untitledScheme = "puzzle-untitled"
    private var nextUntitledNumber = 1

    func makeUntitledDocument() -> Document {
        let number = nextUntitledNumber
        nextUntitledNumber += 1
        let url = URL(string: "\(Self.untitledScheme)://buffer/\(number)")!
        let title = number == 1 ? "Untitled" : "Untitled \(number)"
        let doc = Document(untitledURL: url, displayName: title)
        docs[url] = doc
        touch(url)
        return doc
    }

    /// How many file buffers to keep in memory at once.
    ///
    /// Buffers cost roughly twice their text size and, once allocated, macOS's
    /// allocator never hands the pages back — phys_footprint is a high-water
    /// mark. Leaving every file ever opened in memory meant a long session only
    /// grew. Tabs stay open; their text is re-read from disk on return, which
    /// is far cheaper than the memory it saves.
    var maxCachedDocuments = 12
    /// Count alone is not enough: decoded images and large attributed buffers
    /// can make twelve documents enormous.
    var maxCachedBytes = 24 * 1024 * 1024

    /// Whether a buffer is currently held (tests / diagnostics).
    func documentIsCached(_ url: URL) -> Bool { docs[url] != nil }
    func isRebuildableForTesting(_ url: URL) -> Bool { isRegenerable(url) }
    func cachedDocument(for url: URL) -> Document? { docs[url] }

    /// The buffer held for a file, however its URL is spelled. Search builds
    /// its URLs from the project folder; a tab may hold the same file by
    /// another spelling — a `/private/var` the enumerator resolved, say — and
    /// editing a second buffer of it would leave the tab's copy stale.
    func cachedDocument(forFileAt url: URL) -> Document? {
        if let exact = docs[url] { return exact }
        guard url.isFileURL else { return nil }
        let path = url.standardizedFileURL.path
        let name = url.lastPathComponent
        let candidates = docs.values.filter {
            $0.url.isFileURL && !$0.isVirtual && $0.url.lastPathComponent == name
        }
        if let same = candidates.first(where: { $0.url.standardizedFileURL.path == path }) {
            return same
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        return candidates.first {
            $0.url.standardizedFileURL.resolvingSymlinksInPath().path == resolved
        }
    }

    /// Buffers handed in by `adopt` that nothing has coloured yet.
    private var uncoloured: Set<URL> = []

    /// Hold a buffer made outside the store — a file a project replace edited
    /// without anyone opening it — so its undo is there if the file is opened
    /// next. It is coloured when a pane first asks for it, not now: a replace
    /// across hundreds of files would otherwise parse every one of them.
    func adopt(_ document: Document) {
        guard docs[document.url] == nil else { return }
        docs[document.url] = document
        uncoloured.insert(document.url)
        touch(document.url)
        evictIfNeeded(excluding: document.url)
    }

    /// Bring a clean buffer up to date with its file before something acts on
    /// its text. File events arrive late, and a buffer that has not heard of
    /// the latest write would hand an edit the old text — then write it back
    /// over the new.
    func refreshFromDisk(_ document: Document) {
        guard !document.isModified, document.reloadFromDiskIfLatest() else { return }
        HighlightService.shared.highlight(document)
        NotificationCenter.default.post(name: Document.didReloadFromDisk, object: document)
    }

    var cachedBytes: Int { docs.values.reduce(0) { $0 + $1.estimatedMemoryCost } }

    /// Immutable copies of current unsaved text inside a project. Project
    /// search runs off the main thread, so its worker must not read directly
    /// from `NSTextStorage`. Clean files need no copy because disk is current.
    func modifiedTextSnapshots(in directory: URL) -> [(url: URL, text: String)] {
        let root = directory.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return docs.values.compactMap { doc in
            guard doc.isModified, !doc.isReadOnly, doc.url.isFileURL,
                  doc.url.standardizedFileURL.path.hasPrefix(prefix) else { return nil }
            return (doc.url, doc.text)
        }
    }

    /// Reconcile cached documents touched by a coalesced FSEvents batch. An
    /// atomic writer often reports a temporary sibling plus a directory event,
    /// so files sharing that directory are considered candidates as well.
    @discardableResult
    func reloadExternalChanges(at changedURLs: [URL], observedAt: Date = Date()) -> [URL] {
        guard !changedURLs.isEmpty else { return [] }
        let changes = changedURLs.map { $0.standardizedFileURL }
        var reloaded: [URL] = []
        for document in docs.values {
            let file = document.url.standardizedFileURL
            let parent = file.deletingLastPathComponent()
            let affected = changes.contains { change in
                change == file || change == parent
                    || change.deletingLastPathComponent() == parent
                    || file.path.hasPrefix(change.path.hasSuffix("/")
                        ? change.path : change.path + "/")
            }
            guard affected, document.reloadFromDiskIfLatest(observedAt: observedAt) else {
                continue
            }
            HighlightService.shared.highlight(document)
            NotificationCenter.default.post(name: Document.didReloadFromDisk,
                                            object: document)
            reloaded.append(document.url)
        }
        return reloaded
    }

    /// Whether some pane has the file as a tab, where an unsaved edit is seen.
    func isOpenInTab(_ url: URL) -> Bool { owners[url] != nil }

    func isOpenInAnotherTab(_ url: URL, excluding owner: AnyObject) -> Bool {
        let identifier = ObjectIdentifier(owner)
        return owners[url]?.contains { $0 != identifier } == true
    }

    func registerOpen(_ url: URL, owner: AnyObject) {
        owners[url, default: []].insert(ObjectIdentifier(owner))
    }

    func unregisterOpen(_ url: URL, owner: AnyObject) {
        let identifier = ObjectIdentifier(owner)
        owners[url]?.remove(identifier)
        if owners[url]?.isEmpty == true { owners.removeValue(forKey: url) }
        guard owners[url] == nil else { return }
        releaseUnowned(url)
    }

    func document(for url: URL) -> Document {
        if let existing = docs[url] {
            touch(url)
            if uncoloured.remove(url) != nil { HighlightService.shared.highlight(existing) }
            return existing
        }
        uncoloured.remove(url)
        // A diff tab whose buffer was released must not be read from disk — its
        // URL is synthetic. It is not lost either: the URL names the repository,
        // the path and, for history, the commit, which is everything the diff is
        // made of, so it is built again here.
        if url.scheme == Self.diffScheme {
            guard let provider = virtualContentProvider else {
                return setVirtualDocument(url: url, text: "No diff available.\n",
                                          displayName: Self.diffName(for: url))
            }
            // The rebuild runs Git, and this getter is called from a tab
            // activation on the main thread — a repository with a textconv or
            // an external diff helper would stall the whole window here. The
            // buffer comes back immediately and fills itself in.
            let placeholder = setVirtualDocument(
                url: url, text: "Rebuilding this diff…\n",
                displayName: Self.diffName(for: url))
            let generation = placeholder.contentReplacements
            GitService.workQueue.async { [weak self, weak placeholder] in
                let content = provider(url)
                DispatchQueue.main.async {
                    guard let self, let placeholder, self.docs[url] === placeholder,
                          placeholder.contentReplacements == generation else { return }
                    placeholder.replaceVirtualContent(content?.text ?? "No diff available.\n",
                                                      displayName: content?.displayName
                                                        ?? Self.diffName(for: url))
                    placeholder.svgDiffSides = content?.svgSides
                    HighlightService.shared.highlight(placeholder)
                    NotificationCenter.default.post(name: Document.didRebuildDiff,
                                                    object: placeholder)
                }
            }
            return placeholder
        }
        let doc = Document(url: url)
        docs[url] = doc
        touch(url)
        HighlightService.shared.highlight(doc)
        // The caller has not attached its layout manager yet, so explicitly
        // protect the document it is about to display from evicting itself.
        evictIfNeeded(excluding: url)
        return doc
    }

    private func touch(_ url: URL) {
        order.removeAll { $0 == url }
        order.append(url)
    }

    /// Drop the least-recently-used buffers once over the cap.
    ///
    /// Three things are never evicted, and each would be a bug if it were:
    ///   * modified documents — the edits exist only in the buffer;
    ///   * virtual documents (git diffs) — synthetic URLs, nothing to re-read;
    ///   * documents whose storage is attached to a layout manager, i.e. the
    ///     buffer a pane is displaying right now.
    private func evictIfNeeded(excluding protectedURL: URL? = nil) {
        guard docs.count > maxCachedDocuments || cachedBytes > maxCachedBytes else { return }
        for url in order {
            guard docs.count > maxCachedDocuments || cachedBytes > maxCachedBytes else { break }
            guard url != protectedURL else { continue }
            guard let doc = docs[url] else { continue }
            guard !doc.isModified, !doc.isUntitled else { continue }
            guard !doc.isVirtual || isRegenerable(url) else { continue }
            guard doc.storage.layoutManagers.isEmpty else { continue }
            HighlightService.shared.cancelPending(for: url)
            docs.removeValue(forKey: url)
        }
        order = order.filter { docs[$0] != nil }
        let stillNeeded = Set(docs.values.compactMap { $0.languageSpec?.name })
        HighlightService.shared.evictUnused(keeping: stillNeeded)
    }

    /// What a diff's tab is called, for a commit's file or a working-tree file.
    static func diffName(path: String, commit: String?) -> String {
        let name = (path as NSString).lastPathComponent
        if let commit, !commit.isEmpty { return "\(name) @ \(commit)" }
        return "\(name) (diff)"
    }

    /// The same, from the tab's URL: it names the file and any commit, so a
    /// buffer gone or still being built has the name it will come back with.
    static func diffName(for url: URL) -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        guard let path = items?.first(where: { $0.name == "path" })?.value, !path.isEmpty else {
            return url.lastPathComponent + " (diff)"
        }
        return diffName(path: path, commit: items?.first { $0.name == "commit" }?.value)
    }

    /// Register (or replace) an in-memory document, e.g. a git diff. Replacing
    /// matters because re-clicking a file should show its *current* diff.
    /// What a synthetic URL stands for, rebuilt from the URL alone.
    struct VirtualContent {
        let text: String
        let displayName: String?
        /// Set when the diff is about an SVG: the pane draws both versions
        /// above the diff text.
        let svgSides: SVGDiffSides?
    }

    /// Registered once at launch. Its presence is what allows a virtual buffer
    /// to be evicted at all: a buffer that cannot be rebuilt must not be
    /// dropped, because there is nowhere to read it back from.
    var virtualContentProvider: ((URL) -> VirtualContent?)?

    /// Synthetic buffers that only their owner can fill: a file history's tab,
    /// whose URL has the diff scheme but names no diff. Dropped, it came back
    /// as `git diff` of a commit called "file-history-table", and its tab took
    /// that buffer's name.
    private var unrebuildable: Set<URL> = []

    /// A synthetic buffer may be dropped only if it can be built again.
    private func isRegenerable(_ url: URL) -> Bool {
        url.scheme == Self.diffScheme && virtualContentProvider != nil
            && !unrebuildable.contains(url)
    }

    /// `rebuildable` false keeps the buffer until its tab lets it go: nothing
    /// can read it back from its URL.
    @discardableResult
    func setVirtualDocument(url: URL, text: String, displayName: String? = nil,
                            rebuildable: Bool = true) -> Document {
        if rebuildable { unrebuildable.remove(url) } else { unrebuildable.insert(url) }
        if let existing = docs[url], existing.isVirtual {
            existing.replaceVirtualContent(text, displayName: displayName)
            touch(url)
            HighlightService.shared.highlight(existing)
            return existing
        }
        let doc = Document(virtualURL: url, text: text, displayName: displayName)
        docs[url] = doc
        touch(url)
        HighlightService.shared.highlight(doc)
        // Diff buffers count against the same budget as any other, and this is
        // the only place they arrive: without this, a session spent reading
        // diffs and opening no ordinary file never reached the budget at all.
        evictIfNeeded(excluding: url)
        return doc
    }

    /// Drop a document once no pane has it open, and release any grammar that
    /// no remaining document needs (parser tables + compiled queries are large).
    func release(_ url: URL, stillOpen: Bool) {
        guard !stillOpen else { return }
        guard owners[url] == nil else { return }
        releaseUnowned(url)
    }

    private func releaseUnowned(_ url: URL) {
        guard docs[url]?.storage.layoutManagers.isEmpty ?? true else { return }
        HighlightService.shared.cancelPending(for: url)
        docs.removeValue(forKey: url)
        order.removeAll { $0 == url }
        unrebuildable.remove(url)
        let stillNeeded = Set(docs.values.compactMap { $0.languageSpec?.name })
        HighlightService.shared.evictUnused(keeping: stillNeeded)
    }

    /// Re-apply font / line-height settings to every open buffer.
    func reapplyDisplaySettings() {
        for doc in docs.values { HighlightService.shared.highlight(doc) }
    }

    /// Discard every clean, non-virtual buffer not currently displayed. Tabs
    /// retain their URLs and transparently reload these documents when selected.
    func releaseTransientMemory() {
        for (url, doc) in docs {
            guard !doc.isModified, !doc.isUntitled, doc.storage.layoutManagers.isEmpty,
                  !doc.isVirtual || isRegenerable(url) else { continue }
            HighlightService.shared.cancelPending(for: url)
            docs.removeValue(forKey: url)
        }
        order = order.filter { docs[$0] != nil }
        HighlightService.shared.discardParseTrees()
        let stillNeeded = Set(docs.values.compactMap { $0.languageSpec?.name })
        HighlightService.shared.evictUnused(keeping: stillNeeded)
    }
}
