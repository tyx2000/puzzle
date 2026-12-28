import Foundation

/// Lightweight, language-agnostic Command-click navigation. File references
/// are resolved first; symbols then prefer the nearest declaration in the
/// current file before searching source files in the opened project.
enum DefinitionNavigator {
    struct Destination: Equatable {
        let url: URL
        let utf16Location: Int
    }

    private static let sourceExtensions: Set<String> = [
        "c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm", "swift",
        "js", "jsx", "mjs", "cjs", "ts", "tsx", "json", "css", "scss",
        "html", "htm", "xml", "py", "rb", "php", "go", "rs", "java",
        "kt", "kts", "sh", "bash", "zsh", "fish", "sql", "toml", "yaml",
        "yml", "md", "markdown"
    ]
    private static let pathExtensions = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "json", "css",
        "scss", "html", "htm", "xml", "py", "go", "rs", "c", "h", "cpp",
        "hpp", "java", "kt", "sql", "toml", "yaml", "yml", "md"
    ]
    private static let skippedDirectories: Set<String> = [
        ".git", ".build", ".obj", "build", "DerivedData", "node_modules",
        "Pods", "vendor", ".next", "dist", "coverage"
    ]

    static func resolve(text: String, sourceURL: URL, projectRoot: URL,
                        utf16Location: Int,
                        cancellation: CancellationToken? = nil,
                        maxCrossFileCandidates: Int = Int.max) -> Destination? {
        guard cancellation?.isCancelled != true else { return nil }
        let source = text as NSString
        guard source.length > 0 else { return nil }
        let location = min(max(0, utf16Location), source.length - 1)

        if let reference = pathReference(in: source, at: location),
           let destination = resolvePath(reference.value, from: sourceURL,
                                         projectRoot: projectRoot) {
            return destination
        }

        guard let symbol = symbol(at: location, in: source), symbol.value.count > 1 else {
            return nil
        }
        let matcher = DeclarationMatcher(symbol: symbol.value)
        if let range = bestDeclaration(using: matcher, in: text, near: location) {
            return Destination(url: sourceURL, utf16Location: range.location)
        }

        guard cancellation?.isCancelled != true, maxCrossFileCandidates > 0 else { return nil }
        let sourceDirectory = sourceURL.deletingLastPathComponent().standardizedFileURL
        let standardizedSource = sourceURL.standardizedFileURL
        let candidates = projectSourceFiles(in: projectRoot, cancellation: cancellation).sorted { lhs, rhs in
            let lhsSameDirectory = lhs.deletingLastPathComponent().standardizedFileURL == sourceDirectory
            let rhsSameDirectory = rhs.deletingLastPathComponent().standardizedFileURL == sourceDirectory
            if lhsSameDirectory != rhsSameDirectory { return lhsSameDirectory }
            let lhsSameExtension = lhs.pathExtension.lowercased() == sourceURL.pathExtension.lowercased()
            let rhsSameExtension = rhs.pathExtension.lowercased() == sourceURL.pathExtension.lowercased()
            if lhsSameExtension != rhsSameExtension { return lhsSameExtension }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
        var scanned = 0
        for candidate in candidates where candidate.standardizedFileURL != standardizedSource {
            if cancellation?.isCancelled == true || scanned >= maxCrossFileCandidates { return nil }
            scanned += 1
            let hit: Destination? = autoreleasepool {
                guard let values = try? candidate.resourceValues(forKeys: [.fileSizeKey]),
                      (values.fileSize ?? 0) <= 2 * 1024 * 1024,
                      let candidateText = try? String(contentsOf: candidate, encoding: .utf8),
                      let range = bestDeclaration(using: matcher, in: candidateText, near: nil) else {
                    return nil
                }
                return Destination(url: candidate, utf16Location: range.location)
            }
            if let hit { return hit }
        }
        return nil
    }

    static func hasNavigableToken(in text: String, utf16Location: Int) -> Bool {
        let source = text as NSString
        guard source.length > 0 else { return false }
        let location = min(max(0, utf16Location), source.length - 1)
        return pathReference(in: source, at: location) != nil
            || symbol(at: location, in: source) != nil
    }

    /// Exact source range painted while Command is held. Resolution still runs
    /// before the range becomes visible, so ordinary identifiers never claim
    /// to be links merely because they look like one.
    static func targetRange(in text: String, utf16Location: Int) -> NSRange? {
        let source = text as NSString
        guard source.length > 0 else { return nil }
        let location = min(max(0, utf16Location), source.length - 1)
        return pathReference(in: source, at: location)?.range
            ?? symbol(at: location, in: source)?.range
    }

    private static func pathReference(in text: NSString, at location: Int)
        -> (value: String, range: NSRange)? {
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        let lineText = text.substring(with: line) as NSString
        let local = location - line.location

        // Quoted import/require strings are the least ambiguous path form.
        for quote in ["\"", "'", "`"] {
            let scalar = (quote as NSString).character(at: 0)
            var left = local
            while left >= 0, lineText.character(at: left) != scalar { left -= 1 }
            guard left >= 0 else { continue }
            var right = max(local, left + 1)
            while right < lineText.length, lineText.character(at: right) != scalar { right += 1 }
            if right < lineText.length, left < local, local <= right {
                let range = NSRange(location: line.location + left + 1,
                                    length: right - left - 1)
                return (text.substring(with: range), range)
            }
        }

        // Also support unquoted paths such as Sources/Foo.swift:42.
        let allowed = CharacterSet.alphanumerics.union(
            CharacterSet(charactersIn: "_./@~+#:-"))
        var left = location
        while left > 0,
              let scalar = UnicodeScalar(text.character(at: left - 1)),
              allowed.contains(scalar) { left -= 1 }
        var right = location
        while right < text.length,
              let scalar = UnicodeScalar(text.character(at: right)),
              allowed.contains(scalar) { right += 1 }
        guard right > left else { return nil }
        let candidate = text.substring(with: NSRange(location: left, length: right - left))
        return candidate.contains("/") || (candidate as NSString).pathExtension.count > 0
            ? (candidate, NSRange(location: left, length: right - left)) : nil
    }

    private static func resolvePath(_ rawReference: String, from sourceURL: URL,
                                    projectRoot: URL) -> Destination? {
        var reference = rawReference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reference.isEmpty, !reference.hasPrefix("http://"),
              !reference.hasPrefix("https://") else { return nil }

        var requestedLine = 1
        if let match = reference.range(of: #"(?::|#L)(\d+)(?::\d+)?$"#,
                                       options: .regularExpression) {
            let suffix = String(reference[match])
            let digits = suffix.filter(\.isNumber)
            requestedLine = Int(digits) ?? 1
            reference.removeSubrange(match)
        }
        if let query = reference.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            reference = String(reference[..<query])
        }

        let root = projectRoot.standardizedFileURL
        let sourceDirectory = sourceURL.deletingLastPathComponent().standardizedFileURL
        var bases: [URL] = []
        if reference.hasPrefix("@/") || reference.hasPrefix("~/") {
            bases.append(root.appendingPathComponent(String(reference.dropFirst(2))))
        } else if reference.hasPrefix("/") {
            bases.append(root.appendingPathComponent(String(reference.dropFirst())))
        } else {
            bases.append(sourceDirectory.appendingPathComponent(reference))
            if !reference.hasPrefix(".") { bases.append(root.appendingPathComponent(reference)) }
        }

        for base in bases {
            for candidate in expandedPathCandidates(base) {
                let standardized = candidate.standardizedFileURL
                // Regular files only: this runs from a ⌘-hover on a serial
                // queue, and reading a fifo or a device would hold it forever.
                let values = try? standardized.resourceValues(forKeys: [.isRegularFileKey])
                guard standardized.path == root.path
                        || standardized.path.hasPrefix(root.path + "/"),
                      values?.isRegularFile == true
                else { continue }
                // Line 1 is the top of the file, which needs no reading at all,
                // and a reference with no line number resolves to exactly that.
                // Anything else reads a bounded prefix: the file being pointed
                // at can be far larger than one the editor would ever open, and
                // this path had no limit of its own.
                guard requestedLine > 1, let contents = boundedText(of: standardized) else {
                    return Destination(url: standardized, utf16Location: 0)
                }
                return Destination(url: standardized,
                                   utf16Location: location(ofLine: requestedLine, in: contents))
            }
        }
        return nil
    }

    /// As much of a file as it takes to find a line in it. A path reference can
    /// name a bundle or a data file of any size, and the whole of one used to be
    /// read into a string to count newlines in its first few lines.
    private static let maxLineLookupBytes = 2 * 1024 * 1024

    private static func boundedText(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxLineLookupBytes) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func expandedPathCandidates(_ base: URL) -> [URL] {
        var result = [base]
        if base.pathExtension.isEmpty {
            result.append(contentsOf: pathExtensions.map { base.appendingPathExtension($0) })
            result.append(contentsOf: pathExtensions.map {
                base.appendingPathComponent("index").appendingPathExtension($0)
            })
        }
        return result
    }

    private static func symbol(at location: Int, in text: NSString)
        -> (value: String, range: NSRange)? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_$"))
        var left = location
        if let scalar = UnicodeScalar(text.character(at: left)), !allowed.contains(scalar), left > 0 {
            left -= 1
        }
        while left > 0,
              let scalar = UnicodeScalar(text.character(at: left - 1)),
              allowed.contains(scalar) { left -= 1 }
        var right = left
        while right < text.length,
              let scalar = UnicodeScalar(text.character(at: right)),
              allowed.contains(scalar) { right += 1 }
        guard right > left else { return nil }
        let value = text.substring(with: NSRange(location: left, length: right - left))
        guard value.first?.isNumber != true else { return nil }
        return (value, NSRange(location: left, length: right - left))
    }

    /// Pre-compiled linear-time declaration matchers reused across every
    /// candidate file in a single `resolve(...)` lookup.
    private struct DeclarationMatcher {
        let symbol: String
        let keywordRegex: NSRegularExpression?
        let goFuncRegex: NSRegularExpression?
        let typedFuncRegex: NSRegularExpression?

        init(symbol: String) {
            self.symbol = symbol
            let escaped = NSRegularExpression.escapedPattern(for: symbol)
            keywordRegex = try? NSRegularExpression(
                pattern: #"^[\t ]*(?:(?:public|private|internal|open|static|final|export|default|async|declare|override|mutating|nonmutating)[\t ]+)*(?:func|function|class|struct|enum|protocol|actor|typealias|interface|type|def|fn|trait|const|let|var|namespace|module)[\t ]+("# + escaped + #")\b"#)
            goFuncRegex = try? NSRegularExpression(
                pattern: #"^[\t ]*func(?:[\t ]*\([^\n)]*\)[\t ]*|[\t ]+)("# + escaped + #")[\t ]*\("#)
            // First token must begin with an identifier character (rejecting
            // block-comment `* ...` lines); subsequent non-whitespace tokens
            // allow generics/templates/arrays with possessive quantifiers so
            // backtracking stays O(tokens) on long prose lines.
            typedFuncRegex = try? NSRegularExpression(
                pattern: #"^[\t ]*[A-Za-z_][A-Za-z0-9_<>,:*&?\[\]]*+[\t ]++(?:[A-Za-z0-9_<>,:*&?\[\]]++[\t ]++)*[*&]*+("# + escaped + #")[\t ]*\([^;\n]*\)[\t ]*(?:\{|$)"#)
        }
    }

    static func bestDeclarationForTesting(of symbol: String, in text: String,
                                          near location: Int? = nil) -> NSRange? {
        bestDeclaration(using: DeclarationMatcher(symbol: symbol), in: text, near: location)
    }

    private static func bestDeclaration(using matcher: DeclarationMatcher, in text: String,
                                        near location: Int?) -> NSRange? {
        let ns = text as NSString
        guard ns.length > 0, !matcher.symbol.isEmpty else { return nil }
        var matches: [NSRange] = []
        var searchLocation = 0
        while searchLocation < ns.length {
            let found = ns.range(of: matcher.symbol, options: [],
                                 range: NSRange(location: searchLocation,
                                                length: ns.length - searchLocation))
            guard found.location != NSNotFound else { break }
            let lineRange = ns.lineRange(for: found)
            searchLocation = NSMaxRange(lineRange)

            // Skip lines where the symbol appears far past any plausible modifier/return-type prefix.
            guard found.location - lineRange.location <= 512 else { continue }

            var lineEnd = NSMaxRange(lineRange)
            while lineEnd > lineRange.location {
                let ch = ns.character(at: lineEnd - 1)
                if ch == 0x0A || ch == 0x0D { lineEnd -= 1 } else { break }
            }
            let lineLen = lineEnd - lineRange.location
            guard lineLen > 0 else { continue }

            let prefixLen = min(lineLen, max(1024, (NSMaxRange(found) - lineRange.location) + 64))
            let prefix = ns.substring(with: NSRange(location: lineRange.location, length: prefixLen))
            let prefixRange = NSRange(location: 0, length: prefixLen)

            var matchedToken: NSRange?
            if let m = matcher.keywordRegex?.firstMatch(in: prefix, range: prefixRange),
               m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound {
                matchedToken = m.range(at: 1)
            } else if let m = matcher.goFuncRegex?.firstMatch(in: prefix, range: prefixRange),
                      m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound {
                matchedToken = m.range(at: 1)
            } else if lineLen <= 4096 {
                let fullLine = lineLen == prefixLen
                    ? prefix
                    : ns.substring(with: NSRange(location: lineRange.location, length: lineLen))
                let fullRange = NSRange(location: 0, length: lineLen)
                if let m = matcher.typedFuncRegex?.firstMatch(in: fullLine, range: fullRange),
                   m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound {
                    matchedToken = m.range(at: 1)
                }
            }

            if let token = matchedToken {
                matches.append(NSRange(location: lineRange.location + token.location,
                                       length: token.length))
            }
        }
        guard !matches.isEmpty else { return nil }
        guard let location else { return matches.first }
        let preceding = matches.filter { $0.location <= location }
        return preceding.max { $0.location < $1.location }
            ?? matches.min { abs($0.location - location) < abs($1.location - location) }
    }

    private static func projectSourceFiles(
        in root: URL, cancellation: CancellationToken? = nil
    ) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let requestedRoot = root.standardizedFileURL
        let resolvedRootPrefix = requestedRoot.resolvingSymlinksInPath().path + "/"
        var result: [URL] = []
        while result.count < 20_000 {
            if cancellation?.isCancelled == true { return [] }
            let keepGoing: Bool = autoreleasepool {
                guard let url = enumerator.nextObject() as? URL else { return false }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory == true {
                    if skippedDirectories.contains(url.lastPathComponent)
                        || url.lastPathComponent.hasSuffix(".noindex") {
                        enumerator.skipDescendants()
                    }
                    return true
                }
                if sourceExtensions.contains(url.pathExtension.lowercased()) {
                    result.append(preservingRootSpelling(
                        of: url, requestedRoot: requestedRoot,
                        resolvedRootPrefix: resolvedRootPrefix))
                }
                return true
            }
            if !keepGoing { break }
        }
        return result
    }

    /// FileManager canonicalizes `/var` to `/private/var` (and may do the same
    /// for a symlinked project root). Keep destinations in the spelling used by
    /// the editor so Command-click activates an existing tab instead of opening
    /// a duplicate URL for the same file.
    private static func preservingRootSpelling(
        of url: URL, requestedRoot: URL, resolvedRootPrefix: String
    ) -> URL {
        let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedURL.path.hasPrefix(resolvedRootPrefix) else { return url }
        let relative = String(resolvedURL.path.dropFirst(resolvedRootPrefix.count))
        return requestedRoot.appendingPathComponent(relative)
    }

    private static func location(ofLine requestedLine: Int, in text: String) -> Int {
        guard requestedLine > 1 else { return 0 }
        let ns = text as NSString
        var line = 1
        var location = 0
        while location < ns.length, line < requestedLine {
            let range = ns.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            line += 1
        }
        return min(location, ns.length)
    }
}
