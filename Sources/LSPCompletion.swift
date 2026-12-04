import Darwin
import Foundation

/// LSP and TextKit both count UTF-16 code units. The editor's line index is
/// one-based, while LSP positions are zero-based.
struct CodeCompletionPosition: Hashable {
    let line: Int
    let character: Int

    init(offset: Int, in index: LineIndex) {
        let lineNumber = index.line(at: offset)
        line = lineNumber - 1
        character = offset - index.start(ofLine: lineNumber)
    }

    init?(_ json: Any?) {
        guard let object = json as? [String: Any],
              let line = object["line"] as? Int, line >= 0,
              let character = object["character"] as? Int, character >= 0 else { return nil }
        self.line = line
        self.character = character
    }

    var json: [String: Int] { ["line": line, "character": character] }

    func offset(in index: LineIndex, text: NSString) -> Int? {
        guard index.starts.indices.contains(line) else { return nil }
        let start = index.starts[line]
        var end = line + 1 < index.lineCount ? index.starts[line + 1] - 1 : index.length
        if end > start, end < index.length, text.character(at: end - 1) == 0x0d { end -= 1 }
        guard character <= end - start else { return nil }
        let offset = start + character
        // The server must give us a character boundary, including on lines
        // with supplementary Unicode characters before the cursor.
        if offset < end, (0xdc00...0xdfff).contains(text.character(at: offset)) { return nil }
        return offset
    }
}

struct CodeCompletionEdit: Hashable {
    let start: CodeCompletionPosition
    let end: CodeCompletionPosition
    let text: String

    init?(_ object: [String: Any]) {
        // Support both LSP TextEdit (`range`) and InsertReplaceEdit (`replace` / `insert`),
        // tolerating explicit JSON null on unused keys.
        guard let range = (object["range"] as? [String: Any])
                ?? (object["replace"] as? [String: Any])
                ?? (object["insert"] as? [String: Any]),
              let start = CodeCompletionPosition(range["start"]),
              let end = CodeCompletionPosition(range["end"]),
              let text = object["newText"] as? String else { return nil }
        self.start = start
        self.end = end
        self.text = text
    }

    func range(in index: LineIndex, text: NSString) -> NSRange? {
        guard let begin = start.offset(in: index, text: text),
              let finish = end.offset(in: index, text: text), finish >= begin else { return nil }
        return NSRange(location: begin, length: finish - begin)
    }
}

struct CodeCompletionItem: Hashable {
    let label: String
    let signature: String
    let detail: String
    let filterText: String
    let kind: Int?
    let insertText: String
    let edit: CodeCompletionEdit?
    let additionalEdits: [CodeCompletionEdit]

    /// LSP CompletionItemKind: Method (2), Function (3), Constructor (4).
    var isCallable: Bool {
        kind == 2 || kind == 3 || kind == 4
    }

    /// Edit ranges change as the prefix grows. The same displayed symbol can
    /// still stay selected across those responses.
    func representsSameCompletion(as other: Self) -> Bool {
        label == other.label && signature == other.signature && detail == other.detail
            && filterText == other.filterText && kind == other.kind && insertText == other.insertText
            && additionalEdits.map(\.text) == other.additionalEdits.map(\.text)
    }

