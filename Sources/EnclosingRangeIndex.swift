import Foundation

/// Finds the innermost of a set of nested or disjoint source ranges.
struct EnclosingRangeIndex<Value> {
    private struct Entry {
        let range: Range<Int>
        let value: Value
        let parent: Int?
    }

    private let entries: [Entry]

    init(_ ranges: [(Range<Int>, Value)]) {
        var entries: [Entry] = []
        var nesting: [Int] = []
        for (range, value) in ranges.sorted(by: {
            $0.0.lowerBound == $1.0.lowerBound
                ? $0.0.upperBound > $1.0.upperBound
                : $0.0.lowerBound < $1.0.lowerBound
        }) {
            while let last = nesting.last, entries[last].range.upperBound <= range.lowerBound {
                nesting.removeLast()
            }
            // An incomplete parse can produce crossing ranges. Use the enclosing
            // range already on the stack until the source has a proper pair.
            if let last = nesting.last, entries[last].range.upperBound < range.upperBound { continue }
            entries.append(Entry(range: range, value: value, parent: nesting.last))
            nesting.append(entries.count - 1)
        }
        self.entries = entries
    }

    func innermost(at position: Int) -> Value? {
        var lower = 0
        var upper = entries.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if entries[middle].range.lowerBound <= position { lower = middle + 1 }
            else { upper = middle }
        }
        var candidate: Int? = lower > 0 ? lower - 1 : nil
        while let index = candidate {
            let entry = entries[index]
            if entry.range.contains(position) { return entry.value }
            candidate = entry.parent
        }
        return nil
    }
}

struct BracketPair {
    let opening: Int
    let closing: Int

    var extent: Range<Int> { opening..<(closing + 1) }
    var ranges: [NSRange] {
        [NSRange(location: opening, length: 1), NSRange(location: closing, length: 1)]
    }
}
