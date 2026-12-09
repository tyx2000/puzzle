import Foundation

/// Logical lines and their terminators, independent of TextKit's visual wraps.
enum LineEditing {
    struct Edit {
        let range: NSRange
        let text: String
        var delta: Int { text.utf16.count - range.length }
    }

    struct Plan {
        var edits: [Edit] = []
        var selections: [NSRange]
    }

    enum Action { case delete, duplicate, move(up: Bool) }

    static func selectedLines(_ selection: NSRange, in source: NSString) -> NSRange {
        let first = line(at: selection.location, in: source)
        let last = line(at: selection.location + max(0, selection.length - 1), in: source)
        return NSUnionRange(first, last)
    }

    static func line(at offset: Int, in source: NSString) -> NSRange {
        source.lineRange(for: NSRange(location: min(offset, source.length), length: 0))
    }

    static func contentEnd(of lines: NSRange, in source: NSString) -> Int {
        var end = NSMaxRange(lines)
        if end > lines.location, source.character(at: end - 1) == 0x0A { end -= 1 }
        if end > lines.location, source.character(at: end - 1) == 0x0D { end -= 1 }
        return end
    }

    static func newline(for lines: NSRange, in source: NSString) -> String {
        let own = terminator(of: lines, in: source)
        if !own.isEmpty { return own }
        guard lines.location > 0 else { return "\n" }
        let earlier = terminator(of: line(at: lines.location - 1, in: source), in: source)
        return earlier.isEmpty ? "\n" : earlier
    }

    private static func terminator(of lines: NSRange, in source: NSString) -> String {
        let end = contentEnd(of: lines, in: source)
        return source.substring(with: NSRange(location: end, length: NSMaxRange(lines) - end))
    }

    private struct Group {
        var lines: NSRange
        var selectionIDs: [Int]
    }

    static func plan(_ action: Action, selections: [NSRange], source: NSString) -> Plan {
        var groups: [Group] = []
        for id in selections.indices.sorted(by: { selections[$0].location < selections[$1].location }) {
            let lines = selectedLines(selections[id], in: source)
            if let last = groups.indices.last, lines.location <= NSMaxRange(groups[last].lines) {
                groups[last].lines = NSUnionRange(groups[last].lines, lines)
                groups[last].selectionIDs.append(id)
            } else {
                groups.append(Group(lines: lines, selectionIDs: [id]))
            }
        }

        var result = Plan(selections: selections)
        var shift = 0
        for group in groups {
            let lines = group.lines
            let end = contentEnd(of: lines, in: source)
            let edit: Edit
            let newStart: Int
            let newLength: Int
            switch action {
            case .delete:
                var start = lines.location
                if end == source.length, start > 0 {
                    start = contentEnd(of: line(at: start - 1, in: source), in: source)
                }
                guard NSMaxRange(lines) > start else { continue }
                edit = Edit(range: NSRange(location: start, length: NSMaxRange(lines) - start), text: "")
                newStart = start
                newLength = 0
            case .duplicate:
                let copy = source.substring(with: NSRange(location: lines.location, length: end - lines.location))
                let separator = newline(for: lines, in: source)
                edit = Edit(range: NSRange(location: end, length: 0), text: separator + copy)
                newStart = end + separator.utf16.count
                newLength = lines.length
            case .move(let up):
                guard let move = move(lines, up: up, in: source) else { continue }
                (edit, newStart, newLength) = move
            }
            for id in group.selectionIDs {
                let range = selections[id]
                let start = min(range.location - lines.location, newLength)
                let end = min(NSMaxRange(range) - lines.location, newLength)
                result.selections[id] = NSRange(location: newStart + start + shift, length: end - start)
            }
            shift += edit.delta
            result.edits.append(edit)
        }
        return result
    }

    private static func move(_ lines: NSRange, up: Bool, in source: NSString) -> (Edit, Int, Int)? {
        guard up ? lines.location > 0 : NSMaxRange(lines) < source.length else { return nil }
        let neighbor = line(at: up ? lines.location - 1 : NSMaxRange(lines), in: source)
        let first = up ? neighbor : lines
        let second = up ? lines : neighbor
        let firstEnd = contentEnd(of: first, in: source)
        let secondEnd = contentEnd(of: second, in: source)
        let a = source.substring(with: NSRange(location: first.location, length: firstEnd - first.location))
        let b = source.substring(with: NSRange(location: second.location, length: secondEnd - second.location))
        let between = terminator(of: first, in: source)
        let trailing = terminator(of: second, in: source)
        let edit = Edit(range: NSUnionRange(first, second), text: b + between + a + trailing)
        return up
            ? (edit, first.location, b.utf16.count + between.utf16.count)
            : (edit, first.location + b.utf16.count + between.utf16.count, a.utf16.count + trailing.utf16.count)
    }
}
