import AppKit

/// The colours the app paints, from the palette settings.json's "theme" names
/// — Paper Light unless it names another (see `ThemePalette`). Nothing follows the
/// system appearance. Font and exact row heights also come from settings.json.
///
/// A token is one NSColor for the life of the process, whose value is the
/// palette's: a view may keep the colour it was built with, and when another
/// theme is saved it paints in that one the next time it draws, without being
/// told what it holds. Resolving a token returns a colour made when the
/// palette was chosen, so a draw call never allocates one.
enum Theme {
    /// Shared by code-line bands and sidebar selection backgrounds.
    static let rowHighlightCornerRadius: CGFloat = 4
    static func rowHighlightRadius(in rect: NSRect) -> CGFloat {
        min(rowHighlightCornerRadius, max(0, min(rect.width, rect.height) / 2))
    }
    static func rowHighlightPath(in rect: NSRect) -> NSBezierPath {
        let radius = rowHighlightRadius(in: rect)
        return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
    static var rowHighlightTint: NSColor {
        cursor.withAlphaComponent(palette.isDark ? 0.13 : 0.09)
    }
    static func rowHighlightPath(in rects: [NSRect]) -> NSBezierPath {
        let path = NSBezierPath()
        path.windingRule = .nonZero
        for rect in rects where !rect.isEmpty && !rect.isNull {
            path.append(rowHighlightPath(in: rect))
        }
        return path
    }
    /// Paint the union once so an active row and a passing hover band never
    /// darken each other, including over alternating list-row backgrounds.
    static func drawRowHighlights(in rects: [NSRect], alpha: CGFloat = 1) {
        guard !rects.isEmpty, alpha > 0.005 else { return }
        let path = rowHighlightPath(in: rects)
        if alpha >= 0.995 {
            editorBackground.setFill()
            path.fill()
            rowHighlightTint.setFill()
            path.fill()
        } else {
            editorBackground.withAlphaComponent(editorBackground.alphaComponent * alpha).setFill()
            path.fill()
            rowHighlightTint.withAlphaComponent(rowHighlightTint.alphaComponent * alpha).setFill()
            path.fill()
        }
    }
    /// The palette being painted: the one settings.json named at launch, or
    /// the one `apply(_:)` switched to since.
    private(set) static var palette = Settings.shared.resolvedTheme

    /// One token's colour in the palette being painted.
    private final class Swatch {
        let resolve: (ThemePalette) -> NSColor
        var colour: NSColor
        init(resolve: @escaping (ThemePalette) -> NSColor, palette: ThemePalette) {
            self.resolve = resolve
            colour = resolve(palette)
        }
    }
    /// Every token made so far. Tokens are made on first use, which can be
    /// off the main thread — a highlighter compiling its colour table.
    private static var swatches: [Swatch] = []
    private static let swatchLock = NSLock()

    private static func token(_ path: KeyPath<ThemePalette, UInt32>) -> NSColor {
        token { hex($0[keyPath: path]) }
    }

    private static func token(_ resolve: @escaping (ThemePalette) -> NSColor) -> NSColor {
        let swatch = swatchLock.withLock {
            let swatch = Swatch(resolve: resolve, palette: palette)
            swatches.append(swatch)
            return swatch
        }
        return NSColor(name: nil) { _ in swatchLock.withLock { swatch.colour } }
    }

    /// Paint `newPalette` from now on: every token takes its colour, AppKit's
    /// chrome its side. What has already drawn has to draw again — see
    /// `repaintAllWindows()`. False when it is the palette already painted.
    @discardableResult
    static func apply(_ newPalette: ThemePalette) -> Bool {
        let changed = swatchLock.withLock {
            guard newPalette.id != palette.id else { return false }
            palette = newPalette
            for swatch in swatches { swatch.colour = swatch.resolve(newPalette) }
            return true
        }
        guard changed else { return false }
        applyAppearance()
        invalidateCaches()
        return true
    }

    /// Switch to the theme settings.json names, if it is not the one painted,
    /// and draw every window again in it. True when it switched.
    @discardableResult
    static func followSettings() -> Bool {
        guard apply(Settings.shared.resolvedTheme) else { return false }
        repaintAllWindows()
        return true
    }

    /// Ask every view in every window to draw again. A view keeps its token,
    /// not a resolved colour, so drawing again is all a new palette needs —
    /// layer-backed views included, which take the colour in `updateLayer()`.
    static func repaintAllWindows() {
        for window in NSApp.windows {
            if let root = window.contentView?.superview ?? window.contentView {
                repaint(root)
            }
            window.invalidateShadow()
        }
    }

    private static func repaint(_ view: NSView) {
        view.needsDisplay = true
        view.subviews.forEach(repaint)
    }

    static func hex(_ v: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255.0,
                green: CGFloat((v >> 8) & 0xff) / 255.0,
                blue: CGFloat(v & 0xff) / 255.0, alpha: alpha)
    }