    private init?(_ object: [String: Any]) {
        guard let rawLabel = object["label"] as? String,
              object["insertTextFormat"] as? Int != 2 else { return nil }
        label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return nil }
        let labelDetails = object["labelDetails"] as? [String: Any]
        signature = labelDetails?["detail"] as? String ?? ""
        detail = object["detail"] as? String ?? labelDetails?["description"] as? String ?? ""
        filterText = object["filterText"] as? String ?? label
        kind = object["kind"] as? Int
        if let textEdit = object["textEdit"], !(textEdit is NSNull) {
            guard let raw = textEdit as? [String: Any], let edit = CodeCompletionEdit(raw) else { return nil }
            self.edit = edit
        } else {
            edit = nil
        }
        insertText = edit?.text ?? (object["insertText"] as? String) ?? label
        let extra = object["additionalTextEdits"] as? [[String: Any]] ?? []
        additionalEdits = extra.compactMap(CodeCompletionEdit.init)
        guard additionalEdits.count == extra.count else { return nil }
    }

    static let maxCandidates = 300

    static func candidates(from result: Any?, prefix: String, limit: Int = maxCandidates) -> [Self] {
        let items = (result as? [String: Any])?["items"] ?? result
        guard let list = items as? [[String: Any]], limit > 0 else { return [] }
        var seen = Set<Self>()
        var exactPrefix: [Self] = []
        var otherMatches: [Self] = []
        for raw in list {
            guard let item = Self(raw), seen.insert(item).inserted else { continue }
            // Preserve server ranking within each group while keeping exact
            // case-sensitive prefix matches ahead of fuzzy matches.
            if item.filterText.hasPrefix(prefix) {
                exactPrefix.append(item)
                if exactPrefix.count >= limit { break }
            } else if otherMatches.count < limit {
                otherMatches.append(item)
            }
        }
        let remaining = limit - exactPrefix.count
        return remaining > 0 ? exactPrefix + otherMatches.prefix(remaining) : exactPrefix
    }
}

// MARK: - Language Server Registry

struct LSPServerCommand: Hashable {
    let executable: String
    let arguments: [String]
    /// When true, only accept native Mach-O binaries (e.g. TypeScript 7's native `tsc --lsp`),
    /// skipping older JS scripts of the same name.
    let requiresNativeBinary: Bool

    init(executable: String, arguments: [String], requiresNativeBinary: Bool = false) {
        self.executable = executable
        self.arguments = arguments
        self.requiresNativeBinary = requiresNativeBinary
    }
}

struct LSPTrigger: Hashable {
    /// Sequence immediately before the caret (e.g. ".", "->", "::").
    let sequence: String
    /// Single character sent in LSP `CompletionContext.triggerCharacter`.
    var character: String { String(sequence.suffix(1)) }
}

struct LSPServerSpec: Hashable {
    let id: String
    /// Candidate commands tried in order; the first executable found on disk wins.
    let commands: [LSPServerCommand]
    /// Optional Xcode toolchain fallback via `/usr/bin/xcrun <executable> <arguments...>`.
    let xcrunFallback: LSPServerCommand?
    /// Member/path trigger sequences that open completion immediately with an empty prefix.
    let triggers: [LSPTrigger]
    /// Whether the first completion after `didOpen` retries once after a short index warm-up.
    let refreshesFirstCompletion: Bool
    /// Seconds to wait for the LSP `initialize` handshake before disconnecting.
    let initializeTimeout: TimeInterval

    /// True when `initializationOptions(for:)` varies by `languageId` (e.g. clangd `-x c` vs `-x c++`).
    var hasLanguageSpecificInit: Bool { id == "clangd" }

    func initializationOptions(for languageId: String) -> [String: Any]? {
        guard id == "clangd" else { return nil }
        switch languageId {
        case "cpp": return ["fallbackFlags": ["-x", "c++"]]
        case "objective-c": return ["fallbackFlags": ["-x", "objective-c"]]
        case "objective-cpp": return ["fallbackFlags": ["-x", "objective-c++"]]
        default: return ["fallbackFlags": ["-x", "c"]]
        }
    }
}

struct LSPRoute: Equatable {
    let spec: LSPServerSpec
    let languageId: String
}

