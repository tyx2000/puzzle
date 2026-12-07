import Foundation

/// Cached UTF-16 ranges for one element. Tree-sitter owns pairing and
/// nesting; views only use these immutable ranges to decide what to paint.
struct JSXTagMatch: Equatable {
    enum Kind: Equatable {
        case paired
        case selfClosing
    }

    let kind: Kind
    let openingTagRange: NSRange
    let closingHeadRange: NSRange?
    let openingAngleRange: NSRange
    /// `<Button`, `<UI.Button`, or the complete `<>` fragment opener.
    let openingHeadRange: NSRange
    let openingTerminatorRange: NSRange
    let closingTerminatorRange: NSRange

    var closingTagRange: NSRange? {
        closingHeadRange.map {
            NSRange(location: $0.location, length: NSMaxRange(closingTerminatorRange) - $0.location)
        }
    }
    var extent: Range<Int> { openingTagRange.location..<NSMaxRange(closingTerminatorRange) }

    func movingRanges(_ move: (NSRange) -> NSRange?) -> JSXTagMatch? {
        guard let angle = move(openingAngleRange), let head = move(openingHeadRange),
              let openEnd = move(openingTerminatorRange), let closeEnd = move(closingTerminatorRange)
        else { return nil }
        let close = closingHeadRange.flatMap(move)
        guard closingHeadRange == nil || close != nil else { return nil }
        let opening = NSRange(location: angle.location, length: NSMaxRange(openEnd) - angle.location)
        return JSXTagMatch(kind: kind, openingTagRange: opening, closingHeadRange: close,
                           openingAngleRange: angle, openingHeadRange: head,
                           openingTerminatorRange: openEnd, closingTerminatorRange: closeEnd)
    }
}

/// Extracts paired and self-closing tags from the syntax tree that was
/// already produced for highlighting. No second parse is performed.
enum JSXTagMatcher {
    static func matches(in root: TSNode, language: String, bytes: UnsafeBufferPointer<UInt8>,
                        mapper: ByteMapper) -> [JSXTagMatch] {
        var result: [JSXTagMatch] = []

        // An explicit stack, not recursion: syntax-tree depth follows the
        // source, and `a + b + c + …` nests one binary expression per term.
        // A few thousand of them — 48 KB of ordinary generated .tsx, well
        // under every size limit the editor applies — walked the main thread
        // straight into its stack guard and took the app down with it.
        var stack: [TSNode] = [root]
        while let node = stack.popLast() {
            switch String(cString: ts_node_type(node)) {
            case "jsx_element":
                if let open = child(node, field: "open_tag"),
                   let close = child(node, field: "close_tag"),
                   let match = pairedMatch(open, close, openingName: child(open, field: "name"),
                                           closingName: child(close, field: "name"),
                                           bytes: bytes, mapper: mapper) {
                    result.append(match)
                }
            case "element", "script_element", "style_element":
                let count = ts_node_named_child_count(node)
                if count >= 2 {
                    let open = ts_node_named_child(node, 0)
                    let close = ts_node_named_child(node, count - 1)
                    let (openingType, closingType) = language == "xml"
                        ? ("STag", "ETag") : ("start_tag", "end_tag")
                    if String(cString: ts_node_type(open)) == openingType,
                       String(cString: ts_node_type(close)) == closingType,
                       let name = firstNamedChild(of: open), let endName = firstNamedChild(of: close),
                       let match = pairedMatch(open, close, openingName: name, closingName: endName,
                                               ignoringCase: language == "html",
                                               bytes: bytes, mapper: mapper) {
                        result.append(match)
                    }
                }
            case "jsx_self_closing_element", "self_closing_tag", "EmptyElemTag":
                if let match = selfClosingMatch(node, bytes: bytes, mapper: mapper) {
                    result.append(match)
                }
            default:
                break
            }

            // Pushed back to front so children come off the stack in source
            // order: this walk is a pre-order traversal and callers rely on
            // matches arriving in the order they appear in the file.
            var index = ts_node_named_child_count(node)
            while index > 0 {
                index -= 1
                stack.append(ts_node_named_child(node, index))
            }
        }
        return result
    }

    private static func pairedMatch(_ opening: TSNode, _ closing: TSNode,
                                    openingName: TSNode?, closingName: TSNode?, ignoringCase: Bool = false,
                                    bytes: UnsafeBufferPointer<UInt8>,
                                    mapper: ByteMapper) -> JSXTagMatch? {
        guard !ts_node_has_error(opening), !ts_node_has_error(closing),
              namesMatch(openingName, closingName, ignoringCase: ignoringCase, bytes: bytes),
              let openingTag = range(of: opening, mapper: mapper),
              let openingStart = delimiterRange(atByte: Int(ts_node_start_byte(opening)),
                                                expected: 0x3C,
                                                bytes: bytes, mapper: mapper),
              let openingHead = headRange(of: opening, name: openingName, mapper: mapper),
              let closingHead = headRange(of: closing, name: closingName, mapper: mapper),
              let openingEnd = endingDelimiterRange(of: opening, bytes: bytes,
                                                     mapper: mapper),
              let closingEnd = endingDelimiterRange(of: closing, bytes: bytes,
                                                     mapper: mapper) else { return nil }

        return JSXTagMatch(kind: .paired,
                           openingTagRange: openingTag,
                           closingHeadRange: closingHead,
                           openingAngleRange: openingStart,
                           openingHeadRange: openingHead,
                           openingTerminatorRange: openingEnd,
                           closingTerminatorRange: closingEnd)
    }

