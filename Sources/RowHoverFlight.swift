import AppKit

/// Tracks per-rect hover opacity with smooth fade-in / fade-out transitions and zero position flight.
final class HoverFadePool {
    struct Entry {
        let rect: NSRect
        var alpha: CGFloat
        var target: CGFloat
    }

    static let fadeInDuration: TimeInterval = 0.12
    static let fadeOutDuration: TimeInterval = 0.16

    private(set) var entries: [Entry] = []
    private var timer: Timer?
    private var lastTick: CFTimeInterval?
    private let onInvalidate: ([NSRect]) -> Void
    private let canAnimate: () -> Bool

    init(canAnimate: @escaping () -> Bool, onInvalidate: @escaping ([NSRect]) -> Void) {
        self.canAnimate = canAnimate
        self.onInvalidate = onInvalidate
    }

    deinit {
        timer?.invalidate()
    }

    func setTarget(_ rect: NSRect?, animated: Bool = true) {
        let animate = animated && canAnimate()
        if !animate {
            let dirty = entries.map(\.rect) + (rect.map { [$0] } ?? [])
            timer?.invalidate()
            timer = nil
            lastTick = nil
            entries = rect.map { [Entry(rect: $0, alpha: 1, target: 1)] } ?? []
            if !dirty.isEmpty { onInvalidate(dirty) }
            return
        }

        var matched = false
        var dirty: [NSRect] = []
        for idx in entries.indices {
            if let rect, entries[idx].rect == rect {
                entries[idx].target = 1
                matched = true
                dirty.append(entries[idx].rect)
            } else if entries[idx].target != 0 {
                entries[idx].target = 0
                dirty.append(entries[idx].rect)
            }
        }
        if let rect, !matched {
            entries.append(Entry(rect: rect, alpha: 0, target: 1))
            dirty.append(rect)
        }
        if !dirty.isEmpty { onInvalidate(dirty) }
        ensureTimer()
    }

    func clear() {
        let dirty = entries.map(\.rect)
        timer?.invalidate()
        timer = nil
        lastTick = nil
        entries.removeAll()
        if !dirty.isEmpty { onInvalidate(dirty) }
    }

    func alpha(for rect: NSRect) -> CGFloat {
        entries.first { $0.rect == rect }?.alpha ?? 0
    }

    private func ensureTimer() {
        guard timer == nil, entries.contains(where: { abs($0.alpha - $0.target) > 0.005 }) else { return }
        lastTick = CACurrentMediaTime()
        let ticker = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.step()
        }
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }

    private func step() {
        let now = CACurrentMediaTime()
        let dt = max(1.0 / 120.0, min(0.05, now - (lastTick ?? now)))
        lastTick = now
        var dirty: [NSRect] = []
        var stillActive = false
        for idx in entries.indices {
            let current = entries[idx].alpha
            let target = entries[idx].target
            guard abs(current - target) > 0.005 else {
                entries[idx].alpha = target
                continue
            }
            let duration = target > current ? Self.fadeInDuration : Self.fadeOutDuration
            let stepDelta = CGFloat(dt / duration)
            if target > current {
                entries[idx].alpha = min(target, current + stepDelta)
            } else {
                entries[idx].alpha = max(target, current - stepDelta)
            }
            dirty.append(entries[idx].rect)
            if abs(entries[idx].alpha - target) > 0.005 {
                stillActive = true
            }
        }
        entries.removeAll { $0.target == 0 && $0.alpha <= 0.005 }
        if !stillActive {
            timer?.invalidate()
            timer = nil
            lastTick = nil
        }
        if !dirty.isEmpty { onInvalidate(dirty) }
    }
}

/// Manages hover background fade-in / fade-out for sidebar lists and project rows (no position flight).
final class RowHoverFollower {
    private static let followers = NSHashTable<RowHoverFollower>.weakObjects()

    private weak var host: NSView?
    private let invalidate: ((NSRect) -> Void)?
    private(set) var targetRect: NSRect?
    private weak var observedClip: NSClipView?
    private var scrollObserver: NSObjectProtocol?
    private lazy var fadePool = HoverFadePool(
        canAnimate: { [weak self] in
            guard let self, let host = self.host, host.window?.isVisible == true else { return false }
            return !(self.reduceMotionForTesting ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        },
        onInvalidate: { [weak self] rects in
            self?.refreshRects(rects)
        }
    )

    var displayedRect: NSRect? { targetRect }
    var isFlyingForTesting: Bool { false }
    var reduceMotionForTesting: Bool?

    init(host: NSView, invalidate: ((NSRect) -> Void)? = nil) {
        self.host = host
        self.invalidate = invalidate
        Self.followers.add(self)
    }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
    }

    /// Update the hovered row background with in-place fade-in / fade-out (no flight).
    func setTarget(_ rect: NSRect?, animated: Bool = true) {
        observeScrolling()
        guard rect != targetRect else { return }
        targetRect = rect
        fadePool.setTarget(rect, animated: animated)
    }

    /// A scroll, exit, or disappearing host drops stale document geometry.
    func cancel(clear: Bool = true) {
        if clear {
            targetRect = nil
            fadePool.clear()
        } else {
            fadePool.setTarget(targetRect, animated: false)
        }
    }

    func alpha(for rect: NSRect) -> CGFloat {
        fadePool.alpha(for: rect)
    }

    private func observeScrolling() {
        let clip = host?.enclosingScrollView?.contentView
        guard observedClip !== clip else { return }
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        observedClip = clip
        guard let clip else { return }
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.cancel()
            (self.host as? PointerHoverRefreshing)?.refreshHoverState()
        }
    }

    private func refreshRects(_ rects: [NSRect]) {
        guard let host, !rects.isEmpty else { return }
        let damage = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        if let invalidate {
            invalidate(damage)
        } else if let table = host as? NSTableView {
            table.enumerateAvailableRowViews { row, _ in
                guard row.convert(row.bounds, to: table).intersects(damage) else { return }
                row.needsDisplay = true
            }
        } else {
            host.setNeedsDisplay(damage)
        }
    }

    private static func follower(containing row: FlatRowView) -> RowHoverFollower? {
        let available = followers.allObjects
        var ancestor = row.superview
        while let view = ancestor {
            if view is NSTableView, let follower = available.first(where: { $0.host === view }) {
                return follower
            }
            ancestor = view.superview
        }
        return nil
    }

    static func controlsBackground(in row: FlatRowView) -> Bool {
        follower(containing: row) != nil
    }

    /// Return the row's current hover shape and fade alpha (0..1) if fading/active.
    static func backgroundPaint(in row: FlatRowView) -> (rect: NSRect, alpha: CGFloat)? {
        guard let follower = follower(containing: row), let host = follower.host else { return nil }
        let rowFrameInHost = row.convert(row.bounds, to: host)
        for entry in follower.fadePool.entries where entry.alpha > 0.005 {
            let intersection = entry.rect.intersection(rowFrameInHost)
            if !intersection.isNull && !intersection.isEmpty {
                let shape = row.convert(entry.rect, from: host)
                return (shape, entry.alpha)
            }
        }
        return nil
    }

    static func backgroundShape(in row: FlatRowView) -> NSRect? {
        backgroundPaint(in: row)?.rect
    }

    func advanceForTesting(elapsed: TimeInterval) {}
}
