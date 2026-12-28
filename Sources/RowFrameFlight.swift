import AppKit

/// One background travels between the sidebar's selected rows. Its cached
/// geometry is read by the row backgrounds, behind their cells and icons.
enum RowFrameFlight {
    static var shortest: TimeInterval { PuzzleTextView.lineFlightShortest }
    static var longest: TimeInterval { PuzzleTextView.lineFlightLongest }

    private struct Flight {
        let from: NSRect
        let to: NSRect
        let started: CFTimeInterval
        let duration: TimeInterval
    }
    private static var flight: Flight?
    private static weak var host: NSView?
    private static weak var heldRow: FlatRowView?
    private static var displayed: NSRect?
    private static var timer: Timer?
    private static let rows = NSHashTable<FlatRowView>.weakObjects()
    private static let scrollingClips = NSHashTable<NSClipView>.weakObjects()
    private static var scrollObservers: [NSObjectProtocol] = []

    static func register(_ row: FlatRowView) { rows.add(row) }

    static func duration(forDistance distance: CGFloat) -> TimeInterval {
        PuzzleTextView.lineFlightDuration(forDistance: distance)
    }

    static func controlsBackground(in row: FlatRowView) -> Bool {
        guard flight != nil, let host else { return false }
        return row.window === host.window && row.isDescendant(of: host)
    }

    /// Keep the complete shape so rounded corners belong to the band,
    /// rather than to each row-sized slice of it.
    static func backgroundShape(in row: FlatRowView) -> NSRect? {
        guard flight != nil, let host, let displayed,
              row.window === host.window, row.isDescendant(of: host) else { return nil }
        let shape = row.convert(displayed, from: host)
        let piece = shape.intersection(row.bounds)
        return piece.isNull || piece.isEmpty ? nil : shape
    }

    /// Rects are in the host's coordinates. An interrupted flight starts
    /// where it is displayed, even if it was heading in the other direction.
    static func fly(in newHost: NSView, from: NSRect?, to: NSRect?, landingOn row: FlatRowView?,
                    scrolling participating: [NSClipView]? = nil) {
        let current = host === newHost ? displayed : nil
        // A redirected background can be between lists. Keep observing the
        // lists it left as well as the one it is now heading into.
        let previousClips = host === newHost ? scrollingClips.allObjects : []
        land()
        guard let from = current ?? from, let to, from != to,
              newHost.window != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        host = newHost
        heldRow = row
        row?.holdsFrameBack = true
        displayed = from
        flight = Flight(from: from, to: to, started: CACurrentMediaTime(),
                        duration: duration(forDistance: hypot(to.midX - from.midX,
                                                              to.midY - from.midY)))
        // The sidebar knows the exact lists even when a horizontally wide
        // history row extends beyond its own viewport into another column.
        var clips = previousClips + (participating ?? participatingClips(in: newHost, from: from, to: to))
        if let clip = row?.enclosingScrollView?.contentView { clips.append(clip) }
        observeScrolling(in: clips)
        let ticker = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in advance() }
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
        advance()
    }

    /// Only lists holding one of the two ends participate. Scrolling another
    /// list in the sidebar must not stop this background's movement.
    private static func participatingClips(in host: NSView, from: NSRect, to: NSRect) -> [NSClipView] {
        var clips: [NSClipView] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if let clip = view as? NSClipView {
                let viewport = host.convert(clip.bounds, from: clip)
                if viewport.intersects(from) || viewport.intersects(to) { clips.append(clip) }
            }
            view.subviews.forEach(visit)
        }
        visit(host)
        return clips
    }

    private static func observeScrolling(in clips: [NSClipView]) {
        for clip in clips where !scrollingClips.contains(clip) {
            scrollingClips.add(clip)
            clip.postsBoundsChangedNotifications = true
            scrollObservers.append(NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { _ in
                // The ends are in host coordinates, so scrolling would leave
                // them pointing at the old screen rows. Let the selected row
                // immediately take over its own, correctly scrolled ground.
                land()
            })
        }
    }

    private static func refreshRows() {
        for row in rows.allObjects { row.needsDisplay = true }
    }

    private static func advance() {
        guard let flight, let host, host.window != nil else { land(); return }
        let progress = min(1, max(0, (CACurrentMediaTime() - flight.started) / flight.duration))
        let t = ChangeFrameOverlay.eased(CGFloat(progress))
        displayed = NSRect(x: flight.from.minX + (flight.to.minX - flight.from.minX) * t,
                           y: flight.from.minY + (flight.to.minY - flight.from.minY) * t,
                           width: flight.from.width + (flight.to.width - flight.from.width) * t,
                           height: flight.from.height + (flight.to.height - flight.from.height) * t)
        refreshRows()
        if progress >= 1 { land() }
    }

    static func land() {
        scrollObservers.forEach { NotificationCenter.default.removeObserver($0) }
        scrollObservers.removeAll()
        scrollingClips.removeAllObjects()
        timer?.invalidate()
        timer = nil
        flight = nil
        displayed = nil
        host = nil
        heldRow?.holdsFrameBack = false
        heldRow = nil
        refreshRows()
    }

    static var isFlyingForTesting: Bool { flight != nil }
}