/// Maps open documents to their LSP server specification and resolves server
/// executables across both `PATH` and standard macOS developer tool locations.
enum LanguageServerRegistry {
    static let clangd = LSPServerSpec(
        id: "clangd",
        commands: [LSPServerCommand(
            executable: "clangd",
            arguments: ["--log=error", "--background-index=false",
                        "--completion-parse=always", "--header-insertion-decorators=false"]
        )],
        xcrunFallback: LSPServerCommand(
            executable: "clangd",
            arguments: ["--log=error", "--background-index=false",
                        "--completion-parse=always", "--header-insertion-decorators=false"]
        ),
        triggers: [LSPTrigger(sequence: "."), LSPTrigger(sequence: "->"), LSPTrigger(sequence: "::")],
        refreshesFirstCompletion: true,
        initializeTimeout: 10
    )

    static let swift = LSPServerSpec(
        id: "sourcekit-lsp",
        commands: [LSPServerCommand(executable: "sourcekit-lsp", arguments: [])],
        xcrunFallback: LSPServerCommand(executable: "sourcekit-lsp", arguments: []),
        triggers: [LSPTrigger(sequence: ".")],
        refreshesFirstCompletion: false,
        initializeTimeout: 15
    )

    static let typescript = LSPServerSpec(
        id: "typescript",
        commands: [
            LSPServerCommand(executable: "tsgo", arguments: ["--lsp", "--stdio"]),
            LSPServerCommand(executable: "tsc", arguments: ["--lsp", "--stdio"], requiresNativeBinary: true),
            LSPServerCommand(executable: "typescript-language-server", arguments: ["--stdio"]),
        ],
        xcrunFallback: nil,
        triggers: [LSPTrigger(sequence: ".")],
        refreshesFirstCompletion: false,
        initializeTimeout: 15
    )

    static let python = LSPServerSpec(
        id: "python",
        commands: [
            LSPServerCommand(executable: "basedpyright-langserver", arguments: ["--stdio"]),
            LSPServerCommand(executable: "pyright-langserver", arguments: ["--stdio"]),
            LSPServerCommand(executable: "pylsp", arguments: []),
        ],
        xcrunFallback: nil,
        triggers: [LSPTrigger(sequence: ".")],
        refreshesFirstCompletion: false,
        initializeTimeout: 15
    )

    static let rust = LSPServerSpec(
        id: "rust",
        commands: [LSPServerCommand(executable: "rust-analyzer", arguments: [])],
        xcrunFallback: nil,
        triggers: [LSPTrigger(sequence: "."), LSPTrigger(sequence: "::")],
        refreshesFirstCompletion: false,
        initializeTimeout: 15
    )

    static let go = LSPServerSpec(
        id: "go",
        commands: [LSPServerCommand(executable: "gopls", arguments: [])],
        xcrunFallback: nil,
        triggers: [LSPTrigger(sequence: ".")],
        refreshesFirstCompletion: false,
        initializeTimeout: 15
    )

    static let allSpecs: [LSPServerSpec] = [clangd, swift, typescript, python, rust, go]

    /// Route an open document to its LSP server and LSP `languageId`, or `nil`
    /// when the document's language has no registered server.
    static func route(for document: Document) -> LSPRoute? {
        route(languageName: document.languageSpec?.name, pathExtension: document.url.pathExtension)
    }