    /// AppKit's own chrome — menus, text selection, scrollers, sheets — takes
    /// the palette's side, dark or light, whatever the system is set to.
    static func applyAppearance() {
        NSApp?.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
    }

    // Surfaces
    static let editorBackground = token(\.editorBackground)
    static let panelBackground = token(\.panelBackground)
    static let barBackground = token(\.barBackground)
    /// Scrollbars. AppKit's dark knob is a fixed light grey, which near-black
    /// surfaces turn into the brightest thing on screen.
    static let scrollerKnob = token(\.scrollerKnob)
    static let scrollerSlot = token(\.scrollerSlot)
    static let border = token(\.border)
    /// The line between regions: `border`, most of the way back into the panel.
    static let divider = token(\.divider)
    static let selection = token(\.selection)
    static let lineHighlight = token(\.lineHighlight)
    // The code area matches the panel, so the active tab cannot also match the
    // editor without vanishing into the tab strip: it keeps the surface one step
    // lighter, which is the only thing marking which tab is open.
    static let activeTab = token(\.activeTab)
    /// Behind whatever is selected in a strip of controls: the panel tab, the
    /// title band's switch for the open panel, the open file's tab. One token
    /// so the three read as the same state, and far enough from the bar behind them to be seen —
    /// `activeTab` sits a couple of percent off its background, which was
    /// barely a shadow.
    /// Kept in the same family as `activeRow`, the tone the file tree already
    /// selects with, rather than a brighter one of its own.
    static let selectedControl = token(\.selectedControl)
    static let selectedControlText = token(\.selectedControlText)
    static let inactiveTab = token(\.inactiveTab)
    static let hover = token(\.hover)
    /// Every other row of a list read across — branches, commits — so the eye
    /// keeps its line over a wide row. A step off the panel, well short of
    /// `hover`, so a stripe is never mistaken for the row under the pointer.
    static let stripedRow = token(\.stripedRow)
    /// active file in the tree
    static let activeRow = token(\.activeRow)
    /// A match, wherever it is found, is underlined — never boxed and never
    /// washed. An outline steals a couple of points on every side of the text
    /// and a background competes with both the syntax colours over it and the
    /// selection under it; a rule below the baseline touches neither.
    static let matchUnderline = red
    static let matchUnderlineWidth: CGFloat = 2
    /// The match the ↑↓ buttons are on: the same rule in the accent yellow.
    static let currentMatchUnderline = yellow
    /// How far under the text baseline the first rule sits.
    static let matchUnderlineOffset: CGFloat = 2

    // Text
    static let foreground = token(\.foreground)
    static let dimText = token(\.dimText)
    static let gutter = token(\.gutter)
    static let gutterActive = token(\.gutterActive)
    static let cursor = token(\.cursor)
    /// collapsed folder icon
    static let folderClosed = token(\.folderClosed)

    // Search / find input
    static let inputBackground = token(\.inputBackground)
    static let inputBorder = token(\.inputBorder)
    static let inputBorderFocused = token(\.inputBorderFocused)
    static let toggleActiveBackground = token(\.toggleActiveBackground)
    // Git diff marks and the quieter backgrounds that sit under code.
    static let diffAddedText = token(\.diffAddedText)
    static let diffRemovedText = token(\.diffRemovedText)
    /// A panel laid over the code — the gutter's diff — a step lighter than
    /// the code, so it reads as on top of it rather than part of it.
    static let raisedSurface = token(\.raisedSurface)
    /// That panel's edge: light enough to show against the code either side.
    static let raisedEdge = token(\.raisedEdge)
    static let diffAddedBackground = token(\.diffAddedBackground)
    static let diffRemovedBackground = token(\.diffRemovedBackground)
    /// The words that changed inside a changed line: the line's colour, a
    /// third of the way from its band to its text.
    static let diffAddedWordBackground = token(\.diffAddedWordBackground)
    static let diffRemovedWordBackground = token(\.diffRemovedWordBackground)

