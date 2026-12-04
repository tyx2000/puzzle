import Darwin
import Foundation

struct CodeFormatterCommand {
    let executable: String
    let arguments: (URL) -> [String]
}

struct CodeFormatterSpec {
    let id: String
    let commands: [CodeFormatterCommand]
    let xcrunFallback: CodeFormatterCommand?
    let checksNodeModulesBin: Bool
}

struct CodeFormatterLaunch {
    let executable: URL
    let arguments: [String]
    let environment: [String: String]
}

/// Runs external CLI code formatters over stdin/stdout without blocking the
/// main thread. Reuses `LanguageServerRegistry.searchDirectories` so GUI
/// launches find Homebrew, Cargo, Go, nvm, and Xcode toolchain formatters.
enum CodeFormatter {
    static let maximumBytes = 512 * 1024
    static let defaultTimeout: TimeInterval = 2.5

    private static let runQueue = DispatchQueue(
        label: "app.puzzle.code-formatter", qos: .userInitiated, attributes: .concurrent)

    static func spec(for url: URL, languageName: String?, projectRoot: URL? = nil) -> CodeFormatterSpec? {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "c", "h", "cpp", "cc", "cxx", "hpp", "hh", "hxx", "m", "mm":
            return clangFormat
        case "swift":
            return swiftFormat
        case "go":
            return goFormat
        case "rs":
            return rustFormat
        case "py", "pyi", "pyw":
            return pythonFormat
        case "ts", "mts", "cts", "tsx", "js", "mjs", "cjs", "jsx", "json", "jsonc", "css":
            return webFormat(preferBiome: hasBiomeConfig(near: url, projectRoot: projectRoot),
                             allowBiome: true)
        case "scss", "less", "html", "htm", "md", "markdown", "yaml", "yml":
            return webFormat(preferBiome: false, allowBiome: false)
        default:
            break
        }
        switch languageName {
        case "c": return clangFormat
        case "swift": return swiftFormat
        case "go": return goFormat
        case "rust": return rustFormat
        case "python": return pythonFormat
        case "typescript", "tsx":
            return webFormat(preferBiome: hasBiomeConfig(near: url, projectRoot: projectRoot),
                             allowBiome: true)
        default: return nil
        }
    }

    private static let clangFormat = CodeFormatterSpec(
        id: "clang-format",
        commands: [
            CodeFormatterCommand(executable: "clang-format",
                                 arguments: { ["--assume-filename=\($0.path)"] }),
        ],
        xcrunFallback: CodeFormatterCommand(executable: "clang-format",
                                            arguments: { ["--assume-filename=\($0.path)"] }),
        checksNodeModulesBin: false
    )

    private static let swiftFormat = CodeFormatterSpec(
        id: "swift-format",
        commands: [
            CodeFormatterCommand(executable: "swift-format",
                                 arguments: { ["format", "--assume-filename", $0.path] }),
            CodeFormatterCommand(executable: "swiftformat",
                                 arguments: { ["--stdinpath", $0.path, "stdin"] }),
        ],
        xcrunFallback: CodeFormatterCommand(executable: "swift-format",
                                            arguments: { ["format", "--assume-filename", $0.path] }),
        checksNodeModulesBin: false
    )

    private static let goFormat = CodeFormatterSpec(
        id: "go-format",
        commands: [
            CodeFormatterCommand(executable: "goimports", arguments: { _ in [] }),
            CodeFormatterCommand(executable: "gofmt", arguments: { _ in [] }),
        ],
        xcrunFallback: nil,
        checksNodeModulesBin: false
    )

    private static let rustFormat = CodeFormatterSpec(
        id: "rustfmt",
        commands: [
            CodeFormatterCommand(executable: "rustfmt", arguments: { _ in ["--emit", "stdout"] }),
        ],
        xcrunFallback: nil,
        checksNodeModulesBin: false
    )

    private static let pythonFormat = CodeFormatterSpec(
        id: "python-format",
        commands: [
            CodeFormatterCommand(executable: "ruff",
                                 arguments: { ["format", "--stdin-filename", $0.path, "-"] }),
            CodeFormatterCommand(executable: "black",
                                 arguments: { ["--quiet", "--stdin-filename", $0.path, "-"] }),
        ],
        xcrunFallback: nil,
        checksNodeModulesBin: false
    )

    private static func webFormat(preferBiome: Bool, allowBiome: Bool) -> CodeFormatterSpec {
        let biome = CodeFormatterCommand(executable: "biome",
                                         arguments: { ["format", "--stdin-file-path", $0.path] })
        let prettier = CodeFormatterCommand(executable: "prettier",
                                            arguments: { ["--stdin-filepath", $0.path] })
        let commands: [CodeFormatterCommand]
        if !allowBiome {
            commands = [prettier]
        } else if preferBiome {
            commands = [biome, prettier]
        } else {
            commands = [prettier, biome]
        }
        return CodeFormatterSpec(id: "web-format", commands: commands,
                                 xcrunFallback: nil, checksNodeModulesBin: true)
    }

    private static func hasBiomeConfig(near fileURL: URL, projectRoot: URL?) -> Bool {
        let fm = FileManager.default
        let roots = [projectRoot, fileURL.deletingLastPathComponent()].compactMap { $0 }
        for dir in roots {
            if fm.fileExists(atPath: dir.appendingPathComponent("biome.json").path)
                || fm.fileExists(atPath: dir.appendingPathComponent("biome.jsonc").path) {
                return true
            }
        }
        return false
    }

    static func resolveLaunch(
        for fileURL: URL,
        languageName: String?,
        projectRoot: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> CodeFormatterLaunch? {
        guard let spec = spec(for: fileURL, languageName: languageName, projectRoot: projectRoot) else {
            return nil
        }
        let canonicalFile = fileURL.resolvingSymlinksInPath()
        var directories = LanguageServerRegistry.searchDirectories(
            environment: environment, homeDirectory: homeDirectory)
        var launchEnv = environment
        launchEnv["PATH"] = directories.joined(separator: ":")

        if spec.checksNodeModulesBin, let projectRoot {
            let localBin = projectRoot.resolvingSymlinksInPath()
                .appendingPathComponent("node_modules/.bin", isDirectory: true).path
            if !directories.contains(localBin) {
                directories.insert(localBin, at: 0)
            }
        }

        for command in spec.commands {
            for dir in directories {
                let candidate = URL(fileURLWithPath: dir).appendingPathComponent(command.executable).path
                if isExecutable(candidate) {
                    return CodeFormatterLaunch(
                        executable: URL(fileURLWithPath: candidate),
                        arguments: command.arguments(canonicalFile),
                        environment: launchEnv
                    )
                }
            }
        }
        if let fallback = spec.xcrunFallback, isExecutable("/usr/bin/xcrun") {
            return CodeFormatterLaunch(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: [fallback.executable] + fallback.arguments(canonicalFile),
                environment: launchEnv
            )
        }
        return nil
    }

    /// Run the resolved formatter asynchronously, returning the formatted UTF-8
    /// text on the main queue or `nil` on timeout, non-zero exit, or I/O error.
    static func format(
        _ source: String,
        using launch: CodeFormatterLaunch,
        workingDirectory: URL,
        timeout: TimeInterval = defaultTimeout,
        completion: @escaping (String?) -> Void
    ) {
        runQueue.async {
            let result = runSynchronously(source, using: launch,
                                          workingDirectory: workingDirectory, timeout: timeout)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func runSynchronously(
        _ source: String,
        using launch: CodeFormatterLaunch,
        workingDirectory: URL,
        timeout: TimeInterval
    ) -> String? {
        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.currentDirectoryURL = workingDirectory.resolvingSymlinksInPath()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        let writeHandle = stdinPipe.fileHandleForWriting
        let readHandle = stdoutPipe.fileHandleForReading
        _ = fcntl(writeHandle.fileDescriptor, F_SETNOSIGPIPE, 1)

        do {
            try process.run()
        } catch {
            try? writeHandle.close()
            try? readHandle.close()
            return nil
        }

        let lock = NSLock()
        var timedOut = false
        let timeoutWork = DispatchWorkItem {
            lock.lock()
            timedOut = true
            lock.unlock()
            guard process.isRunning else { return }
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                if process.isRunning {
                    _ = Darwin.kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)

        // Drain stdout concurrently while writing stdin so files larger than
        // the 64 KB pipe buffer cannot deadlock.
        let group = DispatchGroup()
        var outputData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outputData = (try? readHandle.readToEnd()) ?? Data()
            try? readHandle.close()
            group.leave()
        }

        let inputData = Data(source.utf8)
        if !inputData.isEmpty {
            try? writeHandle.write(contentsOf: inputData)
        }
        try? writeHandle.close()

        process.waitUntilExit()
        timeoutWork.cancel()

        lock.lock()
        let didTimeout = timedOut
        lock.unlock()

        if didTimeout {
            // Bound wait in case an orphaned grandchild still holds stdout open.
            _ = group.wait(timeout: .now() + 0.2)
            return nil
        }
        group.wait()

        guard process.terminationReason == .exit,
              process.terminationStatus == 0,
              let formatted = String(data: outputData, encoding: .utf8) else {
            return nil
        }
        // Guard against a misconfigured formatter wiping a non-empty file.
        if formatted.isEmpty,
           !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        return formatted
    }

    // MARK: - Minimal UTF-16 diff & caret mapping

    /// Compute the smallest UTF-16 replacement turning `old` into `new`, safe
    /// across supplementary Unicode characters (CJK ext, emoji).
    static func minimalReplacement(from old: String, to new: String) -> (range: NSRange, replacement: String)? {
        guard old != new else { return nil }
        let oldNS = old as NSString
        let newNS = new as NSString
        let oldLen = oldNS.length
        let newLen = newNS.length
        let minLen = min(oldLen, newLen)

        var prefix = 0
        while prefix < minLen, oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }
        // Do not split a UTF-16 surrogate pair at the prefix boundary.
        if prefix > 0, (0xD800...0xDBFF).contains(oldNS.character(at: prefix - 1)) {
            prefix -= 1
        }

        var suffix = 0
        let maxSuffix = minLen - prefix
        while suffix < maxSuffix,
              oldNS.character(at: oldLen - 1 - suffix) == newNS.character(at: newLen - 1 - suffix) {
            suffix += 1
        }
        // Do not split a UTF-16 surrogate pair at the suffix boundary.
        if suffix > 0,
           ((0xDC00...0xDFFF).contains(oldNS.character(at: oldLen - suffix))
            || (0xDC00...0xDFFF).contains(newNS.character(at: newLen - suffix))) {
            suffix -= 1
        }

        let replaceRange = NSRange(location: prefix, length: oldLen - prefix - suffix)
        let replacement = newNS.substring(with: NSRange(location: prefix, length: newLen - prefix - suffix))
        return (replaceRange, replacement)
    }

    /// Map a 1-based `(line, utf16Column)` into a valid UTF-16 offset in `index`.
    static func offset(forLine line: Int, column: Int, in index: LineIndex, text: NSString) -> Int {
        guard index.lineCount > 0 else { return 0 }
        let clampedLine = min(max(1, line), index.lineCount)
        let start = index.start(ofLine: clampedLine)
        var end = clampedLine < index.lineCount ? index.start(ofLine: clampedLine + 1) - 1 : index.length
        if end > start, end <= text.length, text.character(at: end - 1) == 0x0d { end -= 1 }
        var offset = min(start + max(0, column), end)
        if offset > start, offset < end, (0xDC00...0xDFFF).contains(text.character(at: offset)) {
            offset -= 1
        }
        return offset
    }
}