    static func route(languageName: String?, pathExtension: String) -> LSPRoute? {
        let ext = pathExtension.lowercased()
        switch ext {
        case "c", "h":
            return LSPRoute(spec: clangd, languageId: "c")
        case "cpp", "cc", "cxx", "hpp", "hh", "hxx":
            return LSPRoute(spec: clangd, languageId: "cpp")
        case "m":
            return LSPRoute(spec: clangd, languageId: "objective-c")
        case "mm":
            return LSPRoute(spec: clangd, languageId: "objective-cpp")
        case "swift":
            return LSPRoute(spec: swift, languageId: "swift")
        case "ts", "mts", "cts":
            return LSPRoute(spec: typescript, languageId: "typescript")
        case "tsx":
            return LSPRoute(spec: typescript, languageId: "typescriptreact")
        case "js", "mjs", "cjs":
            return LSPRoute(spec: typescript, languageId: "javascript")
        case "jsx":
            return LSPRoute(spec: typescript, languageId: "javascriptreact")
        case "py", "pyi", "pyw":
            return LSPRoute(spec: python, languageId: "python")
        case "rs":
            return LSPRoute(spec: rust, languageId: "rust")
        case "go":
            return LSPRoute(spec: go, languageId: "go")
        default:
            break
        }
        switch languageName {
        case "c": return LSPRoute(spec: clangd, languageId: "c")
        case "swift": return LSPRoute(spec: swift, languageId: "swift")
        case "typescript": return LSPRoute(spec: typescript, languageId: "typescript")
        case "tsx": return LSPRoute(spec: typescript, languageId: "typescriptreact")
        case "python": return LSPRoute(spec: python, languageId: "python")
        case "rust": return LSPRoute(spec: rust, languageId: "rust")
        case "go": return LSPRoute(spec: go, languageId: "go")
        default: return nil
        }
    }

    /// Standard macOS developer tool directories appended to `PATH` when GUI
    /// launch leaves `PATH` minimal (`/usr/bin:/bin:/usr/sbin:/sbin`).
    static func searchDirectories(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        var directories: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            guard raw.hasPrefix("/"), seen.insert(raw).inserted else { return }
            directories.append(raw)
        }
        if let path = environment["PATH"] {
            for entry in path.split(separator: ":") { add(String(entry)) }
        }
        let home = homeDirectory.path
        for fallback in [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/go/bin",
            "\(home)/.cargo/bin",
            "\(home)/.local/bin",
            "\(home)/.volta/bin",
            "\(home)/.bun/bin",
        ] {
            add(fallback)
        }
        let nvmRoot = homeDirectory.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmRoot.path) {
            for version in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) {
                add(nvmRoot.appendingPathComponent(version).appendingPathComponent("bin").path)
            }
        }
        return directories
    }

    static func isMachOBinary(atPath path: String) -> Bool {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let handle = try? FileHandle(forReadingFrom: resolved) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return false }
        let magic = header.withUnsafeBytes { $0.load(as: UInt32.self) }
        return magic == 0xFEEDFACF || magic == 0xCFFAEDFE
            || magic == 0xFEEDFACE || magic == 0xCEFAEDFE
            || magic == 0xCAFEBABE || magic == 0xBEBAFECA
    }

    /// Resolve a server spec to an executable URL, arguments, and enriched environment.
    static func resolveLaunch(
        for spec: LSPServerSpec,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        isNativeBinary: (String) -> Bool = { LanguageServerRegistry.isMachOBinary(atPath: $0) }
    ) -> (executable: URL, arguments: [String], environment: [String: String])? {
        let directories = searchDirectories(environment: environment, homeDirectory: homeDirectory)
        var launchEnv = environment
        launchEnv["PATH"] = directories.joined(separator: ":")

        func matches(_ path: String, command: LSPServerCommand) -> Bool {
            guard isExecutable(path) else { return false }
            return !command.requiresNativeBinary || isNativeBinary(path)
        }

        for command in spec.commands {
            if command.executable.hasPrefix("/") {
                if matches(command.executable, command: command) {
                    return (URL(fileURLWithPath: command.executable), command.arguments, launchEnv)
                }
                continue
            }
            for dir in directories {
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent(command.executable).path
                if matches(candidate, command: command) {
                    return (URL(fileURLWithPath: candidate), command.arguments, launchEnv)
                }
            }
        }
        if let fallback = spec.xcrunFallback, isExecutable("/usr/bin/xcrun") {
            return (URL(fileURLWithPath: "/usr/bin/xcrun"),
                    [fallback.executable] + fallback.arguments,
                    launchEnv)
        }
        return nil
    }
}

// MARK: - Generic LSP Completion Client