    private static func selfClosingMatch(_ element: TSNode,
                                         bytes: UnsafeBufferPointer<UInt8>,
                                         mapper: ByteMapper) -> JSXTagMatch? {
        guard !ts_node_has_error(element),
              let whole = range(of: element, mapper: mapper) else { return nil }
        let start = Int(ts_node_start_byte(element))
        let end = Int(ts_node_end_byte(element))
        guard start >= 0, end >= start + 3, end <= bytes.count,
              bytes[start] == 0x3C, bytes[end - 2] == 0x2F, bytes[end - 1] == 0x3E,
              let opening = delimiterRange(atByte: start, expected: 0x3C,
                                           bytes: bytes, mapper: mapper),
              let closing = delimiterRange(atByte: end - 1, expected: 0x3E,
                                           bytes: bytes, mapper: mapper) else { return nil }

        return JSXTagMatch(kind: .selfClosing,
                           openingTagRange: whole,
                           closingHeadRange: nil,
                           openingAngleRange: opening,
                           openingHeadRange: opening,
                           openingTerminatorRange: closing,
                           closingTerminatorRange: closing)
    }

    private static func namesMatch(_ openingName: TSNode?, _ closingName: TSNode?, ignoringCase: Bool,
                                   bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        switch (openingName, closingName) {
        case (nil, nil):
            return true // React fragment: <>...</>
        case let (lhs?, rhs?):
            let lhsStart = Int(ts_node_start_byte(lhs))
            let lhsEnd = Int(ts_node_end_byte(lhs))
            let rhsStart = Int(ts_node_start_byte(rhs))
            let rhsEnd = Int(ts_node_end_byte(rhs))
            guard lhsStart >= 0, rhsStart >= 0,
                  lhsEnd <= bytes.count, rhsEnd <= bytes.count,
                  lhsStart <= lhsEnd, rhsStart <= rhsEnd,
                  lhsEnd - lhsStart == rhsEnd - rhsStart else { return false }
            let lhs = bytes[lhsStart..<lhsEnd], rhs = bytes[rhsStart..<rhsEnd]
            if !ignoringCase { return lhs.elementsEqual(rhs) }
            func lower(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
            return lhs.elementsEqual(rhs, by: { lower($0) == lower($1) })
        default:
            return false
        }
    }

    private static func child(_ node: TSNode, field: String) -> TSNode? {
        let found = field.withCString {
            ts_node_child_by_field_name(node, $0, UInt32(strlen($0)))
        }
        return ts_node_is_null(found) ? nil : found
    }

    private static func firstNamedChild(of node: TSNode) -> TSNode? {
        let child = ts_node_named_child(node, 0)
        return ts_node_is_null(child) ? nil : child
    }

    private static func range(of node: TSNode, mapper: ByteMapper) -> NSRange? {
        range(fromByte: Int(ts_node_start_byte(node)),
              toByte: Int(ts_node_end_byte(node)), mapper: mapper)
    }

    private static func headRange(of tag: TSNode, name: TSNode?,
                                  mapper: ByteMapper) -> NSRange? {
        let start = Int(ts_node_start_byte(tag))
        if let name {
            return range(fromByte: start, toByte: Int(ts_node_end_byte(name)),
                         mapper: mapper)
        }
        // A fragment has no name, so its complete delimiter is the head.
        return range(of: tag, mapper: mapper)
    }

    private static func range(fromByte start: Int, toByte end: Int,
                              mapper: ByteMapper) -> NSRange? {
        guard let lower = mapper.utf16(forByte: start),
              let upper = mapper.utf16(forByte: end), upper >= lower else { return nil }
        return NSRange(location: lower, length: upper - lower)
    }

    private static func endingDelimiterRange(of node: TSNode,
                                             bytes: UnsafeBufferPointer<UInt8>,
                                             mapper: ByteMapper) -> NSRange? {
        let end = Int(ts_node_end_byte(node))
        guard end > 0 else { return nil }
        return delimiterRange(atByte: end - 1, expected: 0x3E,
                              bytes: bytes, mapper: mapper)
    }

    private static func delimiterRange(atByte byte: Int, expected: UInt8,
                                       bytes: UnsafeBufferPointer<UInt8>,
                                       mapper: ByteMapper) -> NSRange? {
        guard bytes.indices.contains(byte), bytes[byte] == expected,
              let lower = mapper.utf16(forByte: byte),
              let upper = mapper.utf16(forByte: byte + 1) else { return nil }
        return NSRange(location: lower, length: upper - lower)
    }
}
