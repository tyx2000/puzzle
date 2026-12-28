import Foundation

/// Extracts an in-file symbol outline (functions, classes, structs, methods, etc.)
/// directly from the document's Tree-sitter AST with zero external processes.
enum SymbolOutline {
    struct Symbol: Equatable {
        let name: String
        let kind: String
        let line: Int     // 1-based
        let column: Int   // 1-based
    }

    private static let declarationKinds: [String: String] = [
        // Swift
        "class_declaration": "type",
        "protocol_declaration": "protocol",
        "function_declaration": "fn",
        "init_declaration": "init",
        "typealias_declaration": "type",
        // TypeScript / JavaScript / TSX
        "interface_declaration": "interface",
        "type_alias_declaration": "type",
        "enum_declaration": "enum",
        "method_definition": "method",
        // Python / C / Bash
        "function_definition": "fn",
        "class_definition": "class",
        "struct_specifier": "struct",
        "enum_specifier": "enum",
        // Rust
        "function_item": "fn",
        "struct_item": "struct",
        "enum_item": "enum",
        "trait_item": "trait",
        "impl_item": "impl",
        "mod_item": "mod",
        // Go
        "method_declaration": "method",
        "type_spec": "type",
        // TOML
        "table": "table",
    ]

    private static let nameNodeTypes: Set<String> = [
        "simple_identifier", "type_identifier", "identifier",
        "property_identifier", "field_identifier", "word", "bare_key", "dotted_key",
    ]

    static func extract(from text: String, languageSpec: SyntaxHighlighter.LanguageSpec?) -> [Symbol] {
        guard !text.isEmpty,
              let spec = languageSpec,
              let lang = SyntaxHighlighter.definition(for: spec) else { return [] }
        let bytes = SyntaxHighlighter.utf8(text)
        guard bytes.count <= SyntaxHighlighter.maximumBytes,
              let tree = SyntaxHighlighter.parseDetached(bytes, language: lang.language) else {
            return []
        }
        defer { ts_tree_delete(tree) }

        var results: [Symbol] = []
        let root = ts_tree_root_node(tree)
        collect(node: root, bytes: bytes, into: &results, depth: 0)
        return results
    }

    /// Return the nearest preceding symbol on or before `line` (1-based).
    static func enclosingSymbol(atLine line: Int, in symbols: [Symbol]) -> Symbol? {
        var best: Symbol?
        for sym in symbols {
            if sym.line <= line {
                best = sym
            } else {
                break
            }
        }
        return best
    }

    private static func collect(node: TSNode, bytes: [UInt8], into results: inout [Symbol], depth: Int) {
        guard depth < 64 else { return }
        if let rawType = ts_node_type(node) {
            let type = String(cString: rawType)
            if let kind = declarationKinds[type] {
                if let name = extractName(from: node, nodeType: type, bytes: bytes), !name.isEmpty {
                    let point = ts_node_start_point(node)
                    results.append(Symbol(
                        name: name,
                        kind: kind,
                        line: Int(point.row) + 1,
                        column: Int(point.column) + 1
                    ))
                }
            }
        }
        let count = ts_node_named_child_count(node)
        for i in 0..<count {
            collect(node: ts_node_named_child(node, i), bytes: bytes, into: &results, depth: depth + 1)
        }
    }

    private static func extractName(from node: TSNode, nodeType: String, bytes: [UInt8]) -> String? {
        if nodeType == "init_declaration" { return "init" }
        // Try standard "name" field first (works for TS/JS/Python/Rust/Go/Swift).
        let nameNode = ts_node_child_by_field_name(node, "name", 4)
        if !ts_node_is_null(nameNode) {
            return slice(nameNode, in: bytes)
        }
        // C function_definition: declarator -> function_declarator -> identifier
        let declNode = ts_node_child_by_field_name(node, "declarator", 10)
        if !ts_node_is_null(declNode), let found = firstNameNode(in: declNode, depth: 0) {
            return slice(found, in: bytes)
        }
        // Fallback: first named identifier child
        let count = ts_node_named_child_count(node)
        for i in 0..<count {
            let child = ts_node_named_child(node, i)
            if let cType = ts_node_type(child), nameNodeTypes.contains(String(cString: cType)) {
                return slice(child, in: bytes)
            }
        }
        return nil
    }

    private static func firstNameNode(in node: TSNode, depth: Int) -> TSNode? {
        guard depth < 6 else { return nil }
        if let cType = ts_node_type(node), nameNodeTypes.contains(String(cString: cType)) {
            return node
        }
        let count = ts_node_named_child_count(node)
        for i in 0..<count {
            if let hit = firstNameNode(in: ts_node_named_child(node, i), depth: depth + 1) {
                return hit
            }
        }
        return nil
    }

    private static func slice(_ node: TSNode, in bytes: [UInt8]) -> String? {
        let start = Int(ts_node_start_byte(node))
        let end = Int(ts_node_end_byte(node))
        guard start >= 0, end > start, end <= bytes.count else { return nil }
        return String(bytes: bytes[start..<end], encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func filter(_ symbols: [Symbol], query: String) -> [Symbol] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return symbols }
        let lower = trimmed.lowercased()
        return symbols.filter {
            $0.name.lowercased().contains(lower) || $0.kind.lowercased().contains(lower)
        }
    }
}