/// Owns one lazily launched LSP server for an editor window and server family.
/// All protocol and pipe work is serial and off the main thread. TextKit is only
/// read by the caller.
final class LSPCompletionClient {
    struct Snapshot {
        let url: URL
        let languageId: String
        let revision: Int
        let text: String
    }

    private struct Request {
        let url: URL
        let languageId: String
        let revision: Int
        /// Cleared immediately once `didOpen`/`didChange` is written to the pipe
        /// so large source files are not retained while awaiting the reply.
        var text: String?
        let position: CodeCompletionPosition
        let prefix: String
        let trigger: String?
        let reply: ([CodeCompletionItem]) -> Void
        var id: Int?
    }

    private final class Connection {
        let process = Process()
        let input: FileHandle
        let output: FileHandle
        var received = Data()

        init(root: URL, executable: URL, arguments: [String], environment: [String: String]) throws {
            let inputPipe = Pipe()
            let outputPipe = Pipe()
            input = inputPipe.fileHandleForWriting
            output = outputPipe.fileHandleForReading
            // A server may exit between checking its state and writing to it.
            _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
            process.executableURL = executable
            process.arguments = arguments
            process.environment = environment
            process.currentDirectoryURL = root
            process.standardInput = inputPipe
            process.standardOutput = outputPipe
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        deinit {
            output.readabilityHandler = nil
            try? input.close()
            if process.isRunning {
                let proc = process
                proc.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                    if proc.isRunning {
                        _ = Darwin.kill(proc.processIdentifier, SIGKILL)
                    }
                }
            }
        }

        func send(_ message: [String: Any]) throws {
            let body = try JSONSerialization.data(withJSONObject: message)
            var frame = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
            frame.append(body)
            try input.write(contentsOf: frame)
        }
    }

    static let defaultIdleTimeout: TimeInterval = 300

    let spec: LSPServerSpec
    let root: URL
    let initialLanguageId: String
    let idleTimeout: TimeInterval
    private let launchOverride: (executable: URL, arguments: [String])?
    private let queue: DispatchQueue
    private var connection: Connection?
    private var initialized = false
    private var reopenAfter = Date.distantPast
    private var openDocument: (url: URL, revision: Int, needsIndexRefresh: Bool)?
    private var request: Request?
    private var idleShutdown: DispatchWorkItem?
    private var nextID = 2 // initialize uses 1
    private static let headerEnd = Data("\r\n\r\n".utf8)

    var isConnectedForTesting: Bool {
        queue.sync { connection != nil }
    }

    init(spec: LSPServerSpec, root: URL, initialLanguageId: String = "",
         idleTimeout: TimeInterval = defaultIdleTimeout,
         launchOverride: (executable: URL, arguments: [String])? = nil) {
        self.spec = spec
        self.root = root.resolvingSymlinksInPath()
        self.initialLanguageId = initialLanguageId
        self.idleTimeout = idleTimeout
        self.launchOverride = launchOverride
        self.queue = DispatchQueue(label: "app.puzzle.lsp-completion.\(spec.id)", qos: .userInitiated)
    }

    deinit {
        idleShutdown?.cancel()
    }

    func complete(_ snapshot: Snapshot, at position: CodeCompletionPosition,
                  prefix: String, trigger: String?, reply: @escaping ([CodeCompletionItem]) -> Void) {
        queue.async {
            self.cancelRequest()
            self.idleShutdown?.cancel()
            self.idleShutdown = nil
            self.request = Request(url: snapshot.url.resolvingSymlinksInPath(),
                                   languageId: snapshot.languageId,
                                   revision: snapshot.revision,
                                   text: snapshot.text,
                                   position: position, prefix: prefix,
                                   trigger: trigger, reply: reply)
            if self.connection == nil { self.start(languageId: snapshot.languageId) }
            self.sendRequestIfReady()
        }
    }

    func cancel() {
        queue.async {
            self.cancelRequest()
            self.scheduleIdleShutdown()
        }
    }

