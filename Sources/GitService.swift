import Foundation

/// Thin wrapper over the `git` CLI, run in the project directory.
enum GitService {
    /// One pipe's output as its reader collects it. Locked: a call that has
    /// stopped waiting for its readers reads this while they may still be
    /// writing to it.
    private final class PipeCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        private var truncatedStorage = false

        /// Append a chunk, keeping at most `limit` bytes in all.
        func append(_ chunk: Data, limit: Int?) {
            lock.lock()
            defer { lock.unlock() }
            guard let limit else {
                storage.append(chunk)
                return
            }
            let room = max(0, limit - storage.count)
            if room > 0 { storage.append(chunk.prefix(room)) }
            if chunk.count > room { truncatedStorage = true }
        }

        var snapshot: (data: Data, truncated: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (storage, truncatedStorage)
        }
    }

    struct ProcessResult {
        let stdout: Data
        let stderr: Data
        let code: Int32
        let stdoutTruncated: Bool
    }

    struct Status {
        struct Entry: Equatable {
            let code: String     // raw two-char porcelain code
            let path: String
            /// Previous path for a porcelain rename/copy record. Paths exposed
            /// by Status are always relative to the opened project.
            let originalPath: String?
            /// Working-tree line delta against HEAD (or line count for untracked text files).
            var additions: Int? = nil
            var deletions: Int? = nil
            var indexStatus: Character { code.first ?? " " }
            var worktreeStatus: Character { code.count > 1 ? Array(code)[1] : " " }
            var isStaged: Bool { indexStatus != " " && indexStatus != "?" }
            var isUntracked: Bool { code == "??" }
            var displayCode: String {
                if isUntracked { return "U" }
                let c = worktreeStatus != " " ? worktreeStatus : indexStatus
                return String(c)
            }
        }
        var branch: String
        var entries: [Entry]
        var isRepo: Bool
        /// The commit HEAD points at, straight out of the same status call.
        /// Reading it costs nothing and says exactly when the history a panel
        /// is showing has gone stale.
        var head: String = ""
        /// `git config user.name` — who the next commit will be authored by.
        /// Empty when the repository (and the global config) name nobody.
        var userName: String = ""
        /// Commits on this branch that the upstream doesn't have yet.
        var ahead: Int = 0
        /// False when the branch tracks nothing — then "unpushed" is meaningless.
        var hasUpstream: Bool = false
    }

    struct Branch {
        let name: String
        let author: String
        let createdAt: String
        let createdTimestamp: Int64
        let isCurrent: Bool
        let isRemote: Bool
        let upstreamRemote: String?
        let upstreamBranch: String?
    }

    struct Remote {
        let name: String
        let fetchURL: String
        let pushURL: String
    }

    struct Commit {
        enum RefKind: Equatable {
            case localBranch
            case remoteBranch
            case tag
            case detachedHead
        }

        struct RefLabel: Equatable {
            let name: String
            let kind: RefKind
            let isCurrent: Bool
        }

        let shortHash: String
        let subject: String
        let author: String
        /// Full timestamp, shown below the commit subject in History.
        let absoluteDate: String
        let email: String
        /// Full parent IDs, first-parent first. For a scoped project Git
        /// rewrites these to the nearest ancestors included in its history.
        var parents: [String] = []
        /// Branch and tag names pointing here, as Git decorates them
        /// ("HEAD -> main, origin/main"). Empty for most commits.
        var refs: String = ""
        /// Keep graph identity independent of the configurable display hash.
        var fullHash: String = ""
        var graphID: String { fullHash.isEmpty ? shortHash : fullHash }

        /// Blame summary shown as the commit record's secondary line.
        var blameSummary: String { "\(author)  ·  \(absoluteDate)" }

        /// The references that point exactly at this commit. Full ref names
        /// make a local branch containing `/` distinguishable from a remote
        /// branch. The symbolic remote HEAD is only an alias for another ref,
        /// so it is not a useful second label.
        var refDecorations: [RefLabel] {
            var labels: [RefLabel] = []
            var seen = Set<String>()
            for rawValue in refs.split(separator: ",") {
                var value = rawValue.trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty else { continue }
                var isCurrent = false
                if value.hasPrefix("HEAD -> ") {
                    value = String(value.dropFirst(8))
                    isCurrent = true
                }

                let label: RefLabel?
                if value == "HEAD" {
                    label = RefLabel(name: "HEAD", kind: .detachedHead, isCurrent: true)
                } else if value.hasPrefix("tag: ") {
                    let name = String(value.dropFirst(5))
                        .replacingOccurrences(of: "refs/tags/", with: "")
                    label = RefLabel(name: name, kind: .tag, isCurrent: false)
                } else if value.hasPrefix("refs/heads/") {
                    label = RefLabel(name: String(value.dropFirst(11)),
                                     kind: .localBranch, isCurrent: isCurrent)
                } else if value.hasPrefix("refs/remotes/") {
                    let name = String(value.dropFirst(13))
                    label = name.hasSuffix("/HEAD") ? nil
                        : RefLabel(name: name, kind: .remoteBranch, isCurrent: false)
                } else if value.hasPrefix("refs/tags/") {
                    label = RefLabel(name: String(value.dropFirst(10)),
                                     kind: .tag, isCurrent: false)
                } else {
                    // Compatibility with commits constructed by tests and old
                    // cached output. New log output always uses full ref names.
                    label = RefLabel(name: value, kind: .localBranch, isCurrent: isCurrent)
                }
                guard let label, !label.name.isEmpty else { continue }
                let identity = "\(label.kind):\(label.name)"
                if seen.insert(identity).inserted { labels.append(label) }
            }
            // Git's decoration order can vary with ref creation order. Keep
            // the UI stable: current/local branches, remote branches, tags,
            // then a detached HEAD marker.
            func rank(_ label: RefLabel) -> Int {
                if label.isCurrent { return 0 }
                switch label.kind {
                case .localBranch: return 1
                case .remoteBranch: return 2
                case .tag: return 3
                case .detachedHead: return 4
                }
            }
            return labels.enumerated().sorted {
                let left = rank($0.element)
                let right = rank($1.element)
                return left == right ? $0.offset < $1.offset : left < right
            }.map(\.element)
        }

        var refLabels: [String] { refDecorations.map(\.name) }
    }

    @discardableResult
    static func run(_ args: [String], in directory: URL,
                    timeout: TimeInterval? = nil) -> (out: String, err: String, code: Int32) {
        func spawn() -> (out: String, err: String, code: Int32) {
            let result = runProcess(executable: URL(fileURLWithPath: "/usr/bin/env"),
                                    arguments: ["git"] + args, in: directory,
                                    timeout: timeout)
            return (String(decoding: result.stdout, as: UTF8.self),
                    String(decoding: result.stderr, as: UTF8.self),
                    result.code)
        }
        guard writesIndex(args) else { return spawn() }
        indexWriteLock.lock()
        defer { indexWriteLock.unlock() }
        return waitingOutTheIndexLock(spawn)
    }

    // MARK: - The index lock

    /// Git guards `.git/index` with `.git/index.lock` and, finding one, fails
    /// outright — "Another git process seems to be running in this repository"
    /// — rather than waiting. Puzzle reaches that on its own: it stages every
    /// change as it is made, the panel stages again while it refreshes, and a
    /// commit stages before it commits.
    ///
    /// Two defences, because there are two ways to collide:
    ///
    /// * Against itself, this lock. Index writers run one at a time, whichever
    ///   queue they were started from.
    /// * Against everything else — a terminal, a second window, a Git hook —
    ///   `waitingOutTheIndexLock`, since no lock inside this process can cover
    ///   a process outside it.
    private static let indexWriteLock = NSLock()

    /// How long to wait for a lock held outside the app. Long enough to cover
    /// an ordinary `git add` or `git commit` running in a terminal, short
    /// enough that a genuinely stale lock still reports itself.
    static let indexLockWait: TimeInterval = 2

    /// Subcommands that take the index lock. Reads are absent on purpose: they
    /// are told not to take the optional lock at all (`GIT_OPTIONAL_LOCKS`),
    /// which is what kept `status` refreshes colliding with staging.
    private static let indexWriters: Set<String> = [
        "add", "am", "apply", "checkout", "cherry-pick", "clean", "commit",
        "merge", "mv", "pull", "rebase", "reset", "restore", "revert", "rm",
        "stash", "switch", "update-index",
    ]

    static func writesIndex(_ args: [String]) -> Bool {
        subcommand(of: args).map(indexWriters.contains) ?? false
    }

    /// The subcommand is the first argument that is not a global option. `-c`
    /// takes a value, so it is stepped over rather than mistaken for one.
    static func subcommand(of args: [String]) -> String? {
        var index = args.startIndex
        while index < args.endIndex {
            let argument = args[index]
            if argument == "-c" || argument == "--git-dir" || argument == "--work-tree" {
                index = args.index(index, offsetBy: 2, limitedBy: args.endIndex) ?? args.endIndex
                continue
            }
            if argument.hasPrefix("-") {
                index = args.index(after: index)
                continue
            }
            return argument
        }
        return nil
    }

    /// Retry while the failure is nothing but someone else's lock. Trying again
    /// is exactly what the user does when the dialog appears, so it is done for
    /// them; an index write that fails on the lock has not changed anything, so
    /// there is nothing to undo before retrying.
    private static func waitingOutTheIndexLock(
        _ attempt: () -> (out: String, err: String, code: Int32)
    ) -> (out: String, err: String, code: Int32) {
        let deadline = Date().addingTimeInterval(indexLockWait)
        while true {
            let result = attempt()
            guard result.code != 0, result.err.contains("index.lock"),
                  Date() < deadline else { return result }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Git commands such as `check-ignore --stdin -z` need lossless path input;
    /// arguments alone cannot request NUL-delimited output for arbitrary names.
    @discardableResult
    static func run(_ args: [String], input: Data,
                    in directory: URL) -> (out: String, err: String, code: Int32) {
        let result = runProcess(executable: URL(fileURLWithPath: "/usr/bin/env"),
                                arguments: ["git"] + args, in: directory,
                                stdin: input)
        return (String(decoding: result.stdout, as: UTF8.self),
                String(decoding: result.stderr, as: UTF8.self),
                result.code)
    }

    /// Run a process while draining both output streams concurrently.
    ///
    /// Reading stdout to EOF before touching stderr can deadlock when the child
    /// fills stderr's finite pipe buffer. Git writes progress, hook output and
    /// remote diagnostics to stderr, so this is reachable during normal use.
    static func runProcess(executable: URL, arguments: [String],
                           in directory: URL, stdoutLimit: Int? = nil,
                           stdin: Data? = nil,
                           timeout: TimeInterval? = nil) -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // Git must never sit waiting for input Puzzle cannot deliver: with no
        // terminal it would block the serial Git queue, and the panel's
        // single-operation gate would refuse everything after it.
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // Reads — `status`, `diff`, `log` — otherwise take the index lock
        // opportunistically, to write back refreshed stat information. That
        // housekeeping is worth nothing here and collides with the staging
        // Puzzle does on every change.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        // Every path Puzzle passes Git comes from Git itself or from the file
        // tree — a status entry, a commit's file list, the open file — and is
        // meant literally. Read as a pathspec, a name holding `*`, `?`, `[]` or
        // a leading `:` matched other files: discarding `*.txt` reverted every
        // `.txt` beside it, and its diff, its gutter marks and its history were
        // theirs as well. `readsPathspecsLiterally` says which commands are
        // left out and why; for those the variable is taken away, so that a
        // `:(literal)` name means what it says whatever Puzzle was started with.
        environment["GIT_LITERAL_PATHSPECS"] = Self.readsPathspecsLiterally(arguments) ? "1" : nil
        environment["GIT_ASKPASS"] = environment["GIT_ASKPASS"] ?? "true"
        environment["SSH_ASKPASS"] = environment["SSH_ASKPASS"] ?? "true"
        process.environment = environment

        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let inputPipe = stdin.map { _ in Pipe() }
        if let inputPipe { process.standardInput = inputPipe }
        // Built before `run()`, and waited on instead of `waitUntilExit()`,
        // which would run a run loop on whichever pooled thread this queue
        // landed on. See ProcessExitLatch.
        let latch = ProcessExitLatch(process)
        do {
            try process.run()
        } catch {
            return ProcessResult(stdout: Data(), stderr: Data("\(error)".utf8), code: -1,
                                 stdoutTruncated: false)
        }

        if let stdin, let inputPipe {
            DispatchQueue.global(qos: .utility).async {
                try? inputPipe.fileHandleForWriting.write(contentsOf: stdin)
                try? inputPipe.fileHandleForWriting.close()
            }
        }

        let stdout = PipeCapture()
        let stderr = PipeCapture()
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            while true {
                // Whatever has arrived, not a full 64 KB: a pipe held open by
                // something Git left behind never fills, and a short message —
                // a pull's reason for failing — would wait for it forever.
                let chunk = outPipe.fileHandleForReading.availableData
                guard !chunk.isEmpty else { break }
                stdout.append(chunk, limit: stdoutLimit)
            }
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            while true {
                // Whatever has arrived, not a full 64 KB: a pipe held open by
                // something Git left behind never fills, and a short message —
                // a pull's reason for failing — would wait for it forever.
                let chunk = errPipe.fileHandleForReading.availableData
                guard !chunk.isEmpty else { break }
                stderr.append(chunk, limit: Self.maxProcessStderrBytes)
            }
            readers.leave()
        }
        var timedOut = false
        var readersStranded = false
        if let timeout {
            // A stalled transfer (a dropped VPN mid-push) would otherwise hang
            // this call, and with it every later Git action, until Puzzle quits.
            if !latch.wait(seconds: timeout) {
                timedOut = true
                process.terminate()
                if !latch.wait(seconds: 2) {
                    kill(process.processIdentifier, SIGKILL)
                    latch.wait()
                }
            }
            // The child is gone, but whatever it started may still hold the
            // pipes open — `ssh` under a push, the maintenance a fetch leaves
            // running in the background — and the readers see no end of file.
            // Waiting for them gave the deadline away. Past this grace the call
            // returns what was read and leaves the readers to finish alone.
            readersStranded = readers.wait(timeout: .now() + Self.readerGrace) == .timedOut
        } else {
            // No deadline asked for: local Git is slow rather than stuck, and
            // cutting its output short would be worse than waiting for it.
            latch.wait()
            readers.wait()
        }
        let out = stdout.snapshot
        let err = stderr.snapshot
        if timedOut {
            var note = "\ngit gave up after \(Int(timeout ?? 0))s with no result.\n"
            if readersStranded {
                note += "Something it started is still holding its output open, "
                    + "so this may be only part of what it wrote.\n"
            }
            return ProcessResult(stdout: out.data, stderr: err.data + Data(note.utf8),
                                 code: process.terminationStatus == 0 ? -1
                                     : process.terminationStatus,
                                 stdoutTruncated: out.truncated)
        }
        return ProcessResult(stdout: out.data, stderr: err.data,
                             code: process.terminationStatus,
                             stdoutTruncated: out.truncated)
    }

    /// How long a call with a deadline waits, once Git itself has gone, for
    /// its readers to see the end of the pipes before returning what it has.
    static let readerGrace: TimeInterval = 2

    // MARK: - File names, not patterns

    /// Subcommands that raise rather than accept literal pathspecs ("pathspec
    /// magic not supported by this command"). `check-ignore` is left to read
    /// its input as patterns; nothing it decides can lose work — it only says
    /// which staged additions an ignore rule covers, and the `rm` that acts on
    /// its answer reads them literally.
    static let literalPathspecRefusers: Set<String> = ["check-ignore"]

    /// Subcommands that run the repository's hooks, themselves or through a
    /// Git they start. A hook inherits the environment, and it is the user's
    /// own script, written for Git's ordinary reading: told to read pathspecs
    /// literally, a pre-commit hook that lints `git diff --cached -- '*.swift'`
    /// finds nothing to lint and passes.
    ///
    /// Puzzle hands one of these a file name only in `discard`, whose
    /// `restore` (it runs post-checkout) spells the literal reading into each
    /// name with `literalPathspec`. A commit is limited to `.`, which reads the
    /// same either way, and a checkout or a push names branches.
    static let hookRunners: Set<String> = [
        "am", "checkout", "cherry-pick", "commit", "merge", "pull", "push",
        "rebase", "restore", "revert", "switch",
    ]

    /// Whether a Git process reads its pathspecs literally. `arguments` are
    /// what `/usr/bin/env` is handed: `git` and Git's own arguments, perhaps
    /// after a variable or two.
    static func readsPathspecsLiterally(_ arguments: [String]) -> Bool {
        let gitArguments = Array(arguments.drop { $0 != "git" }.dropFirst())
        guard let subcommand = subcommand(of: gitArguments) else { return true }
        return !literalPathspecRefusers.contains(subcommand)
            && !hookRunners.contains(subcommand)
    }

    /// A file name as a pathspec that matches that file alone, for the
    /// commands `hookRunners` keeps the environment's literal reading from.
    static func literalPathspec(_ path: String) -> String {
        ":(literal)" + path
    }

    /// One Git read at a time for the work the UI starts on its own — the
    /// gutter baseline on every tab switch, and anything else driven by typing
    /// or navigation rather than by a click.
    ///
    /// Serialising is what bounds Git here: local commands get no deadline of
    /// their own, because a slow `status` on a large repository — or one behind
    /// a clean/smudge filter — is slow rather than stuck, and a deadline short
    /// enough to catch a hang is short enough to abandon a legitimate result.
    /// Network operations keep their own timeout, where a stall really can be
    /// permanent, and run on `operationQueue` so a 300-second push never sits
    /// in front of a gutter refresh. Callers that no longer want their answer
    /// cancel instead of waiting for it.
    static let workQueue = DispatchQueue(label: "app.puzzle.git", qos: .userInitiated)

    /// Commits, pushes and every other command that changes a repository.
    /// Two places commit — the Git panel and the line over a project's changes
    /// — and one queue between them keeps a commit from one staging while a
    /// checkout or a push from the other is still running.
    static let operationQueue = DispatchQueue(label: "app.puzzle.git-operations",
                                              qos: .userInitiated)

    static let maxDiffBytes = 8 * 1024 * 1024
    static let maxBlobBytes = Document.maxImageFileBytes
    static let maxProcessStderrBytes = 1024 * 1024

    enum BlobResult {
        case data(Data)
        case tooLarge(Int)
        case unavailable(String)
    }

    /// Capture a bounded prefix while continuing to drain Git's pipe, so the
    /// child cannot block and a pathological diff cannot consume unbounded RAM.
    private static func runDiff(_ args: [String], in directory: URL)
        -> (out: String, code: Int32) {
        let result = runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["git"] + args, in: directory, stdoutLimit: maxDiffBytes)
        var text = String(decoding: result.stdout, as: UTF8.self)
        if result.stdoutTruncated {
            text += "\n\n[Diff truncated at 8 MB to limit memory use.]\n"
        }
        return (text, result.code)
    }

    /// Raw bytes from a git command. `run` decodes to String, which mangles
    /// binary payloads — image blobs must come back as Data.
    static func runData(_ args: [String], in directory: URL,
                        limit: Int? = nil) -> Data? {
        let result = runProcess(executable: URL(fileURLWithPath: "/usr/bin/env"),
                                arguments: ["git"] + args, in: directory,
                                stdoutLimit: limit)
        return result.code == 0 && !result.stdoutTruncated ? result.stdout : nil
    }

    /// Whether HEAD lists a path at all.
    ///
    /// Asked of the tree, which is a different object from the blob: "HEAD has
    /// no such path" and "the blob is there and will not read" both come back
    /// from `cat-file` as the same failure, and reading the second as the first
    /// reports a file that is entirely present as brand new — which is what
    /// Revert then writes over it.
    enum HeadPathState { case listed, absent, unknown }

    static func headState(ofProjectPath path: String, in directory: URL) -> HeadPathState {
        // No commits yet is an answer, not a failure: nothing is in HEAD.
        guard run(["rev-parse", "--verify", "--quiet", "HEAD"], in: directory).code == 0 else {
            return .absent
        }
        // `--full-tree` because the path is relative to the repository root
        // rather than to the directory the project was opened on.
        let listed = run(["ls-tree", "--name-only", "--full-tree", "HEAD", "--",
                          repositoryRelativePath(path, in: directory)], in: directory)
        guard listed.code == 0 else { return .unknown }
        return listed.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? .absent : .listed
    }

    /// A file's contents as of a commit (`git show <hash>:<path>`).
    ///
    /// `path` is project-relative, as everything outside this type is. The
    /// translation matters: `HEAD:x` names `x` at the *repository* root, so a
    /// project opened on a subdirectory that skips it asks for the wrong file —
    /// and is answered, successfully, with a different file's contents whenever
    /// the root holds one by the same name.
    static func blob(inCommit hash: String, path: String, in directory: URL) -> BlobResult {
        blob(object: "\(hash):\(repositoryRelativePath(path, in: directory))", in: directory)
    }

    /// The last version Git holds of a change the working tree has deleted:
    /// the index's copy while the deletion is unstaged — all there is of a
    /// file added and then deleted — and HEAD's once `git rm` has staged it.
    ///
    /// `id` is that blob's object name, so a copy kept under it is never
    /// another version's. Nil when Git holds no such version.
    static func deletedVersion(of entry: Status.Entry,
                               in directory: URL) -> (id: String, blob: BlobResult)? {
        let path = repositoryRelativePath(entry.path, in: directory)
        // The index's copy is named by its stage, 0, in full: `:2:x` alone is
        // stage 2 of `x`, not a file named `2:x`.
        let object = entry.indexStatus == "D" ? "HEAD:\(path)" : ":0:\(path)"
        let resolved = run(["rev-parse", "--verify", "--quiet", object], in: directory)
        let id = resolved.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard resolved.code == 0, !id.isEmpty else { return nil }
        // Read by its id: the index may move on between the two calls.
        return (id, blob(object: id, in: directory))
    }

    /// One Git object, read with a ceiling on it.
    ///
    /// The size is asked for first so an oversized blob is reported rather than
    /// half-read: the working file may be small while the history behind it is
    /// not, and the limits that bound an open document say nothing about what
    /// `HEAD` still holds.
    static func blob(object: String, in directory: URL) -> BlobResult {
        let sizeResult = run(["cat-file", "-s", object], in: directory)
        guard sizeResult.code == 0,
              let size = Int(sizeResult.out.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .unavailable(sizeResult.err.isEmpty ? sizeResult.out : sizeResult.err)
        }
        guard size <= maxBlobBytes else { return .tooLarge(size) }
        guard let data = runData(["--no-pager", "show", object],
                                 in: directory, limit: maxBlobBytes) else {
            return .unavailable("Git could not read the blob.")
        }
        return .data(data)
    }

    /// One `git status` call, not seven.
    ///
    /// Porcelain v2's `--branch` header carries the branch name and the
    /// ahead/behind counts, which used to be three more subprocesses
    /// (`rev-parse --abbrev-ref`, `rev-parse @{u}`, `rev-list --count`), and the
    /// repository's root and user name are resolved once per project rather
    /// than per refresh. A git subprocess costs ~65 ms here whatever it asks
    /// for, and a status refresh runs on every save.
    static func status(in directory: URL, includeDiffStats: Bool = true) -> Status {
        guard let info = repositoryInfo(for: directory) else {
            return Status(branch: "", entries: [], isRepo: false)
        }
        // `--untracked-files=all` lists individual files instead of collapsing
        // whole untracked directories into one entry (matches Zed's panel).
        // Paths are rooted at the repository even when Git runs from a nested
        // project, so they are cut back to the project below. `-z` disables
        // C-style quoting and supports newlines, quotes, backslashes and the
        // literal text " -> " in file names.
        let result = run(["status", "--porcelain=v2", "--branch", "-z",
                          "--untracked-files=all", "--", "."], in: directory)
        guard result.code == 0 else {
            return Status(branch: "", entries: [], isRepo: false)
        }
        var status = parseStatus(result.out, prefix: info.prefix)
        status.userName = info.userName
        if includeDiffStats, !status.entries.isEmpty {
            let hasHead = !status.head.isEmpty && status.head != "(initial)"
            status.entries = attachDiffStats(status.entries, in: directory,
                                             prefix: info.prefix, hasHead: hasHead)
        }
        return status
    }

    /// Attach diff stats to an already-fetched `Status` without re-running `git status`.
    static func withDiffStats(_ status: Status, in directory: URL) -> Status {
        guard status.isRepo, !status.entries.isEmpty,
              let info = repositoryInfo(for: directory) else { return status }
        var copy = status
        let hasHead = !copy.head.isEmpty && copy.head != "(initial)"
        copy.entries = attachDiffStats(copy.entries, in: directory,
                                       prefix: info.prefix, hasHead: hasHead)
        return copy
    }

    /// Populate per-file `+N / -M` line counts for working-tree changes in one
    /// fast `git diff --numstat -z` call, plus capped line counts for untracked text files.
    static func attachDiffStats(_ entries: [Status.Entry], in directory: URL,
                                prefix: String, hasHead: Bool,
                                maxUntrackedFiles: Int = 200,
                                maxUntrackedTotalBytes: Int = 4 * 1024 * 1024) -> [Status.Entry] {
        var counts: [String: (add: Int, del: Int)] = [:]
        if entries.contains(where: { !$0.isUntracked }) {
            let diffArgs = hasHead
                ? ["diff", "--no-relative", "--numstat", "-z", "HEAD", "--", "."]
                : ["diff", "--no-relative", "--cached", "--numstat", "-z", "--", "."]
            let diff = run(diffArgs, in: directory)
            if diff.code == 0, !diff.out.isEmpty {
                counts = parseNumstat(diff.out, prefix: prefix)
            }
        }
        var scannedUntrackedFiles = 0
        var scannedUntrackedBytes = 0
        func scanLinesWithBudget(at url: URL) -> Int? {
            guard scannedUntrackedFiles < maxUntrackedFiles,
                  scannedUntrackedBytes < maxUntrackedTotalBytes else { return nil }
            let remaining = maxUntrackedTotalBytes - scannedUntrackedBytes
            guard let result = countTextLines(at: url, maxBytes: min(262_144, remaining)) else {
                return nil
            }
            scannedUntrackedFiles += 1
            scannedUntrackedBytes += result.bytes
            return result.lines
        }
        return entries.map { entry in
            var copy = entry
            if !hasHead && entry.indexStatus == "A" && entry.worktreeStatus != " " {
                // Before the first commit, --cached describes the index only.
                // Count the current file if it changed again after staging.
                let lines = entry.worktreeStatus == "D" ? 0 :
                    scanLinesWithBudget(at: directory.appendingPathComponent(entry.path))
                copy.additions = lines
                copy.deletions = lines == nil ? nil : 0
            } else if let stat = counts[entry.path] {
                copy.additions = stat.add
                copy.deletions = stat.del
            } else if entry.isUntracked {
                if let lines = scanLinesWithBudget(at: directory.appendingPathComponent(entry.path)) {
                    copy.additions = lines
                    copy.deletions = 0
                }
            }
            return copy
        }
    }

    /// Parse `git diff --numstat -z` output into project-relative path -> (additions, deletions).
    static func parseNumstat(_ output: String, prefix: String) -> [String: (add: Int, del: Int)] {
        var result: [String: (add: Int, del: Int)] = [:]
        let tokens = output.split(separator: "\0", omittingEmptySubsequences: false)
        var i = 0
        while i < tokens.count {
            let token = String(tokens[i])
            i += 1
            guard !token.isEmpty else { continue }
            let parts = token.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count >= 2,
                  let add = Int(parts[0]),
                  let del = Int(parts[1]) else {
                // Binary files emit "-\t-\tpath"; renames with empty third field consume 2 extra NUL tokens.
                if parts.count >= 3, parts[2].isEmpty { i += 2 }
                continue
            }
            let repoPath: String
            if parts.count == 3, !parts[2].isEmpty {
                repoPath = String(parts[2])
            } else if i + 1 < tokens.count {
                // Rename/copy format in `-z`: "<add>\t<del>\t\0<old>\0<new>\0"
                repoPath = String(tokens[i + 1])
                i += 2
            } else {
                continue
            }
            if let projectPath = projectRelativePath(repoPath, prefix: prefix) {
                result[projectPath] = (add, del)
            }
        }
        return result
    }

    private static func countTextLines(at url: URL, maxBytes: Int = 262_144) -> (lines: Int, bytes: Int)? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize, size <= maxBytes else { return nil }
        guard size > 0 else { return (0, 0) }
        guard let data = try? Data(contentsOf: url),
              data.count <= maxBytes,
              !data.contains(0) else { return nil }
        var lines = 0
        for byte in data where byte == 0x0A { lines += 1 }
        if data.last != 0x0A { lines += 1 }
        return (lines, data.count)
    }

    /// Porcelain v2 records, NUL separated, mapped back onto the two-character
    /// codes the rest of the app reads. The shape is Git's, not ours:
    ///
    ///     # branch.head main
    ///     # branch.ab +1 -0
    ///     1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
    ///     2 <XY> … <score> <path> NUL <original path>
    ///     u <XY> … <path>
    ///     ? <path>
    static func parseStatus(_ output: String, prefix: String) -> Status {
        var branch = ""
        var head = ""
        var ahead = 0
        var hasUpstream = false
        var entries: [Status.Entry] = []
        let records = output.split(separator: "\0", omittingEmptySubsequences: true)
        var index = 0

        func add(code: String, path: String, originalPath: String? = nil) {
            guard let projectPath = projectRelativePath(path, prefix: prefix) else { return }
            let original = originalPath.flatMap { projectRelativePath($0, prefix: prefix) }
            entries.append(Status.Entry(code: code, path: projectPath, originalPath: original))
        }

        while index < records.count {
            let record = String(records[index])
            index += 1
            guard let kind = record.first else { continue }
            switch kind {
            case "#":
                let fields = record.split(separator: " ", maxSplits: 2,
                                          omittingEmptySubsequences: true)
                guard fields.count >= 3 else { continue }
                switch fields[1] {
                case "branch.head":
                    // Git spells a detached HEAD "(detached)"; the panels have
                    // always shown it as "detached".
                    branch = fields[2] == "(detached)" ? "detached" : String(fields[2])
                case "branch.oid":
                    head = String(fields[2])
                case "branch.upstream":
                    hasUpstream = true
                case "branch.ab":
                    let counts = fields[2].split(separator: " ")
                    if let first = counts.first, first.hasPrefix("+"),
                       let count = Int(first.dropFirst()) {
                        ahead = count
                    }
                default: break
                }
            case "1", "2", "u":
                // Everything before the path is fixed-width fields; the path
                // itself may contain spaces, so it takes what is left.
                let leading = kind == "1" ? 8 : (kind == "2" ? 9 : 10)
                let fields = record.split(separator: " ", maxSplits: leading,
                                          omittingEmptySubsequences: true)
                guard fields.count == leading + 1 else { continue }
                // v2 writes an unchanged side as `.`, v1 as a space, and every
                // reader of `code` tests against the space.
                let code = String(fields[1]).replacingOccurrences(of: ".", with: " ")
                if kind == "2" {
                    // In -z mode a rename's original path is the next record.
                    let original = index < records.count ? String(records[index]) : nil
                    index += 1
                    add(code: code, path: String(fields[leading]), originalPath: original)
                } else {
                    add(code: code, path: String(fields[leading]))
                }
            case "?", "!":
                let path = String(record.dropFirst(2))
                add(code: kind == "?" ? "??" : "!!", path: path)
            default:
                continue
            }
        }
        return Status(branch: branch.isEmpty ? "detached" : branch, entries: entries,
                      isRepo: true, head: head, ahead: ahead, hasUpstream: hasUpstream)
    }

    /// What a project's repository is, and who commits from it. None of this
    /// changes while a window is open, and each field used to be a subprocess
    /// inside every status refresh.
    ///
    /// Only positive answers are cached: a directory that is not a repository
    /// yet may become one (`git init`), and the next refresh has to see that.
    private struct RepositoryInfo {
        /// The project's path relative to the repository root, empty when the
        /// project *is* the root.
        let prefix: String
        let userName: String
    }
    private static var repositoryInfoCache: [String: RepositoryInfo] = [:]
    /// Status refreshes run on more than one background queue.
    private static let repositoryInfoLock = NSLock()

    private static func repositoryInfo(for directory: URL) -> RepositoryInfo? {
        let key = directory.standardizedFileURL.resolvingSymlinksInPath().path
        repositoryInfoLock.lock()
        let cached = repositoryInfoCache[key]
        repositoryInfoLock.unlock()
        if let cached { return cached }

        let toplevel = run(["rev-parse", "--show-toplevel"], in: directory)
        guard toplevel.code == 0 else { return nil }
        let info = RepositoryInfo(prefix: prefix(of: directory, under: toplevel.out),
                                  userName: configuredUserName(in: directory))
        // A repository with no name configured is the one case worth asking
        // about again: committing fails until it has one, and the user is
        // likely to be setting it right now.
        guard !info.userName.isEmpty else { return info }
        repositoryInfoLock.lock()
        repositoryInfoCache[key] = info
        repositoryInfoLock.unlock()
        return info
    }

    /// Drop what was resolved once, for when the repository itself changed
    /// under the window — a different root, or a new `user.name`.
    static func forgetRepositoryInfo() {
        repositoryInfoLock.lock()
        repositoryInfoCache.removeAll()
        repositoryInfoLock.unlock()
    }

    private static func prefix(of directory: URL, under toplevel: String) -> String {
        var rootPath = toplevel
        if rootPath.last == "\n" { rootPath.removeLast() }
        let root = URL(fileURLWithPath: rootPath).standardizedFileURL.resolvingSymlinksInPath()
        let project = directory.standardizedFileURL.resolvingSymlinksInPath()
        guard project.path != root.path, project.path.hasPrefix(root.path + "/") else { return "" }
        return String(project.path.dropFirst(root.path.count + 1))
    }

    /// The name commits made here will carry: the repository's `user.name` if it
    /// sets one, otherwise whatever the global config resolves to. Empty when
    /// Git has no name configured at all, in which case committing would fail.
    static func configuredUserName(in directory: URL) -> String {
        let result = run(["config", "--get", "user.name"], in: directory)
        guard result.code == 0 else { return "" }
        return result.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How many commits are ahead of the tracking branch, and whether there is
    /// one at all. A branch with no upstream returns `(0, false)`: nothing has
    /// been pushed anywhere, so calling every commit "unpushed" would be noise.
    static func aheadCount(in directory: URL) -> (ahead: Int, hasUpstream: Bool) {
        let upstream = run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"],
                           in: directory)
        guard upstream.code == 0 else { return (0, false) }
        let counted = run(["rev-list", "--count", "@{u}..HEAD"], in: directory)
        guard counted.code == 0,
              let n = Int(counted.out.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return (0, true)
        }
        return (n, true)
    }

    /// Short hashes of commits not yet on the upstream branch.
    static func unpushedHashes(in directory: URL) -> Set<String> {
        let upstream = run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"],
                           in: directory)
        guard upstream.code == 0 else { return [] }
        let result = run(["--no-pager", "rev-list", "--abbrev-commit", "@{u}..HEAD"],
                         in: directory)
        guard result.code == 0 else { return [] }
        return Set(result.out.split(separator: "\n", omittingEmptySubsequences: true)
                     .map { $0.trimmingCharacters(in: .whitespaces) })
    }

    /// Result of a remote operation, for reporting success or failure.
    struct RemoteResult {
        let ok: Bool
        let message: String
    }

    static func branches(in directory: URL) -> [Branch] {
        let current = run(["branch", "--show-current"], in: directory)
            .out.trimmingCharacters(in: .whitespacesAndNewlines)
        // `for-each-ref` uses `%00` for a NUL byte. `%x00` belongs to the
        // pretty-log formatter and is emitted literally here, which previously
        // turned `main` into an invalid name such as `main%x00origin/main`.
        // Read tip metadata in the same `for-each-ref` process. The previous
        // implementation spawned an additional `git log` for every branch,
        // making the Branch tab scale linearly with process startup cost.
        let refs = run([
            "for-each-ref",
            "--format=%(refname:short)%00%(upstream:short)%00%(authorname)%00%(authordate:format:%Y-%m-%d %H:%M)%00%(authordate:unix)",
            "refs/heads",
        ], in: directory)
        guard refs.code == 0 else { return [] }

        var branches: [Branch] = []
        var localNames: Set<String> = []
        var representedRemoteRefs: Set<String> = []
        for record in refs.out.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = record.split(separator: "\0", omittingEmptySubsequences: false)
            guard let rawName = fields.first else { continue }
            let name = String(rawName)
            localNames.insert(name)
            guard fields.count >= 5,
                  let timestamp = Int64(fields[4]) else { continue }
            let upstream = String(fields[1])
            if !upstream.isEmpty { representedRemoteRefs.insert(upstream) }
            let upstreamParts = upstream.split(separator: "/", maxSplits: 1).map(String.init)
            branches.append(Branch(
                name: name,
                author: String(fields[2]),
                createdAt: String(fields[3]),
                createdTimestamp: timestamp,
                isCurrent: name == current,
                isRemote: false,
                upstreamRemote: upstreamParts.first,
                upstreamBranch: upstreamParts.count > 1 ? upstreamParts[1] : nil))
        }

        // Include remote-only branches already known to this clone. Symbolic
        // refs such as origin/HEAD and refs represented by a local branch are
        // omitted so the list has one actionable row per logical branch.
        let remoteRefs = run([
            "for-each-ref",
            "--format=%(refname:short)%00%(symref)%00%(authorname)%00%(authordate:format:%Y-%m-%d %H:%M)%00%(authordate:unix)",
            "refs/remotes",
        ], in: directory)
        if remoteRefs.code == 0 {
            for record in remoteRefs.out.split(separator: "\n", omittingEmptySubsequences: true) {
                let fields = record.split(separator: "\0", omittingEmptySubsequences: false)
                guard let rawName = fields.first else { continue }
                let name = String(rawName)
                guard fields.count >= 5,
                      let timestamp = Int64(fields[4]) else { continue }
                let symref = String(fields[1])
                guard symref.isEmpty,
                      !representedRemoteRefs.contains(name) else { continue }
                let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2,
                      !localNames.contains(parts[1]) else { continue }
                branches.append(Branch(
                    name: name,
                    author: String(fields[2]),
                    createdAt: String(fields[3]),
                    createdTimestamp: timestamp,
                    isCurrent: false,
                    isRemote: true,
                    upstreamRemote: parts[0],
                    upstreamBranch: parts[1]))
            }
        }
        return branches.sorted {
            if $0.createdTimestamp != $1.createdTimestamp {
                return $0.createdTimestamp > $1.createdTimestamp
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func remotes(in directory: URL) -> [Remote] {
        let names = run(["remote"], in: directory)
        guard names.code == 0 else { return [] }
        return names.out.split(separator: "\n", omittingEmptySubsequences: true).compactMap { raw in
            let name = String(raw)
            let fetch = run(["remote", "get-url", name], in: directory)
            guard fetch.code == 0 else { return nil }
            let push = run(["remote", "get-url", "--push", name], in: directory)
            return Remote(
                name: name,
                fetchURL: fetch.out.trimmingCharacters(in: .whitespacesAndNewlines),
                pushURL: (push.code == 0 ? push.out : fetch.out)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func createBranch(_ name: String, from base: String,
                             in directory: URL) -> RemoteResult {
        remote(["checkout", "-b", name, base], in: directory, verb: "Create branch")
    }

    static func switchBranch(_ name: String, in directory: URL) -> RemoteResult {
        remote(["checkout", name], in: directory, verb: "Switch branch")
    }

    static func switchBranch(_ branch: Branch, in directory: URL) -> RemoteResult {
        guard branch.isRemote,
              let localName = branch.upstreamBranch else {
            return switchBranch(branch.name, in: directory)
        }
        return remote(["checkout", "--track", "-b", localName, branch.name],
                      in: directory, verb: "Switch branch")
    }

    static func deleteBranch(_ name: String, in directory: URL) -> RemoteResult {
        remote(["branch", "-d", name], in: directory, verb: "Delete branch",
               writesRefs: true)
    }

    static func deleteBranch(_ branch: Branch, in directory: URL) -> RemoteResult {
        guard branch.isRemote,
              let remoteName = branch.upstreamRemote,
              let remoteBranch = branch.upstreamBranch else {
            return deleteBranch(branch.name, in: directory)
        }
        return remote(["push", remoteName, "--delete", remoteBranch],
                      in: directory, verb: "Delete remote branch", writesRefs: true)
    }

    static func saveRemote(name: String, fetchURL: String, pushURL: String,
                           in directory: URL) -> RemoteResult {
        let existing = run(["remote", "get-url", name], in: directory).code == 0
        let result = existing
            ? run(["remote", "set-url", name, fetchURL], in: directory)
            : run(["remote", "add", name, fetchURL], in: directory)
        guard result.code == 0 else {
            return RemoteResult(ok: false, message: result.err.isEmpty ? result.out : result.err)
        }

        let push = pushURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !push.isEmpty, push != fetchURL else {
            // An omitted/equal push URL means "use the fetch URL". Remove a
            // previously configured pushurl instead of silently retaining it.
            let unset = run(["config", "--unset-all", "remote.\(name).pushurl"],
                            in: directory)
            guard unset.code == 0 || unset.code == 5 else {
                return RemoteResult(ok: false,
                                    message: unset.err.isEmpty ? unset.out : unset.err)
            }
            return RemoteResult(ok: true, message: "Remote \(name) saved.")
        }
        let pushResult = run(["remote", "set-url", "--push", name, push], in: directory)
        guard pushResult.code == 0 else {
            return RemoteResult(ok: false,
                                message: pushResult.err.isEmpty ? pushResult.out : pushResult.err)
        }
        return RemoteResult(ok: true, message: "Remote \(name) saved.")
    }

    static func push(to remoteName: String, in directory: URL) -> RemoteResult {
        let branch = run(["branch", "--show-current"], in: directory)
            .out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else {
            return RemoteResult(ok: false, message: "Detached HEAD — nothing to push.")
        }
        let hasUpstream = aheadCount(in: directory).hasUpstream
        let args = hasUpstream
            ? ["push", remoteName, branch]
            : ["push", "--set-upstream", remoteName, branch]
        return remote(args, in: directory, verb: "Push", writesRefs: true)
    }

    /// Anything that talks to a server. Local work has no ceiling — a big
    /// commit is slow but always progressing — while a network stall is
    /// indistinguishable from a hang, so those calls get one.
    static let networkTimeout: TimeInterval = 300

    /// Run `body` while no other command that writes this repository's refs
    /// is running in it.
    ///
    /// Git guards each ref with a lock file and refuses, rather than waits,
    /// when another process holds it: a push landing while a fetch updates
    /// `refs/remotes`, or a branch delete while `fetch --prune` rewrites
    /// `packed-refs`, fails with "cannot lock ref". Those commands come from
    /// several places — the background fetch, a project row's pull, the Git
    /// panel, the commit line, another window on the same project — on
    /// different queues, so the turn-taking is per repository here rather
    /// than per caller. Keyed by the repository's common Git directory, so
    /// two folders of one repository, or two of its worktrees, share a lock.
    ///
    /// Blocks the calling thread until its turn: never call it on the main
    /// thread for a command that talks to a server.
    static func exclusively<T>(in directory: URL, _ body: () -> T) -> T {
        let lock = refLock(for: directory)
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private static var refLocks: [String: NSRecursiveLock] = [:]
    private static let refLocksGuard = NSLock()

    private static func refLock(for directory: URL) -> NSRecursiveLock {
        let common = run(["rev-parse", "--git-common-dir"], in: directory)
        let key: String
        if common.code == 0 {
            let path = common.out.trimmingCharacters(in: .whitespacesAndNewlines)
            key = URL(fileURLWithPath: path, relativeTo: directory)
                .standardizedFileURL.resolvingSymlinksInPath().path
        } else {
            key = directory.standardizedFileURL.resolvingSymlinksInPath().path
        }
        refLocksGuard.lock()
        defer { refLocksGuard.unlock() }
        if let lock = refLocks[key] { return lock }
        let lock = NSRecursiveLock()
        refLocks[key] = lock
        return lock
    }

    /// `writesRefs`: the command moves branches or remote-tracking branches,
    /// so it takes its turn with the others that do — see `exclusively`.
    private static func remote(_ args: [String], in directory: URL,
                               verb: String, writesRefs: Bool = false) -> RemoteResult {
        let result = writesRefs
            ? exclusively(in: directory) { run(args, in: directory, timeout: networkTimeout) }
            : run(args, in: directory, timeout: networkTimeout)
        if result.code == 0 {
            let text = (result.out + result.err).trimmingCharacters(in: .whitespacesAndNewlines)
            return RemoteResult(ok: true, message: text.isEmpty ? "\(verb) succeeded." : text)
        }
        let text = result.err.isEmpty ? result.out : result.err
        let detail = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return RemoteResult(
            ok: false,
            message: detail.isEmpty ? "\(verb) failed (Git exit code \(result.code))." : detail)
    }

    static func push(in directory: URL) -> RemoteResult {
        // A branch with no upstream needs one setting, or push fails with a
        // "no upstream" error that reads like a bug rather than a first push.
        if aheadCount(in: directory).hasUpstream {
            return remote(["push"], in: directory, verb: "Push", writesRefs: true)
        }
        let branch = run(["rev-parse", "--abbrev-ref", "HEAD"], in: directory)
            .out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty, branch != "HEAD" else {
            return RemoteResult(ok: false, message: "Detached HEAD — nothing to push.")
        }
        let remoteNames = run(["remote"], in: directory).out
            .split(whereSeparator: \Character.isNewline)
            .map(String.init)
        let target: String
        if remoteNames.contains("origin") {
            target = "origin"
        } else if remoteNames.count == 1, let onlyRemote = remoteNames.first {
            target = onlyRemote
        } else if remoteNames.isEmpty {
            return RemoteResult(ok: false, message: "No remote repository is configured.")
        } else {
            return RemoteResult(
                ok: false,
                message: "This branch has no upstream. Choose a specific ‘Push to …’ item from the Push menu.")
        }
        return remote(["push", "--set-upstream", target, branch], in: directory,
                      verb: "Push", writesRefs: true)
    }

    static func fetch(in directory: URL) -> RemoteResult {
        remote(["fetch", "--all", "--prune"], in: directory, verb: "Fetch", writesRefs: true)
    }

    static func pull(in directory: URL) -> RemoteResult {
        remote(["pull", "--ff-only"], in: directory, verb: "Pull", writesRefs: true)
    }

    /// Stage every change inside the opened project, without reaching into
    /// sibling paths when the project is a subfolder of a larger repository.
    ///
    /// A file that was staged while untracked remains in the index after a
    /// later .gitignore edit. Reconcile those newly-added paths after `git add`
    /// so saving .gitignore immediately has the behavior users expect. Existing
    /// tracked files are deliberately retained: Git ignore rules never untrack
    /// committed content.
    @discardableResult
    static func stageAll(in directory: URL) -> (out: String, err: String, code: Int32) {
        let staged = run(["add", "-A", "--", "."], in: directory)
        guard staged.code == 0 else { return staged }
        let reconciled = unstageIgnoredAdditions(in: directory)
        return reconciled.code == 0 ? staged : reconciled
    }

    /// Remove only index entries whose status is Added and whose working-copy
    /// path now matches the active ignore rules. `git rm --cached` leaves the
    /// file on disk; `-f` is safe here because the A-status filter proves there
    /// is no version in HEAD to lose.
    @discardableResult
    static func unstageIgnoredAdditions(in directory: URL,
                                        status snapshot: Status? = nil)
        -> (out: String, err: String, code: Int32) {
        let additions = (snapshot ?? status(in: directory, includeDiffStats: false)).entries
            .filter { $0.indexStatus == "A" }
            .map(\.path)
        guard !additions.isEmpty else { return ("", "", 0) }

        var ignored: [String] = []
        // Keep command lines bounded for generated repositories with thousands
        // of staged additions.
        for start in stride(from: 0, to: additions.count, by: 200) {
            let end = min(additions.count, start + 200)
            let paths = Array(additions[start..<end])
            let input = Data((paths.joined(separator: "\0") + "\0").utf8)
            let checked = run(["check-ignore", "--no-index", "--stdin", "-z"],
                              input: input, in: directory)
            // check-ignore uses exit 1 to mean "no paths matched".
            guard checked.code == 0 || checked.code == 1 else { return checked }
            ignored.append(contentsOf: checked.out
                .split(separator: "\0", omittingEmptySubsequences: true)
                .map(String.init))
        }
        guard !ignored.isEmpty else { return ("", "", 0) }

        var output = ""
        var errors = ""
        for start in stride(from: 0, to: ignored.count, by: 200) {
            let end = min(ignored.count, start + 200)
            let removed = run(["rm", "--cached", "-q", "-f", "--ignore-unmatch", "--"]
                              + Array(ignored[start..<end]), in: directory)
            output += removed.out
            errors += removed.err
            guard removed.code == 0 else {
                return (output, errors, removed.code)
            }
        }
        return (output, errors, 0)
    }

    /// Whether the change's displayed path has a version in HEAD. A newly
    /// added file has no committed contents to restore, so discarding it means
    /// moving the working copy to Trash after removing it from the index.
    /// What discarding does, in the words both warnings use.
    static func discardConsequence(removesFile: Bool) -> String {
        removesFile
            ? "This file has no committed version. It will be removed from Git and moved to Trash. Puzzle cannot undo the action; recovery is possible only while the item remains in Trash."
            : "All uncommitted changes to this file, including staged changes, will be replaced with the version in HEAD. Git cannot restore the discarded edits."
    }

    static func discardRemovesFile(_ entry: Status.Entry, in directory: URL) -> Bool {
        if entry.code.contains("R"), let originalPath = entry.originalPath {
            return run(["cat-file", "-e", "HEAD:\(repositoryRelativePath(originalPath, in: directory))"],
                       in: directory).code != 0
        }
        return run(["cat-file", "-e", "HEAD:\(repositoryRelativePath(entry.path, in: directory))"],
                   in: directory).code != 0
    }

    /// Discard every listed entry, one at a time so each keeps the single-file
    /// semantics: tracked files return to HEAD, new files go to the Trash. Stops
    /// at the first failure and reports it, leaving the rest untouched.
    static func discardAll(_ entries: [Status.Entry], in directory: URL)
        -> (discarded: Int, failure: String?) {
        var discarded = 0
        for entry in entries {
            let result = discard(entry, in: directory)
            guard result.ok else { return (discarded, result.message) }
            discarded += 1
        }
        return (discarded, nil)
    }

    /// Restore one status entry to its HEAD state without touching unrelated
    /// project files. Renames restore both names; copies and additions remove
    /// only the newly created path. New files are moved to Trash so the action
    /// remains recoverable outside Git.
    static func discard(_ entry: Status.Entry, in directory: URL) -> RemoteResult {
        let removesFile = discardRemovesFile(entry, in: directory)
        if !removesFile {
            var paths = [entry.path]
            if entry.code.contains("R"), let originalPath = entry.originalPath {
                paths.append(originalPath)
            }
            let result = run(["restore", "--source=HEAD", "--staged", "--worktree", "--"]
                             + paths.map(literalPathspec), in: directory)
            guard result.code == 0 else {
                return RemoteResult(ok: false,
                                    message: result.err.isEmpty ? result.out : result.err)
            }
            return RemoteResult(ok: true, message: "Changes to \(entry.path) were discarded.")
        }

        let target = directory.appendingPathComponent(entry.path).standardizedFileURL
        let project = directory.standardizedFileURL
        guard target.path.hasPrefix(project.path + "/") else {
            return RemoteResult(ok: false, message: "Refusing to discard a path outside the project.")
        }

        let unstaged = run(["rm", "--cached", "-f", "--ignore-unmatch", "--", entry.path],
                           in: directory)
        guard unstaged.code == 0 else {
            return RemoteResult(ok: false,
                                message: unstaged.err.isEmpty ? unstaged.out : unstaged.err)
        }
        guard FileManager.default.fileExists(atPath: target.path) else {
            return RemoteResult(ok: true, message: "New file \(entry.path) was removed from Git.")
        }
        do {
            try FileManager.default.trashItem(at: target, resultingItemURL: nil)
            return RemoteResult(ok: true, message: "New file \(entry.path) was moved to Trash.")
        } catch {
            // Put the index back the way the panel presents it if Trash failed.
            _ = run(["add", "-A", "--", entry.path], in: directory)
            return RemoteResult(ok: false,
                                message: "Could not move \(entry.path) to Trash: \(error.localizedDescription)")
        }
    }

    /// Stage and commit every change in the opened project. Staging at the
    /// commit boundary captures edits made after the last panel refresh. The
    /// path-limited commit keeps staged sibling-project changes in the index.
    @discardableResult
    static func commit(_ message: String,
                       in directory: URL) -> (out: String, err: String, code: Int32) {
        let staged = stageAll(in: directory)
        guard staged.code == 0 else { return staged }
        return run(["commit", "-m", message, "--", "."], in: directory)
    }

    /// Authorship of a single line, for the inline blame annotation.
    struct BlameLine {
        let author: String
        let date: String            // "2026-07-27 12:04"
        let summary: String         // commit subject
        let isUncommitted: Bool

        /// What the editor renders at the end of the line.
        var inlineText: String {
            isUncommitted ? "You · Uncommitted changes"
                          : "\(author) · \(date) · \(summary)"
        }
    }

    /// Blame one line of a file. `line` is 1-based.
    ///
    /// Uses `--porcelain` because the human-readable format's columns shift
    /// with name and date width, and it's the only form that reliably marks an
    /// uncommitted line (all-zero hash).
    static func blame(file: URL, line: Int, in directory: URL) -> BlameLine? {
        guard line > 0 else { return nil }
        let relative = file.path.hasPrefix(directory.path + "/")
            ? String(file.path.dropFirst(directory.path.count + 1))
            : file.path
        let result = run(["--no-pager", "blame", "--porcelain",
                          "-L", "\(line),\(line)", "--", relative], in: directory)
        guard result.code == 0, !result.out.isEmpty else { return nil }

        var author = "", summary = ""
        var timestamp: TimeInterval?
        var uncommitted = false
        for raw in result.out.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(raw)
            if text.hasPrefix("author ") {
                author = String(text.dropFirst(7))
            } else if text.hasPrefix("author-time ") {
                timestamp = TimeInterval(String(text.dropFirst(12)))
            } else if text.hasPrefix("summary ") {
                summary = String(text.dropFirst(8))
            }
            // A not-yet-committed line blames to the all-zero hash.
            if text.hasPrefix("00000000") { uncommitted = true }
        }
        guard !author.isEmpty || uncommitted else { return nil }

        var stamp = ""
        if let timestamp {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            stamp = formatter.string(from: Date(timeIntervalSince1970: timestamp))
        }
        return BlameLine(author: author.isEmpty ? "You" : author, date: stamp,
                         summary: summary, isUncommitted: uncommitted)
    }

    /// Recent commits: every branch for the Git panel's History graph, or
    /// with `allBranches` false only the current branch's — HEAD and what is
    /// behind it — for the history under a project's changes.
    static func log(in directory: URL, limit: Int = 40,
                    allBranches: Bool = true) -> [Commit] {
        // NUL is the one byte commit metadata cannot contain, so neither an
        // unusual subject nor an author name can shift these fields.
        //
        // Full IDs identify graph nodes; the abbreviated hash is display only.
        // Topological order keeps children above parents, even with skewed
        // clocks, and groups each branch instead of interleaving its dates.
        let format = "%h%x00%s%x00%an%x00%ad%x00%ae%x00%P%x00%D%x00%H"
        // `--all` makes History a repository graph instead of a HEAD-only
        // ancestry list. Without every branch tip in the walk, commits on an
        // unmerged branch never reserve a lane and branch decorations along
        // HEAD misleadingly look like they all belong to the same line. The
        // project's own history draws no graph and is the branch's list, so
        // it leaves `--all` out and Git walks from HEAD.
        //
        // `--full-history` because of the pathspec: with one, Git simplifies
        // the history it walks — a merge that changed nothing under the path
        // relative to its first parent is dropped, and with it every commit
        // that only ever reached this branch through that merge. The list is
        // meant to hold everything behind HEAD, including work done on a
        // branch that was merged in.
        // `--parents` also enables parent rewriting: commits touching only a
        // sibling project must not leave dangling edges in the visible graph.
        let result = run(["--no-pager", "log", "-z"] + (allBranches ? ["--all"] : [])
                            + ["--topo-order", "--full-history",
                               "--decorate=full",
                               "--parents",
                               "--pretty=format:" + format,
                               "--date=format:%Y-%m-%d %H:%M", "-n", "\(limit)",
                               "--", "."], in: directory)
        guard result.code == 0 else { return [] }
        return parseLog(result.out, fieldsPerCommit: 8)
    }

    /// Commit whose branch owns the graph's long-lived trunk lane. Resolve it
    /// independently of the paged log so loading more rows never changes the
    /// lane assignment of commits already on screen.
    static func historyGraphTrunk(in directory: URL) -> String? {
        let result = run(["for-each-ref", "--format=%(objectname)%00%(refname)%00%(symref)",
                          "refs/heads", "refs/remotes"], in: directory)
        guard result.code == 0 else { return nil }
        let records = result.out.split(separator: "\n").compactMap { line -> (String, String, String)? in
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
            guard fields.count == 3 else { return nil }
            return (String(fields[0]), String(fields[1]), String(fields[2]))
        }
        if let remoteHead = records.first(where: {
            $0.1.hasPrefix("refs/remotes/") && $0.1.hasSuffix("/HEAD") && !$0.2.isEmpty
        }) {
            return remoteHead.0
        }
        for name in ["main", "master", "trunk", "develop"] {
            if let local = records.first(where: { $0.1 == "refs/heads/\(name)" }) {
                return local.0
            }
        }
        return nil
    }

    /// Splits `-z` log output into commits. `fieldsPerCommit` says whether the
    /// format carried the graph fields.
    private static func parseLog(_ output: String, fieldsPerCommit: Int) -> [Commit] {
        let fields = output.split(separator: "\0", omittingEmptySubsequences: false)
        var commits: [Commit] = []
        var index = 0
        while index + fieldsPerCommit - 1 < fields.count {
            var commit = Commit(shortHash: String(fields[index]),
                                subject: String(fields[index + 1]),
                                author: String(fields[index + 2]),
                                absoluteDate: String(fields[index + 3]),
                                email: String(fields[index + 4]))
            if fieldsPerCommit >= 7 {
                commit.parents = String(fields[index + 5])
                    .split(separator: " ").map(String.init)
                commit.refs = String(fields[index + 6])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if fieldsPerCommit >= 8 {
                commit.fullHash = String(fields[index + 7])
            }
            commits.append(commit)
            index += fieldsPerCommit
        }
        return commits
    }

    /// Commits that touched one file, following it across renames.
    static func log(file: URL, in directory: URL, limit: Int = 100) -> [Commit] {
        let root = directory.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return [] }
        let relative = String(path.dropFirst(prefix.count))
        let format = "%h%x00%s%x00%an%x00%ad%x00%ae"
        let result = run(["--no-pager", "log", "-z", "--follow",
                          "--pretty=format:" + format,
                          "--date=format:%Y-%m-%d %H:%M", "-n", "\(limit)",
                          "--", relative], in: directory)
        guard result.code == 0 else { return [] }
        let fields = result.out.split(separator: "\0", omittingEmptySubsequences: false)
        var commits: [Commit] = []
        var index = 0
        while index + 4 < fields.count {
            commits.append(Commit(shortHash: String(fields[index]),
                                  subject: String(fields[index + 1]),
                                  author: String(fields[index + 2]),
                                  absoluteDate: String(fields[index + 3]),
                                  email: String(fields[index + 4])))
            index += 5
        }
        return commits
    }

    /// Unified diff for one path. Untracked files have no diff against the
    /// index, so they're rendered as an all-additions diff of the file itself.
    /// The diff for one working-tree path, without taking a status snapshot.
    ///
    /// This runs when a diff tab whose buffer was dropped is opened again, on
    /// the main thread, so it asks Git about one path rather than scanning the
    /// repository. Nil when the path no longer has a change to show.
    static func diff(forPath path: String, in directory: URL,
                     wholeFile: Bool = false) -> String? {
        let context = wholeFile ? [wholeFileContext] : []
        for args in [["--no-pager", "diff", "--no-color"] + context + ["--", path],
                     ["--no-pager", "diff", "--no-color", "--cached"] + context + ["--", path]] {
            let result = runDiff(args, in: directory)
            if !result.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return wholeFile ? DiffHighlighter.wholeFileBody(of: result.out) : result.out
            }
        }
        // Git prints nothing for an untracked file; the panel shows the whole
        // file as an addition instead, and so must this.
        let untracked = run(["ls-files", "--others", "--error-unmatch", "--", path],
                            in: directory)
        guard untracked.code == 0 else { return nil }
        return diff(for: Status.Entry(code: "??", path: path, originalPath: nil),
                    in: directory, wholeFile: wholeFile)
    }

    /// Every line of the file as context, for a diff tab that shows the whole
    /// file rather than the changes and a few lines round each. Far more lines
    /// than the 8 MB a diff is held to can hold.
    private static let wholeFileContext = "--unified=1000000"

    /// `wholeFile`: the whole file, as `DiffHighlighter.wholeFileBody` makes
    /// it, for a diff tab. Without it, the changes and the lines round them.
    static func diff(for entry: Status.Entry, in directory: URL,
                     wholeFile: Bool = false) -> String {
        let text = diffText(for: entry, in: directory, wholeFile: wholeFile)
        return wholeFile ? DiffHighlighter.wholeFileBody(of: text) : text
    }

    private static func diffText(for entry: Status.Entry, in directory: URL,
                                 wholeFile: Bool) -> String {
        if entry.isUntracked {
            let url = directory.appendingPathComponent(entry.path)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                  let fileSize = values.fileSize, fileSize <= maxDiffBytes,
                  let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  !data.prefix(8192).contains(0),
                  String(data: data, encoding: .utf8) != nil else {
                return "diff --git a/\(entry.path) b/\(entry.path)\n" +
                       "new file (binary, unreadable, or larger than 8 MB)\n"
            }
            let newlineCount = data.reduce(into: 0) { count, byte in
                if byte == 0x0A { count += 1 }
            }
            let lineCount = newlineCount + (!data.isEmpty && data.last != 0x0A ? 1 : 0)
            var output = Data(
                ("diff --git a/\(entry.path) b/\(entry.path)\n" +
                 "new file\n--- /dev/null\n+++ b/\(entry.path)\n" +
                 "@@ -0,0 +1,\(lineCount) @@\n").utf8)
            output.reserveCapacity(min(maxDiffBytes, output.count + data.count + lineCount))
            var truncated = false

            func appendAddedLine(_ bytes: Data.SubSequence) -> Bool {
                let required = 1 + bytes.count + 1
                guard output.count + required <= maxDiffBytes else {
                    truncated = true
                    return false
                }
                output.append(0x2B) // +
                output.append(contentsOf: bytes)
                output.append(0x0A)
                return true
            }

            var start = data.startIndex
            for index in data.indices where data[index] == 0x0A {
                guard appendAddedLine(data[start..<index]) else { break }
                start = data.index(after: index)
            }
            if !truncated, start < data.endIndex {
                _ = appendAddedLine(data[start..<data.endIndex])
            }
            if truncated {
                output.append(contentsOf: "\n[Diff truncated at 8 MB to limit memory use.]\n".utf8)
            }
            return String(decoding: output, as: UTF8.self)
        }

        // Staged changes live in the index; unstaged in the worktree. Show
        // whichever this entry actually has (staged takes precedence).
        let context = wholeFile ? [wholeFileContext] : []
        var args = ["--no-pager", "diff", "--no-color"] + context
        if entry.isStaged && entry.worktreeStatus == " " { args.append("--cached") }
        args += ["--", entry.path]
        let result = runDiff(args, in: directory)
        let text = result.out
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // e.g. a staged-only change when we asked the worktree, or no change.
            let cached = runDiff(
                ["--no-pager", "diff", "--no-color", "--cached"] + context + ["--", entry.path],
                in: directory)
            return cached.out.isEmpty ? "No changes to show for \(entry.path)\n" : cached.out
        }
        return text
    }

    /// The two versions an SVG diff is about: HEAD's picture and the working
    /// tree's. Nil for anything that is not an SVG, so the ordinary diff tab is
    /// unaffected.
    ///
    /// Either side may be missing on its own — a file being added has no before
    /// and one being deleted has no after — and a diff with neither is not
    /// worth two empty panes.
    static func svgDiffSides(for path: String, in directory: URL) -> SVGDiffSides? {
        guard isVectorPath(path) else { return nil }
        // The working tree is what the "+" side of the diff describes. It is
        // read under the same ceiling as HEAD's side: the two used to differ,
        // HEAD's going through the bounded blob read and this one reading the
        // file whole, however large, before drawing it.
        return pictureSides(before: blob(inCommit: "HEAD", path: path, in: directory),
                            after: workingTreeFile(directory.appendingPathComponent(path)))
    }

    /// The same two versions for a file as one commit left it: the parent's
    /// picture and the commit's own.
    ///
    /// A commit that adds the file has no parent version, and the root commit
    /// has no parent at all — both come back with no `before`, which is what
    /// tells the pane to show one picture rather than two.
    static func svgDiffSides(inCommit commit: String, path: String,
                             in directory: URL) -> SVGDiffSides? {
        guard isVectorPath(path) else { return nil }
        return pictureSides(before: blob(inCommit: commit + "^", path: path, in: directory),
                            after: blob(inCommit: commit, path: path, in: directory))
    }

    /// Two versions of a picture, or nil when there is nothing honest to draw.
    ///
    /// A side too large to read is not the same as a side that is absent, and
    /// treating it as one presented an edited file as added or deleted — one
    /// picture where there should have been two. When either side is too
    /// large there are no pictures at all; the text diff below them says what
    /// it left out.
    private static func pictureSides(before: BlobResult, after: BlobResult) -> SVGDiffSides? {
        func data(_ result: BlobResult) -> Data?? {
            switch result {
            case .data(let data): return .some(data)
            case .unavailable: return .some(nil)
            case .tooLarge: return nil
            }
        }
        guard let before = data(before), let after = data(after),
              before != nil || after != nil else { return nil }
        return SVGDiffSides(before: before, after: after)
    }

    /// A working-tree file, read with the ceiling a blob is read with. Only a
    /// regular file is read: this is on the way to drawing it.
    private static func workingTreeFile(_ url: URL) -> BlobResult {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize else {
            return .unavailable("not a regular file")
        }
        guard size <= maxBlobBytes else { return .tooLarge(size) }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return .unavailable("unreadable")
        }
        return .data(data)
    }

    private static func isVectorPath(_ path: String) -> Bool {
        Document.vectorImageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// One file touched by a commit.    /// One file touched by a commit.
    struct CommitFile {
        let status: String      // A, M, D, R…
        let path: String
    }

    /// Files changed by a commit, for expanding a History row.
    static func files(inCommit hash: String, in directory: URL) -> [CommitFile] {
        // --format= suppresses the commit header so only the name-status list
        // remains; -m --first-parent makes merge commits list files too.
        let result = run(["--no-pager", "show", "--name-status", "-z", "--format=",
                          "-m", "--first-parent", hash, "--", "."], in: directory)
        guard result.code == 0 else { return [] }
        let prefix = repositoryPrefix(for: directory)
        let fields = result.out.split(separator: "\0", omittingEmptySubsequences: true)
        var seen = Set<String>()
        var out: [CommitFile] = []
        var index = 0
        while index < fields.count {
            let rawStatus = String(fields[index])
            index += 1
            guard index < fields.count else { break }
            let status = String(rawStatus.prefix(1))
            var repositoryPath = String(fields[index])
            index += 1
            // Rename/copy records contain old path followed by new path.
            if (status == "R" || status == "C"), index < fields.count {
                repositoryPath = String(fields[index])
                index += 1
            }
            guard let path = projectRelativePath(repositoryPath, prefix: prefix) else { continue }
            guard !seen.contains(path) else { continue }
            seen.insert(path)
            out.append(CommitFile(status: status, path: path))
        }
        return out
    }

    /// Diff a single file as it changed in one commit — the whole file, for a
    /// diff tab, with `wholeFile`.
    static func diff(inCommit hash: String, path: String, in directory: URL,
                     wholeFile: Bool = false) -> String {
        let result = runDiff(
            ["--no-pager", "show", "--no-color", "-m", "--first-parent"]
                + (wholeFile ? [wholeFileContext] : [])
                + ["--format=", hash, "--", path],
            in: directory)
        let text = result.out
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "No changes recorded for \(path) in \(hash).\n"
        }
        return wholeFile ? DiffHighlighter.wholeFileBody(of: text) : text
    }

    /// Changed paths split by kind, for colouring the file tree the way git
    /// itself distinguishes them: new files read differently from edited ones.
    /// Split an existing snapshot rather than running `git status` again — the
    /// window needs both this and the snapshot itself on every refresh.
    /// What Git ignores under the project, relative to it. A directory whose
    /// contents are all ignored is one entry — `node_modules`, not everything
    /// in it — and Git does not walk into it to say so.
    static func ignoredPaths(in directory: URL) -> Set<String> {
        let result = run(["ls-files", "-z", "--others", "--ignored", "--exclude-standard",
                          "--directory", "--", "."], in: directory)
        guard result.code == 0 else { return [] }
        return Set(result.out.split(separator: "\0").map { entry in
            entry.hasSuffix("/") ? String(entry.dropLast()) : String(entry)
        })
    }

    static func trackedAndUntracked(in s: Status) -> (modified: Set<String>,
                                                      untracked: Set<String>) {
        var modified: Set<String> = []
        var untracked: Set<String> = []
        for entry in s.entries {
            if entry.isUntracked { untracked.insert(entry.path) }
            else { modified.insert(entry.path) }
        }
        return (modified, untracked)
    }

    /// Repository-root prefix of the opened project, with no trailing slash.
    /// Shared with `status`, so translating a path costs no subprocess after
    /// the first one.
    private static func repositoryPrefix(for directory: URL) -> String {
        repositoryInfo(for: directory)?.prefix ?? ""
    }

    private static func projectRelativePath(_ path: String, prefix: String) -> String? {
        guard !prefix.isEmpty else { return path }
        let marker = prefix + "/"
        guard path.hasPrefix(marker) else { return nil }
        return String(path.dropFirst(marker.count))
    }

    private static func repositoryRelativePath(_ path: String, in directory: URL) -> String {
        let prefix = repositoryPrefix(for: directory)
        return prefix.isEmpty ? path : prefix + "/" + path
    }
}