    // Accent hues. These name a *hue*: the panels use them for git status,
    // links and markers.
    static let red = token(\.red)
    static let green = token(\.green)
    static let yellow = token(\.yellow)
    static let orange = token(\.orange)
    static let blue = token(\.blue)
    static let purple = token(\.purple)
    /// Shared with Gift's graph: colours identify ancestry tracks, not status.
    static let gitGraphColors: [NSColor] = [blue, purple, green, yellow, red, orange]
    static let cyan = token(\.cyan)
    static let comment = token(\.comment)
    static let punct = token(\.punct)

    /// The line between a matched pair runs from the first to the second, and
    /// each end's tint is the line's colour where it is.
    static let matchLineStart = token(\.matchLineStart)
    static let matchLineEnd = token(\.matchLineEnd)
    static let indentGuide = token { palette in
        let ink = palette.indentGuideInk
        return hex(ink.rgb, alpha: ink.alpha)
    }
    static let activeIndentGuide = token { palette in
        hex(palette.dimText, alpha: palette.isDark ? 0.55 : 0.45)
    }
    static let foldRangeBadgeFill = token { palette in
        hex(palette.editorBackground).blended(
            withFraction: palette.isDark ? 0.16 : 0.10,
            of: hex(palette.cursor)
        ) ?? (palette.isDark ? hex(0x2B3849) : hex(0xE7EEF6))
    }
    static let foldRangeBadgeInk = token { palette in
        hex(palette.dimText).blended(
            withFraction: 0.35,
            of: hex(palette.foreground)
        ) ?? (palette.isDark ? hex(0xB8CDE3) : hex(0x354C67))
    }

    // Syntax roles
    static let syntaxType = token(\.syntax.type)
    static let syntaxFunction = token(\.syntax.function)
    static let syntaxKeyword = token(\.syntax.keyword)
    static let syntaxConstant = token(\.syntax.constant)
    static let syntaxString = token(\.syntax.string)
    static let syntaxProperty = token(\.syntax.property)

    // Font + exact row metrics come from settings.json.

    /// Objective-C factory methods imported as non-optional `NSFont` (such as
    /// `NSFont.monospacedSystemFont(ofSize:weight:)` or `NSFontManager.convert`)
    /// can transiently return `nil` under fontd/CoreText cache resets. Detect a
    /// null ObjC reference before it reaches CoreText `TAttributes::ApplyFont`.
    static func isNonNullFont(_ font: NSFont) -> Bool {
        unsafeBitCast(font, to: UnsafeRawPointer?.self) != nil
    }

    static func validatedFont(_ font: NSFont, fallbackSize: CGFloat = 12) -> NSFont {
        if isNonNullFont(font), font.pointSize > 0 { return font }
        let size = max(8, fallbackSize)
        let sys = NSFont.systemFont(ofSize: size)
        if isNonNullFont(sys), sys.pointSize > 0 { return sys }
        if let fixed = NSFont.userFixedPitchFont(ofSize: size), isNonNullFont(fixed), fixed.pointSize > 0 {
            return fixed
        }
        if let menlo = NSFont(name: "Menlo", size: size) { return menlo }
        if let helv = NSFont(name: "Helvetica", size: size) { return helv }
        return sys
    }

