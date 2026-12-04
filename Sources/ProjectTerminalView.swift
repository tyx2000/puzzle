import AppKit
import Darwin
import SwiftTerm

/// One shell session for an open project. The view can be detached and mounted
/// again without resetting the shell, its working directory, or its scrollback.
final class ProjectTerminalView: LocalProcessTerminalView {
    let directory: URL
    var onExit: ((ProjectTerminalView) -> Void)?
    let terminalScroller = PuzzleScroller()
    private var scrollerStyleObserver: NSObjectProtocol?

    init(directory: URL) {
        self.directory = directory
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 220))
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel("Terminal in \(directory.lastPathComponent)")
        // Cap SwiftTerm's Kitty graphics cache (defaults to 320 MB per terminal).
        getTerminal().options.kittyImageCacheLimitBytes = 4 * 1024 * 1024
        installThemedScroller()
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stopShell()
        if let scrollerStyleObserver {
            NotificationCenter.default.removeObserver(scrollerStyleObserver)
        }
    }

    /// Terminate the interactive login shell cleanly so the PTY master FD and
    /// SwiftTerm's DispatchIO reader are released instead of hanging on SIGTERM.
    func stopShell() {
        guard process.running else { return }
        let pid = process.shellPid
        terminate()
        guard pid > 0 else { return }
        // Interactive login shells (zsh/bash) ignore SIGTERM; SIGHUP to the
        // session's process group exits cleanly and unblocks DispatchIO.
        _ = Darwin.kill(-pid, SIGHUP)
        _ = Darwin.kill(pid, SIGHUP)
        Self.reapShell(pid: pid)
    }

    private static let reaperQueue = DispatchQueue(label: "app.puzzle.terminal-reaper", qos: .utility)

    /// Wait for `pid` to exit and reap it so closing a terminal never leaves a
    /// zombie shell, escalating to SIGKILL only if `waitpid(WNOHANG) == 0`
    /// proves `pid` is still our live, unreaped child (preventing recycled-PID kills).
    private static func reapShell(pid: pid_t) {
        reaperQueue.async {
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) != 0 { return }

            let source = DispatchSource.makeProcessSource(
                identifier: pid, eventMask: .exit, queue: reaperQueue)
            var finished = false
            var escalation: DispatchWorkItem?
            var finalReap: DispatchWorkItem?

            func complete() {
                guard !finished else { return }
                finished = true
                escalation?.cancel()
                escalation = nil
                finalReap?.cancel()
                finalReap = nil
                source.cancel()
            }

            source.setEventHandler {
                var st: Int32 = 0
                if waitpid(pid, &st, WNOHANG) != 0 { complete() }
            }

            let killWork = DispatchWorkItem {
                guard !finished else { return }
                var st: Int32 = 0
                let res = waitpid(pid, &st, WNOHANG)
                if res != 0 {
                    complete()
                    return
                }
                _ = Darwin.kill(-pid, SIGKILL)
                _ = Darwin.kill(pid, SIGKILL)
                let sweep = DispatchWorkItem {
                    var st2: Int32 = 0
                    _ = waitpid(pid, &st2, WNOHANG)
                    complete()
                }
                finalReap = sweep
                reaperQueue.asyncAfter(deadline: .now() + 0.5, execute: sweep)
            }
            escalation = killWork
            source.resume()
            reaperQueue.asyncAfter(deadline: .now() + 1.5, execute: killWork)
        }
    }

    private func installThemedScroller() {
        hideBuiltInScrollers()
        terminalScroller.controlSize = .large
        terminalScroller.scrollerStyle = NSScroller.preferredScrollerStyle
        terminalScroller.isEnabled = false
        terminalScroller.isHidden = true
        terminalScroller.target = self
        terminalScroller.action = #selector(terminalScrollerMoved(_:))
        addSubview(terminalScroller)
        scrollerStyleObserver = NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.terminalScroller.scrollerStyle = NSScroller.preferredScrollerStyle
            self.needsLayout = true
            self.syncTerminalScroller()
        }
    }

    private func hideBuiltInScrollers() {
        for subview in subviews where subview is NSScroller && subview !== terminalScroller {
            subview.isHidden = true
        }
    }

    private func layoutTerminalScroller() {
        hideBuiltInScrollers()
        let width = PuzzleScroller.scrollerWidth(for: .large, scrollerStyle: terminalScroller.scrollerStyle)
        terminalScroller.frame = NSRect(x: bounds.maxX - width, y: 0, width: width, height: bounds.height)
    }

    private func syncTerminalScroller(reveal: Bool = false) {
        hideBuiltInScrollers()
        let scrollable = canScroll
        terminalScroller.isHidden = !scrollable
        terminalScroller.isEnabled = scrollable
        terminalScroller.doubleValue = scrollPosition
        terminalScroller.knobProportion = scrollThumbsize
        if reveal, scrollable {
            terminalScroller.notifyScrolled()
        }
    }

    @objc private func terminalScrollerMoved(_ sender: NSScroller) {
        switch sender.hitPart {
        case .decrementPage:
            pageUp()
        case .incrementPage:
            pageDown()
        case .decrementLine:
            scrollUp(lines: 1)
        case .incrementLine:
            scrollDown(lines: 1)
        case .knob, .knobSlot:
            scroll(toPosition: sender.doubleValue)
        default:
            break
        }
        syncTerminalScroller(reveal: true)
    }

    override func layout() {
        super.layout()
        layoutTerminalScroller()
        syncTerminalScroller()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutTerminalScroller()
        syncTerminalScroller()
    }

    override func scrolled(source: TerminalView, position: Double) {
        super.scrolled(source: source, position: position)
        syncTerminalScroller(reveal: true)
    }

    override func scrolled(source terminal: Terminal, yDisp: Int) {
        super.scrolled(source: terminal, yDisp: yDisp)
        syncTerminalScroller()
    }

    override func bufferActivated(source: Terminal) {
        super.bufferActivated(source: source)
        syncTerminalScroller()
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        syncTerminalScroller()
    }

    func startShell() {
        var environment = ProcessInfo.processInfo.environment
        let shell = environment["SHELL"].flatMap { path in
            path.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: path) ? path : nil
        } ?? "/bin/zsh"
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        environment["SHELL"] = shell
        // Pass the project path and shell as arguments. The login shell starts
        // only after cd succeeds, even if the project was moved after opening.
        let command = #"cd "$1" && exec "$2" -l"#
        startProcess(executable: "/bin/sh", args: ["-c", command, "Puzzle Terminal", directory.path, shell],
                     environment: environment.map { "\($0.key)=\($0.value)" })
        if !process.running { feed(text: "Could not start \(shell) in \(directory.path).\r\n") }
    }

    func refreshAppearance() {
        let editorFont = Theme.editorFont()
        font = editorFont.isFixedPitch ? editorFont
            : .monospacedSystemFont(ofSize: editorFont.pointSize, weight: .regular)
        nativeForegroundColor = Theme.foreground
        nativeBackgroundColor = Theme.editorBackground
        caretColor = Theme.cursor
        selectedTextBackgroundColor = Theme.selection
        installColors(Self.ansiPalette(for: Theme.palette))
        terminalScroller.refreshAppearance()
    }

    /// Derive a 16-colour ANSI palette from the active theme so prompt colours
    /// (yellow, cyan, green, bright variants) remain legible on light and dark
    /// themes alike rather than inheriting SwiftTerm's dark-background defaults.
    static func ansiPalette(for palette: ThemePalette) -> [SwiftTerm.Color] {
        let bg = RGB(palette.editorBackground)
        let fg = RGB(palette.foreground)
        let dim = RGB(palette.dimText)
        let comment = RGB(palette.comment)
        let targetContrast: Double = 4.5

        func readable(_ hex: UInt32, minContrast: Double = targetContrast) -> RGB {
            RGB(hex).ensuringContrast(minContrast, against: bg, toward: fg)
        }

        let red = readable(palette.red)
        let green = readable(palette.green)
        let yellow = readable(palette.yellow)
        let blue = readable(palette.blue)
        let magenta = readable(palette.purple)
        let cyan = readable(palette.cyan)

        if palette.isDark {
            let black = RGB(palette.panelBackground)
            let white = fg
            let brightBlack = readable(palette.dimText, minContrast: 3.0)
            let brightWhite = fg.blended(toward: RGB(0xffffff), amount: 0.25)
            func bright(_ c: RGB) -> RGB {
                c.blended(toward: RGB(0xffffff), amount: 0.18)
                    .ensuringContrast(targetContrast, against: bg, toward: brightWhite)
            }
            return [
                black, red, green, yellow, blue, magenta, cyan, white,
                brightBlack, bright(red), bright(green), bright(yellow),
                bright(blue), bright(magenta), bright(cyan), brightWhite,
            ].map(\.swiftTermColor)
        } else {
            let black = fg
            let white = dim.ensuringContrast(targetContrast, against: bg, toward: fg)
            let brightBlack = comment.ensuringContrast(3.5, against: bg, toward: fg)
            let brightWhite = fg
            func bright(_ c: RGB) -> RGB {
                c.blended(toward: fg, amount: 0.14)
                    .ensuringContrast(targetContrast, against: bg, toward: fg)
            }
            return [
                black, red, green, yellow, blue, magenta, cyan, white,
                brightBlack, bright(red), bright(green), bright(yellow),
                bright(blue), bright(magenta), bright(cyan), brightWhite,
            ].map(\.swiftTermColor)
        }
    }

    private struct RGB {
        let r: Double
        let g: Double
        let b: Double

        init(_ hex: UInt32) {
            r = Double((hex >> 16) & 0xff) / 255.0
            g = Double((hex >> 8) & 0xff) / 255.0
            b = Double(hex & 0xff) / 255.0
        }

        init(r: Double, g: Double, b: Double) {
            self.r = min(max(r, 0), 1)
            self.g = min(max(g, 0), 1)
            self.b = min(max(b, 0), 1)
        }

        var luminance: Double {
            func linear(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        func contrast(against other: RGB) -> Double {
            let l1 = max(luminance, other.luminance)
            let l2 = min(luminance, other.luminance)
            return (l1 + 0.05) / (l2 + 0.05)
        }

        func blended(toward target: RGB, amount: Double) -> RGB {
            RGB(r: r + (target.r - r) * amount,
                g: g + (target.g - g) * amount,
                b: b + (target.b - b) * amount)
        }

        func ensuringContrast(_ minimum: Double, against background: RGB, toward ink: RGB) -> RGB {
            if contrast(against: background) >= minimum { return self }
            var lo = 0.0
            var hi = 1.0
            for _ in 0..<12 {
                let mid = (lo + hi) * 0.5
                if blended(toward: ink, amount: mid).contrast(against: background) >= minimum {
                    hi = mid
                } else {
                    lo = mid
                }
            }
            return blended(toward: ink, amount: hi)
        }

        var swiftTermColor: SwiftTerm.Color {
            SwiftTerm.Color(
                red: UInt16((r * 65535.0).rounded()),
                green: UInt16((g * 65535.0).rounded()),
                blue: UInt16((b * 65535.0).rounded())
            )
        }
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onExit?(self)
        }
    }
}