    func closeDocument() {
        queue.async {
            self.cancelRequest()
            self.sendDocumentClose()
            self.scheduleIdleShutdown()
        }
    }

    private func start(languageId: String) {
        guard Date() >= reopenAfter else {
            finish([])
            return
        }
        let launch: (executable: URL, arguments: [String], environment: [String: String])
        if let launchOverride {
            launch = (launchOverride.executable, launchOverride.arguments, ProcessInfo.processInfo.environment)
        } else if let resolved = LanguageServerRegistry.resolveLaunch(for: spec) {
            launch = resolved
        } else {
            disconnected()
            return
        }
        guard let connection = try? Connection(
            root: root,
            executable: launch.executable,
            arguments: launch.arguments,
            environment: launch.environment
        ) else {
            disconnected()
            return
        }
        self.connection = connection
        connection.output.readabilityHandler = { [weak self, weak connection] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil }
            self?.queue.async { [weak self, weak connection] in
                guard let self, let connection, self.connection === connection else { return }
                if bytes.isEmpty { self.disconnected() }
                else { self.read(bytes, from: connection) }
            }
        }
        var params: [String: Any] = [
            "processId": ProcessInfo.processInfo.processIdentifier,
            "rootUri": root.absoluteString,
            "workspaceFolders": [["uri": root.absoluteString, "name": root.lastPathComponent]],
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "textDocument": [
                    "completion": [
                        "completionItem": [
                            "labelDetailsSupport": true,
                            "snippetSupport": false,
                        ]
                    ]
                ],
            ],
        ]
        if let initOptions = spec.initializationOptions(for: languageId) {
            params["initializationOptions"] = initOptions
        }
        send(["id": 1, "method": "initialize", "params": params])
        queue.asyncAfter(deadline: .now() + spec.initializeTimeout) { [weak self, weak connection] in
            guard let self, let connection, self.connection === connection,
                  !self.initialized else { return }
            self.disconnected()
        }
    }

    private func sendRequestIfReady() {
        guard initialized, let pending = request, pending.id == nil else { return }
        let canonicalURL = pending.url
        let uri = canonicalURL.absoluteString
        if openDocument?.url != canonicalURL {
            guard let text = pending.text else { return }
            sendDocumentClose()
            guard send(["method": "textDocument/didOpen", "params": ["textDocument": [
                "uri": uri,
                "languageId": pending.languageId,
                "version": pending.revision,
                "text": text,
            ] as [String: Any]]]) else { return }
            openDocument = (canonicalURL, pending.revision, spec.refreshesFirstCompletion)
        } else if openDocument?.revision != pending.revision {
            guard let text = pending.text else { return }
            guard send(["method": "textDocument/didChange", "params": [
                "textDocument": ["uri": uri, "version": pending.revision] as [String: Any],
                "contentChanges": [["text": text]],
            ] as [String: Any]]) else { return }
            openDocument?.revision = pending.revision
        }
        request?.text = nil
        let id = nextID
        nextID += 1
        request?.id = id
        let context: [String: Any]
        if let trigger = pending.trigger {
            context = ["triggerKind": 2, "triggerCharacter": trigger]
        } else {
            context = ["triggerKind": 1]
        }
        send(["id": id, "method": "textDocument/completion", "params": [
            "textDocument": ["uri": uri], "position": pending.position.json, "context": context,
        ]])
    }

    private func sendDocumentClose() {
        guard let document = openDocument else { return }
        openDocument = nil
        send(["method": "textDocument/didClose", "params": [
            "textDocument": ["uri": document.url.absoluteString],
        ]])
    }

    private func cancelRequest() {
        let id = request?.id
        request = nil
        if let id { send(["method": "$/cancelRequest", "params": ["id": id]]) }
    }

    private func finish(_ items: [CodeCompletionItem]) {
        let reply = request?.reply
        request = nil
        scheduleIdleShutdown()
        if let reply { DispatchQueue.main.async { reply(items) } }
    }

    private func scheduleIdleShutdown() {
        idleShutdown?.cancel()
        idleShutdown = nil
        guard idleTimeout > 0, connection != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.request == nil, self.connection != nil else { return }
            self.shutdownForIdle()
        }
        idleShutdown = work
        queue.asyncAfter(deadline: .now() + idleTimeout, execute: work)
    }

    private func shutdownForIdle() {
        idleShutdown?.cancel()
        idleShutdown = nil
        sendDocumentClose()
        connection = nil
        openDocument = nil
        initialized = false
    }

    private func disconnected() {
        idleShutdown?.cancel()
        idleShutdown = nil
        connection = nil
        openDocument = nil
        initialized = false
        reopenAfter = Date().addingTimeInterval(10)
        finish([])
    }

    @discardableResult
    private func send(_ message: [String: Any]) -> Bool {
        guard let connection else { return false }
        var message = message
        message["jsonrpc"] = "2.0"
        do {
            try connection.send(message)
            return true
        } catch {
            disconnected()
            return false
        }
    }

    private func read(_ data: Data, from connection: Connection) {
        connection.received.append(data)
        while self.connection === connection {
            guard let boundary = connection.received.range(of: Self.headerEnd) else {
                if connection.received.count > 4096 { disconnected() }
                return
            }
            let header = String(decoding: connection.received[..<boundary.lowerBound], as: UTF8.self)
            let lengthLine = header.components(separatedBy: "\r\n").first {
                $0.lowercased().hasPrefix("content-length:")
            }
            guard let lengthLine,
                  let length = Int(lengthLine.dropFirst("Content-Length:".count)
                    .trimmingCharacters(in: .whitespaces)), length > 0, length <= 16 * 1024 * 1024 else {
                disconnected()
                return
            }
            let begin = boundary.upperBound
            guard length <= connection.received.endIndex - begin else { return }
            let end = begin + length
            let body = connection.received.subdata(in: begin..<end)
            connection.received.removeSubrange(..<end)
            if connection.received.isEmpty {
                // Release peak backing capacity after large completion payloads.
                connection.received = Data()
            }
            guard let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
                disconnected()
                return
            }
            receive(message)
        }
    }

    private func receive(_ message: [String: Any]) {
        guard let id = message["id"] else { return } // diagnostics and other notifications
        if let method = message["method"] as? String {
            handleServerRequest(id: id, method: method, params: message["params"])
        } else if id as? Int == 1, !initialized {
            guard message["result"] is [String: Any], send(["method": "initialized", "params": [:]]) else {
                disconnected()
                return
            }
            initialized = true
            if request == nil {
                scheduleIdleShutdown()
            } else {
                sendRequestIfReady()
            }
        } else if let request, let requestID = request.id, id as? Int == requestID {
            if openDocument?.needsIndexRefresh == true, message["result"] != nil {
                // Some servers (notably clangd) can answer the very first
                // completion before their async include index is ready.
                queue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                    guard let self, self.request?.id == requestID else { return }
                    self.openDocument?.needsIndexRefresh = false
                    self.request?.id = nil
                    self.sendRequestIfReady()
                }
            } else {
                finish(CodeCompletionItem.candidates(from: message["result"], prefix: request.prefix))
            }
        }
    }

    private func handleServerRequest(id: Any, method: String, params: Any?) {
        switch method {
        case "client/registerCapability", "client/unregisterCapability", "window/workDoneProgress/create":
            send(["id": id, "result": NSNull()])
        case "workspace/configuration":
            let count = ((params as? [String: Any])?["items"] as? [Any])?.count ?? 0
            let emptySettings = Array(repeating: [String: Any](), count: count)
            send(["id": id, "result": emptySettings])
        default:
            send(["id": id, "error": ["code": -32601, "message": "Method not supported"] as [String: Any]])
        }
    }
}