    static func monospacedSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = "\(size)|\(weight.rawValue)"
        let (cached, generation): (NSFont?, UInt64) = cacheLock.withLock {
            (cachedMonospacedFonts[key], cacheGeneration)
        }
        if let cached { return cached }
        let raw = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        if isNonNullFont(raw), raw.pointSize > 0 {
            cacheLock.withLock {
                if cacheGeneration == generation { cachedMonospacedFonts[key] = raw }
            }
            return raw
        }
        return validatedFont(raw, fallbackSize: size)
    }

    static func monospacedDigitSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = "\(size)|\(weight.rawValue)"
        let (cached, generation): (NSFont?, UInt64) = cacheLock.withLock {
            (cachedMonospacedDigitFonts[key], cacheGeneration)
        }
        if let cached { return cached }
        let raw = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        if isNonNullFont(raw), raw.pointSize > 0 {
            cacheLock.withLock {
                if cacheGeneration == generation { cachedMonospacedDigitFonts[key] = raw }
            }
            return raw
        }
        return validatedFont(raw, fallbackSize: size)
    }

    static func editorFont() -> NSFont {
        let (cached, generation): (NSFont?, UInt64) = cacheLock.withLock {
            (cachedFont, cacheGeneration)
        }
        if let cached { return cached }
        let f = validatedFont(Settings.shared.editorFont(), fallbackSize: Settings.shared.fontSize)
        if isNonNullFont(f), f.pointSize > 0 {
            cacheLock.withLock {
                if cacheGeneration == generation { cachedFont = f }
            }
        }
        return f
    }

    /// UI font for the left panel / tabs / panels. `size` is a 12pt-baseline
    /// hint; `ui_font_size` in settings.json scales the whole hierarchy.
    static func uiFont(_ size: CGFloat = 12) -> NSFont {
        let (cached, generation): (NSFont?, UInt64) = cacheLock.withLock {
            (cachedUIFonts[size], cacheGeneration)
        }
        if let cached { return cached }
        let f = validatedFont(Settings.shared.uiFont(baseline: size), fallbackSize: size)
        if isNonNullFont(f), f.pointSize > 0 {
            cacheLock.withLock {
                if cacheGeneration == generation { cachedUIFonts[size] = f }
            }
        }
        return f
    }

    /// Exact file-tree row height in points.
    static func treeRowHeight() -> CGFloat {
        Settings.shared.treeLineHeight
    }

    /// Natural vs. target line height. The layout-manager delegate fixes every
    /// fragment to this target and centers its baseline inside the line box.
    static func lineMetrics() -> (natural: CGFloat, target: CGFloat) {
        let (cached, generation): (CGFloat?, UInt64) = cacheLock.withLock {
            (cachedNaturalLineHeight, cacheGeneration)
        }
        if let cached { return (cached, Settings.shared.codeLineHeight) }
        let font = editorFont()
        guard isNonNullFont(font), font.pointSize > 0 else {
            return (max(12, Settings.shared.fontSize * 1.25), Settings.shared.codeLineHeight)
        }
        let computed = NSLayoutManager().defaultLineHeight(for: font)
        cacheLock.withLock {
            if cacheGeneration == generation { cachedNaturalLineHeight = computed }
        }
        return (computed, Settings.shared.codeLineHeight)
    }

    /// Width of one character (the editor font is monospaced).
    static func characterWidth() -> CGFloat {
        let (cached, generation): (CGFloat?, UInt64) = cacheLock.withLock {
            (cachedCharWidth, cacheGeneration)
        }
        if let cached { return cached }
        let font = editorFont()
        guard isNonNullFont(font), font.pointSize > 0 else {
            return max(6, Settings.shared.fontSize * 0.6)
        }
        let w = ("0" as NSString).size(withAttributes: [.font: font]).width
        cacheLock.withLock {
            if cacheGeneration == generation { cachedCharWidth = w }
        }
        return w
    }

    /// Width of one space character in the current editor font.
    static func spaceWidth() -> CGFloat {
        let (cached, generation): (CGFloat?, UInt64) = cacheLock.withLock {
            (cachedSpaceWidth, cacheGeneration)
        }
        if let cached { return cached }
        let font = editorFont()
        guard isNonNullFont(font), font.pointSize > 0 else {
            return max(6, Settings.shared.fontSize * 0.6)
        }
        let w = (" " as NSString).size(withAttributes: [.font: font]).width
        cacheLock.withLock {
            if cacheGeneration == generation { cachedSpaceWidth = w }
        }
        return w
    }

    // Font, paragraph style and the editor attribute dictionary are immutable
    // for a given settings generation, and are asked for constantly (every
    // document open, every re-highlight, every gutter draw). Building them each
    // time meant a font lookup plus a text measurement per call, and a fresh
    // NSParagraphStyle object retained by every attribute run in every buffer.
    // Cache them and invalidate when settings change.
    private static let cacheLock = NSLock()
    private static var cacheGeneration: UInt64 = 0
    private static var cachedFont: NSFont?
    private static var cachedUIFonts: [CGFloat: NSFont] = [:]
    private static var cachedMonospacedFonts: [String: NSFont] = [:]
    private static var cachedMonospacedDigitFonts: [String: NSFont] = [:]
    private static var cachedParagraph: NSParagraphStyle?
    private static var cachedCharWidth: CGFloat?
    private static var cachedSpaceWidth: CGFloat?
    private static var cachedNaturalLineHeight: CGFloat?
    private static var cachedAttributes: [NSColor: [NSAttributedString.Key: Any]] = [:]
    private static var cachedSymbols: [String: NSImage] = [:]

    /// Called from Settings.reload() so cached metrics don't go stale.
    static func invalidateCaches() {
        cacheLock.withLock {
            cacheGeneration &+= 1
            cachedFont = nil
            cachedUIFonts.removeAll()
            cachedMonospacedFonts.removeAll()
            cachedMonospacedDigitFonts.removeAll()
            cachedParagraph = nil
            cachedCharWidth = nil
            cachedSpaceWidth = nil
            cachedNaturalLineHeight = nil
            cachedAttributes.removeAll()
            // Symbols are appearance-independent templates, but clearing here also
            // bounds the cache if future settings add configurable symbol sizes.
            cachedSymbols.removeAll()
        }
        SidebarCellDrawing.invalidateCaches()
    }

    static func paragraphStyle() -> NSParagraphStyle {
        let (hit, generation): (NSParagraphStyle?, UInt64) = cacheLock.withLock {
            (cachedParagraph, cacheGeneration)
        }
        if let hit { return hit }
        let target = lineMetrics().target
        let charW = characterWidth()
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = target
        p.maximumLineHeight = target
        p.defaultTabInterval = charW * CGFloat(Settings.shared.tabSize)
        p.tabStops = []
        let frozen = p.copy() as! NSParagraphStyle
        cacheLock.withLock {
            if cacheGeneration == generation { cachedParagraph = frozen }
        }
        return frozen
    }

    // MARK: - Rendered Markdown

    /// Prose in a rendered Markdown document is set in the system's text face,
    /// a step above the editor's size. A monospaced face gives every letter the
    /// same width — right for code, where columns mean something, and slow to
    /// read as sentences. Chinese falls back to the system's own CJK face.
    static func markdownFont() -> NSFont {
        NSFont.systemFont(ofSize: markdownFontSize())
    }

    static func markdownFontSize() -> CGFloat {
        (editorFont().pointSize * 1.15).rounded()
    }

    /// One line of prose: 1.6 times the type, the leading text wants and code
    /// does not.
    static func markdownLineHeight() -> CGFloat {
        (markdownFontSize() * 1.6).rounded()
    }

    /// A blank source line is the gap between two blocks, not a line of text:
    /// three quarters of the type, where a whole row left every paragraph
    /// floating a full line away from the next.
    static func markdownBlankLineHeight() -> CGFloat {
        (markdownFontSize() * 0.75).rounded()
    }

    /// The column prose is set in, which follows the pane: as wide as the pane
    /// leaves between margins of 3 em, up to 50 em — about 50 Chinese
    /// characters a line, 90 or so Latin ones, and room for a line of code —
    /// and down to 30, the margins giving way before the column does. A fixed
    /// 40 em left a wide pane mostly empty and squeezed the code blocks.
    static func markdownColumn() -> MarkdownColumn {
        let size = markdownFontSize()
        return MarkdownColumn(minimum: (size * 30).rounded(), maximum: (size * 50).rounded(),
                              margin: (size * 3).rounded())
    }

    /// Heading sizes, as multiples of the prose size, H1 to H6. Far enough
    /// apart that each level reads as its own; H5 and H6 are told apart by
    /// weight and colour instead.
    static let markdownHeadingScales: [CGFloat] = [1.75, 1.4, 1.2, 1.05, 1.0, 0.9]

    static func markdownHeadingSize(level: Int) -> CGFloat {
        let index = max(1, min(6, level)) - 1
        return (markdownFontSize() * markdownHeadingScales[index]).rounded()
    }

    /// Space above a heading, beyond the blank line before it, so a heading
    /// sits nearer the text it heads than the text it ends.
    static func markdownHeadingSpaceBefore(level: Int) -> CGFloat {
        let ems: [CGFloat] = [1.0, 0.9, 0.6, 0.5, 0.4, 0.4]
        return (markdownFontSize() * ems[max(1, min(6, level)) - 1]).rounded()
    }

    /// How far a list item's text sits in from its container, one step per
    /// level; the marker hangs in that space, to the left of the text.
    static func markdownListIndent() -> CGFloat {
        (markdownFontSize() * 1.6).rounded()
    }

    /// How far a quote's text sits in from its bar.
    static func markdownQuoteIndent() -> CGFloat {
        (markdownFontSize() * 1.0).rounded()
    }

    /// Room inside a code block's box, around the code: across, and the
    /// height its fence lines are given above and below.
    static let markdownCodePaddingX: CGFloat = 12
    static let markdownCodePaddingY: CGFloat = 8

    /// Space between the top of the pane and a rendered document's first line.
    static let markdownTopInset: CGFloat = 24

    /// Attributes shared by the editor text and the gutter numbers, so both sit
    /// on the same baseline.
    static func textAttributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        let (hit, generation): ([NSAttributedString.Key: Any]?, UInt64) = cacheLock.withLock {
            (cachedAttributes[color], cacheGeneration)
        }
        if let hit { return hit }
        let font = editorFont()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle(),
        ]
        if isNonNullFont(font), font.pointSize > 0 {
            cacheLock.withLock {
                if cacheGeneration == generation { cachedAttributes[color] = attrs }
            }
        }
        return attrs
    }

    /// SF Symbols are immutable template images. Creating them repeatedly in
    /// table-cell configuration builds CoreSVG representations and internal
    /// SwiftUI state, so share one image for every distinct configuration.
    static func symbol(_ name: String, accessibilityDescription: String? = nil,
                       pointSize: CGFloat? = nil,
                       weight: NSFont.Weight = .regular) -> NSImage? {
        let key = "\(name)|\(pointSize ?? 0)|\(weight.rawValue)|\(accessibilityDescription ?? "")"
        let (image, generation): (NSImage?, UInt64) = cacheLock.withLock {
            (cachedSymbols[key], cacheGeneration)
        }
        if let image { return image }
        guard var image = NSImage(systemSymbolName: name,
                                  accessibilityDescription: accessibilityDescription) else {
            return nil
        }
        if let pointSize {
            image = image.withSymbolConfiguration(
                .init(pointSize: pointSize, weight: weight)) ?? image
        }
        cacheLock.withLock {
            if cacheGeneration == generation { cachedSymbols[key] = image }
        }
        return image
    }
}

/// A flat background view: one colour, and optionally a 1pt edge.
///
/// A plain fill is the layer's background colour, not a drawing. Drawn, it
/// cost a bitmap the size of the view — a whole window, for the views that are
/// their window's ground — to hold one colour the layer shows for nothing.
/// A view with an edge, or a subclass that draws something of its own, still
/// draws; `draw(_:)` also stays the way the view is rendered off screen.
class FlatView: NSView {
    var fillColor: NSColor = .clear { didSet { needsDisplay = true } }
    var bottomBorder = false
    var topBorder = false
    var rightBorder = false

    override var wantsUpdateLayer: Bool {
        !(bottomBorder || topBorder || rightBorder) && !Self.drawsItself(type(of: self))
    }

    override func updateLayer() {
        layer?.backgroundColor = fillColor.cgColor
    }

    /// Whether a subclass draws over the fill. The runtime is asked rather
    /// than each subclass trusted to say so, so a new one that overrides
    /// `draw(_:)` cannot lose its drawing to the layer colour.
    private static func drawsItself(_ type: FlatView.Type) -> Bool {
        let selector = #selector(NSView.draw(_:))
        return class_getMethodImplementation(type, selector)
            != class_getMethodImplementation(FlatView.self, selector)
    }

    override func draw(_ dirtyRect: NSRect) {
        fillColor.setFill()
        bounds.fill()
        Theme.divider.setFill()
        if bottomBorder { NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() }
        if topBorder { NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() }
        if rightBorder { NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A list row with a flat ground and one shared selection/hover surface behind
/// its contents. Native layers avoid a bitmap for each visible row.
class FlatRowView: NSTableRowView {
    /// The colour beneath the rounded selection and hover backgrounds.
    var ground: NSColor { Theme.panelBackground }
    var isHoverHighlighted: Bool { false }
    var showsPersistentSelection: Bool { false }

    /// The row selected by the open file or the last activated commit.
    var showsFrame = false {
        didSet { if showsFrame != oldValue { needsDisplay = true } }
    }
    /// The moving background owns the destination until it lands.
    var holdsFrameBack = false {
        didSet { if holdsFrameBack != oldValue { needsDisplay = true } }
    }
    static let frameInset = NSSize.zero
    static func frameRect(in bounds: NSRect) -> NSRect { bounds }
    private var selectionBackground: CALayer?
    private var selectionTint: CALayer?
    private var selectionShapeMask: CAShapeLayer?
    var isFrameShownForTesting: Bool { selectionBackground.map { !$0.isHidden } ?? false }
    var frameLineLayerForTesting: CALayer? { selectionBackground }
    var selectionBackgroundLayerForTesting: CALayer? { selectionBackground }
    var selectionBackgroundRectForTesting: NSRect? {
        selectionBackground.flatMap { $0.isHidden ? nil : $0.frame }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        RowFrameFlight.register(self)
    }

    private var selectedBackgroundShape: NSRect? {
        if RowFrameFlight.controlsBackground(in: self) {
            return RowFrameFlight.backgroundShape(in: self)
        }
        return (showsFrame && !holdsFrameBack) || showsPersistentSelection ? bounds : nil
    }

    private var backgroundShapesAndAlpha: (shapes: [NSRect], alpha: CGFloat) {
        var shapes = [NSRect]()
        let hasSelected: Bool
        if let selected = selectedBackgroundShape {
            shapes.append(selected)
            hasSelected = true
        } else {
            hasSelected = false
        }
        var hoverAlpha: CGFloat = 1
        let hovered: NSRect?
        if RowHoverFollower.controlsBackground(in: self) {
            if let paint = RowHoverFollower.backgroundPaint(in: self) {
                hovered = paint.rect
                hoverAlpha = paint.alpha
            } else {
                hovered = nil
            }
        } else {
            hovered = isHoverHighlighted ? bounds : nil
        }
        if let hovered, !shapes.contains(hovered) { shapes.append(hovered) }
        return (shapes, hasSelected ? 1 : hoverAlpha)
    }

    override var isSelected: Bool {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }

    override var wantsUpdateLayer: Bool { true }

    /// AppKit paints this colour itself, in a layer of its own over ours, for
    /// a few frames under rows it has just put back — every row of a folder
    /// reloaded after a save. The list sets it to its own background, which
    /// blinked the active file's row out while it stood there.
    override var backgroundColor: NSColor {
        get { ground }
        set { }
    }

    override func updateLayer() {
        RowFrameFlight.register(self)
        layer?.backgroundColor = ground.cgColor
        updateSelectionBackground()
    }

    override func layout() {
        super.layout()
        updateSelectionBackground()
    }

    /// The colour sits behind the row's cell and icons. Each row renders the
    /// piece of the shared moving band that crosses it, so no overlay has to
    /// tint the text to travel between lists.
    private func updateSelectionBackground() {
        let (shapes, alpha) = backgroundShapesAndAlpha
        let rect = shapes.map { $0.intersection(bounds) }
            .filter { !$0.isEmpty && !$0.isNull }
            .reduce(nil as NSRect?) { combined, piece in
                combined.map { $0.union(piece) } ?? piece
            }
        guard rect != nil || selectionBackground != nil, let layer else { return }
        if selectionBackground == nil {
            let background = CALayer(), tint = CALayer()
            for part in [background, tint] {
                part.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(),
                                "hidden": NSNull(), "backgroundColor": NSNull(),
                                "cornerRadius": NSNull(), "mask": NSNull(), "opacity": NSNull()]
            }
            background.zPosition = -1
            background.masksToBounds = true
            background.addSublayer(tint)
            layer.insertSublayer(background, at: 0)
            selectionBackground = background
            selectionTint = tint
        }
        selectionBackground?.isHidden = rect == nil || alpha <= 0.005
        selectionBackground?.opacity = Float(alpha)
        if let rect {
            selectionBackground?.frame = rect
            selectionBackground?.backgroundColor = Theme.editorBackground.cgColor
            selectionTint?.frame = NSRect(origin: .zero, size: rect.size)
            selectionTint?.backgroundColor = Theme.rowHighlightTint.cgColor
            if shapes.count == 1, rect == shapes[0] {
                selectionBackground?.cornerRadius = Theme.rowHighlightRadius(in: shapes[0])
                selectionBackground?.mask = nil
            } else {
                // Round the complete moving band, then clip it at this row.
                // Rounding each intersected piece separately leaves seams
                // when one band passes across two neighbouring rows.
                let mask = selectionShapeMask ?? {
                    let made = CAShapeLayer()
                    made.actions = ["path": NSNull(), "frame": NSNull(), "bounds": NSNull(),
                                    "position": NSNull()]
                    selectionShapeMask = made
                    return made
                }()
                mask.frame = NSRect(origin: .zero, size: rect.size)
                let path = CGMutablePath()
                for shape in shapes {
                    let radius = Theme.rowHighlightRadius(in: shape)
                    path.addRoundedRect(in: shape.offsetBy(dx: -rect.minX, dy: -rect.minY),
                                        cornerWidth: radius, cornerHeight: radius)
                }
                mask.fillRule = .nonZero
                mask.path = path
                selectionBackground?.cornerRadius = 0
                selectionBackground?.mask = mask
            }
        }
    }

    /// Off-screen snapshots use the same ground and tint as the layers.
    override func drawBackground(in dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: dirtyRect).addClip()
        ground.setFill()
        bounds.fill()
        NSBezierPath(rect: bounds).addClip()
        let (shapes, alpha) = backgroundShapesAndAlpha
        Theme.drawRowHighlights(in: shapes, alpha: alpha)
    }

    /// Selection is already part of the shared background surface.
    override func drawSelection(in dirtyRect: NSRect) {}
}

extension NSView {
    /// Settle replaced content in instead of swapping it in one frame.
    ///
    /// For a list that has just been rebuilt wholesale — a different project's
    /// files, a different tab of the Git panel — where `reloadData` otherwise
    /// reads as a blink. Only ever for a change the reader asked for: content
    /// that arrives on its own, from a Git refresh or the file-system watcher,
    /// is left alone, because an animation there pulls the eye to something
    /// nobody touched.
    ///
    /// A view with no window is not animated at all, so an offscreen rebuild
    /// does not leave itself half-faded waiting for a run loop that never comes.
    func settleIn(from startAlpha: CGFloat = 0.55, duration: TimeInterval = 0.1) {
        guard window != nil else {
            alphaValue = 1
            return
        }
        // Layer-backed first. Fading a view that is not leaves AppKit redrawing
        // it and everything behind it every frame, and anything that does not
        // repaint in time stays on screen — the trail of old rows left under a
        // list that had just been replaced.
        wantsLayer = true
        alphaValue = startAlpha
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }
}

extension NSTextField {
    /// A frame for a label in a bar of buttons: sized to its line and placed so
    /// its glyph baseline sits at the bar's optical vertical centre (handling
    /// both flipped and unflipped host bars).
    func centeredFrame(x: CGFloat, width: CGFloat, in bar: NSView) -> NSRect {
        let resolvedFont = font ?? Theme.uiFont(11)
        let height = ceil(max(intrinsicContentSize.height,
                              SidebarCellDrawing.lineHeight(for: resolvedFont)))
        let firstBaseline = firstBaselineOffsetFromTop
        let baselineFromTop = firstBaseline > 0
            ? firstBaseline : SidebarCellDrawing.baselineOffset(for: resolvedFont)
        let y: CGFloat
        if bar.isFlipped {
            let baseline = SidebarCellDrawing.centeredBaseline(for: resolvedFont, in: bar.bounds)
            y = ((baseline - baselineFromTop) * 2).rounded() / 2
        } else {
            let targetBaseline = bar.bounds.midY - (resolvedFont.ascender + resolvedFont.descender) / 2
            y = ((targetBaseline + baselineFromTop - height) * 2).rounded() / 2
        }
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

/// A column of rendered prose, centred in a pane of any width.
struct MarkdownColumn: Equatable {
    let minimum: CGFloat
    let maximum: CGFloat
    /// Either side of the column while the pane has room for it.
    let margin: CGFloat

    /// How far in from each side the column starts in a pane `width` wide,
    /// never less than `base`, the pane's own margin.
    func inset(forWidth width: CGFloat, base: CGFloat) -> CGFloat {
        let column = min(maximum, max(width - margin * 2, min(minimum, width - base * 2)))
        return max(base, ((width - column) / 2).rounded(.down))
    }
}
