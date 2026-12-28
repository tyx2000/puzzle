import AppKit

/// What a sidebar row draws in its icon slot: a Material Icon Theme icon, which
/// brings its own colours, or the tinted SF Symbol Puzzle falls back to when the
/// icon resources are unavailable.
enum SidebarIcon {
    case material(String)
    case symbol(NSImage?, NSColor)

    /// The icon for a file, by name — `package.json` and `Dockerfile` are their
    /// own icons, not just "json" and "text".
    static func file(_ url: URL) -> SidebarIcon {
        if let name = FileIcons.fileIconName(for: url.lastPathComponent) {
            return .material(name)
        }
        return .symbol(Theme.symbol(FileTreeViewController.iconName(for: url.pathExtension)),
                       Theme.dimText)
    }

    /// The icon for a folder, which also depends on whether it is open.
    static func folder(_ url: URL, expanded: Bool) -> SidebarIcon {
        if let name = FileIcons.folderIconName(for: url.lastPathComponent, expanded: expanded) {
            return .material(name)
        }
        return .symbol(Theme.symbol(expanded ? "folder.fill" : "folder"),
                       expanded ? Theme.blue : Theme.folderClosed)
    }
}

/// Lightweight drawing shared by the high-density sidebar rows. The table and
/// outline views remain native AppKit controls; only static icon/text content is
/// painted directly instead of allocating several child views and constraints
/// for every visible row.
enum SidebarCellDrawing {
    struct FontLayoutMetrics {
        let baselineOffset: CGFloat
        let lineHeight: CGFloat
    }

    private static var fontMetricsCache: [String: FontLayoutMetrics] = [:]
    private static let fontMetricsLock = NSLock()

    /// `NSString.draw` and `NSAttributedString.draw` place a single line's
    /// baseline at `boundingRect(..., options: [.truncatesLastVisibleLine]).maxY`
    /// below the line box's top, not at `font.ascender` — fonts whose
    /// `hhea`/`WinAscent` exceeds `ascender` (such as custom Iosevka builds or
    /// CJK faces) otherwise land several points low.
    static func layoutMetrics(for rawFont: NSFont) -> FontLayoutMetrics {
        let font = Theme.validatedFont(rawFont)
        guard Theme.isNonNullFont(font), font.pointSize > 0 else {
            return FontLayoutMetrics(baselineOffset: 10, lineHeight: 15)
        }
        let key = "\(font.fontName)|\(font.pointSize)|\(font.ascender)|\(font.descender)"
        fontMetricsLock.lock()
        if let cached = fontMetricsCache[key] {
            fontMetricsLock.unlock()
            return cached
        }
        fontMetricsLock.unlock()
        let probe = NSAttributedString(string: "Mg", attributes: [.font: font])
        let bounds = probe.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude,
                         height: CGFloat.greatestFiniteMagnitude),
            options: [.truncatesLastVisibleLine])
        let metrics = FontLayoutMetrics(
            baselineOffset: bounds.maxY,
            lineHeight: max(bounds.height, font.ascender - font.descender + font.leading))
        fontMetricsLock.lock()
        if fontMetricsCache.count >= 128 { fontMetricsCache.removeAll(keepingCapacity: true) }
        fontMetricsCache[key] = metrics
        fontMetricsLock.unlock()
        return metrics
    }

    /// Measure a single line at `width` with the exact `NSStringDrawing`
    /// engine `attributedText` paints with — automatically including visible
    /// inline badge attachments while excluding trailing attachments that
    /// `.byTruncatingTail` drops at narrow widths.
    static func laidOutMetrics(
        for attributed: NSAttributedString,
        width: CGFloat = .greatestFiniteMagnitude
    ) -> FontLayoutMetrics {
        let fallbackFont = (attributed.length > 0
            ? attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            : nil) ?? Theme.uiFont(12)
        let nominal = layoutMetrics(for: fallbackFont)
        guard attributed.length > 0, width > 0 else { return nominal }
        let bounds = attributed.boundingRect(
            with: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.truncatesLastVisibleLine])
        guard bounds.height > 0 else { return nominal }
        return FontLayoutMetrics(
            baselineOffset: bounds.maxY,
            lineHeight: max(bounds.height, nominal.lineHeight))
    }

    /// Y origin for `NSAttributedString.draw(at:)` in a flipped view so the
    /// line's baseline lands on `baseline`.
    static func lineOriginY(for attributed: NSAttributedString, baseline: CGFloat) -> CGFloat {
        let metrics = laidOutMetrics(for: attributed)
        return ((baseline - metrics.baselineOffset) * 2).rounded() / 2
    }

    private static var paragraphStyles: [Int: NSParagraphStyle] = [:]
    private static let paragraphStyleLock = NSLock()
    private static let badgeImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    private static func paragraphStyle(lineBreak: NSLineBreakMode,
                                       alignment: NSTextAlignment) -> NSParagraphStyle {
        let key = (Int(lineBreak.rawValue) << 8) ^ alignment.rawValue
        return paragraphStyleLock.withLock {
            if let hit = paragraphStyles[key] { return hit }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = lineBreak
            style.alignment = alignment
            let frozen = style.copy() as! NSParagraphStyle
            paragraphStyles[key] = frozen
            return frozen
        }
    }

    static func invalidateCaches() {
        fontMetricsLock.lock()
        fontMetricsCache.removeAll()
        fontMetricsLock.unlock()
        badgeImageCache.removeAllObjects()
    }

    static func baselineOffset(for font: NSFont) -> CGFloat {
        layoutMetrics(for: font).baselineOffset
    }

    static func lineHeight(for font: NSFont) -> CGFloat {
        layoutMetrics(for: font).lineHeight
    }

    /// Baseline that centers `font`'s ascender-to-descender box in `rect` —
    /// the same rule `FoldingLayoutManager` uses for code rows. Use the same
    /// value for adjacent labels with different font sizes so their glyphs sit
    /// on one line instead of each label being centered independently.
    static func centeredBaseline(for rawFont: NSFont, in rect: NSRect) -> CGFloat {
        let font = Theme.validatedFont(rawFont)
        // These helpers assume a flipped view, which every drawn view in Puzzle
        // is; an unflipped host lands its text somewhere else entirely.
        //
        // Rounded to a half point: a whole device pixel on a 2x display.
        return ((rect.midY + (font.ascender + font.descender) / 2) * 2).rounded() / 2
    }

    static func text(_ string: String, font rawFont: NSFont, color: NSColor,
                     baseline: CGFloat, in rect: NSRect,
                     lineBreak: NSLineBreakMode = .byTruncatingTail,
                     alignment: NSTextAlignment = .left) {
        guard rect.width > 0, rect.height > 0, !string.isEmpty else { return }
        let font = Theme.validatedFont(rawFont)
        guard Theme.isNonNullFont(font) else { return }
        let paragraph = paragraphStyle(lineBreak: lineBreak, alignment: alignment)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        let isASCII = string.utf8.allSatisfy { $0 < 0x80 }
        let metrics = isASCII
            ? layoutMetrics(for: font)
            : laidOutMetrics(for: NSAttributedString(string: string, attributes: attributes),
                             width: rect.width)
        let y = ((baseline - metrics.baselineOffset) * 2).rounded() / 2
        let lineRect = NSRect(x: rect.minX,
                              y: y,
                              width: rect.width,
                              height: ceil(metrics.lineHeight) + 6)
        (string as NSString).draw(
            with: lineRect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attributes)
    }

    static func text(_ string: String, font: NSFont, color: NSColor,
                     in rect: NSRect,
                     lineBreak: NSLineBreakMode = .byTruncatingTail,
                     alignment: NSTextAlignment = .left) {
        text(string, font: font, color: color,
             baseline: centeredBaseline(for: font, in: rect), in: rect,
             lineBreak: lineBreak, alignment: alignment)
    }

    static func attributedText(_ string: NSAttributedString, in rect: NSRect) {
        guard let lineRect = textLineRect(string, in: rect) else { return }
        string.draw(with: lineRect,
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    context: nil)
    }

    /// Where `attributedText` puts the line, aligned so its primary font's
    /// baseline lands on `centeredBaseline(for:in:)` even when fallback fonts
    /// or inline badge attachments alter the laid-out fragment's baseline.
    static func textLineRect(_ string: NSAttributedString, in rect: NSRect) -> NSRect? {
        guard rect.width > 0, rect.height > 0, string.length > 0 else { return nil }
        let font = (string.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            ?? Theme.uiFont(12)
        let laidOut = laidOutMetrics(for: string, width: rect.width)
        let baseline = centeredBaseline(for: font, in: rect)
        let y = ((baseline - laidOut.baselineOffset) * 2).rounded() / 2
        let height = max(1, ceil(laidOut.lineHeight))
        return NSRect(x: rect.minX,
                      y: y,
                      width: rect.width,
                      height: height + 2)
    }

    /// Draw a row's icon. Material icons carry their own colours, so they are
    /// blitted untouched; SF Symbols are templates and take a tint.
    /// A count badge: a filled circle with its digits centred, sitting on the
    /// same line as the label it follows.
    ///
    /// The circle is placed by its centre and the digits are rendered through an
    /// offscreen image, so the badge lands identically in flipped views (the
    /// sidebar cells) and unflipped ones (the Git panel's tabs). Deriving the
    /// position from a text baseline instead had it drawn on three different
    /// lines depending on the host.
    enum Badge {
        /// Room around the digits, measured against their cap-height rather
        /// than the font's line box, which carries leading a circle does not
        /// need.
        static let horizontalPadding: CGFloat = 5
        static let verticalPadding: CGFloat = 4
        static let minimumDiameter: CGFloat = 16
        /// Gap between the label and its badge.
        static let gap: CGFloat = 6

        static func font(for labelFont: NSFont) -> NSFont {
            Theme.uiFont(max(9, labelFont.pointSize - 1.5))
        }

        /// One or two digits sit in a circle, its diameter whichever of their
        /// width or height needs more room. A longer count keeps the two-digit
        /// circle's height and stretches into a capsule: a circle round four
        /// digits stood taller than the row it sat in.
        static func size(_ value: String, labelFont: NSFont) -> NSSize {
            guard !value.isEmpty else { return .zero }
            let badgeFont = font(for: labelFont)
            func diameter(_ digits: String) -> CGFloat {
                let width = ceil((digits as NSString).size(withAttributes: [.font: badgeFont]).width)
                return max(minimumDiameter,
                           max(width + horizontalPadding * 2,
                               ceil(badgeFont.capHeight) + verticalPadding * 2))
            }
            let round = diameter(value)
            return NSSize(width: round, height: min(round, diameter("00")))
        }

        /// Centred on the label's *ink* — where its glyphs actually sit.
        ///
        /// `font.capHeight` is a nominal metric: in this UI font the drawn caps
        /// are a point taller than it claims, which left the badge visibly low
        /// against the word beside it. Measuring the label settles it.
        static func draw(_ value: String, at x: CGFloat, baseline: CGFloat,
                         labelFont: NSFont, background: NSColor, foreground: NSColor,
                         alignedWith label: String = "") {
            guard !value.isEmpty else { return }
            let size = size(value, labelFont: labelFont)
            let centreY = baseline - inkHalfHeight(of: label, font: labelFont)
            // Half points: a whole device pixel at 2x. Rounding to whole points
            // shifted the circle up to a point off the text it belongs to,
            // which is exactly what "not quite centred" looked like.
            let top = ((centreY - size.height / 2) * 2).rounded() / 2
            let rect = NSRect(x: (x * 2).rounded() / 2, y: top,
                              width: size.width, height: size.height)
            image(value, labelFont: labelFont, background: background,
                  foreground: foreground)?.draw(in: rect)
        }

        /// Half the height of the label's drawn glyphs, measured from its
        /// baseline. Falls back to the nominal cap-height when there is no
        /// context to measure in.
        private static func inkHalfHeight(of label: String, font rawFont: NSFont) -> CGFloat {
            let font = Theme.validatedFont(rawFont)
            guard Theme.isNonNullFont(font), font.pointSize > 0 else { return 4 }
            guard !label.isEmpty else { return font.capHeight / 2 }
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: label, attributes: [.font: font]))
            // Glyph path bounds, which are relative to the baseline and do not
            // depend on wherever the context's text position happens to be —
            // `CTLineGetImageBounds` does, and using it put the badge ten points
            // out. Measuring beats `font.capHeight`, a nominal figure that in
            // this UI font sits a point below where the caps are actually drawn.
            let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            guard ink.height > 0 else { return font.capHeight / 2 }
            return (ink.minY + ink.maxY) / 2
        }

        /// The badge as an image: drawn in its own flipped space, so the digits
        /// are centred by construction and the result composites the same way
        /// whatever the host view does.
        static func image(_ value: String, labelFont: NSFont,
                          background: NSColor, foreground: NSColor) -> NSImage? {
            guard !value.isEmpty else { return nil }
            let bgKey = colorKey(background)
            let fgKey = colorKey(foreground)
            let cacheKey = "\(value)|\(labelFont.fontName)|\(labelFont.pointSize)|\(bgKey)|\(fgKey)" as NSString
            if let cached = SidebarCellDrawing.badgeImageCache.object(forKey: cacheKey) {
                return cached
            }
            let size = size(value, labelFont: labelFont)
            let badgeFont = font(for: labelFont)
            let rendered = NSImage(size: size, flipped: true) { rect in
                background.setFill()
                NSBezierPath(roundedRect: rect, xRadius: rect.height / 2,
                             yRadius: rect.height / 2).fill()
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: badgeFont, .foregroundColor: foreground,
                ]
                let text = value as NSString
                // Centre the digits on their ink, not on the line box: the box
                // carries ascender and descender room the digits never use.
                let measured = text.size(withAttributes: attributes)
                let capHeight = badgeFont.capHeight
                // `draw(at:)` puts the line box's top-left at the point, so the
                // baseline sits `baselineOffset(for:)` below it. Rounded to a
                // half point, which is a whole device pixel at 2x.
                let baselineFromTop = SidebarCellDrawing.baselineOffset(for: badgeFont)
                let origin = NSPoint(
                    x: ((rect.midX - measured.width / 2) * 2).rounded() / 2,
                    y: ((rect.midY - baselineFromTop + capHeight / 2) * 2).rounded() / 2)
                text.draw(at: origin, withAttributes: attributes)
                return true
            }
            SidebarCellDrawing.badgeImageCache.setObject(rendered, forKey: cacheKey)
            return rendered
        }

        private static func colorKey(_ color: NSColor) -> String {
            guard let srgb = color.usingColorSpace(.sRGB) else { return color.description }
            let r = Int((srgb.redComponent * 255).rounded())
            let g = Int((srgb.greenComponent * 255).rounded())
            let b = Int((srgb.blueComponent * 255).rounded())
            let a = Int((srgb.alphaComponent * 255).rounded())
            return "\(r),\(g),\(b),\(a)"
        }
    }

    /// A label with its count badge as one line of text.
    ///
    /// Placing the badge by arithmetic against the label's baseline never quite
    /// landed: the drawn baseline is not the requested one (AppKit adds the
    /// font's leading), and `capHeight` is a nominal figure this UI font does
    /// not honour. As an attachment in the same line, the two share a baseline
    /// by construction and there is nothing left to get wrong.
    static func labelWithBadge(_ label: String, badge: String, font rawFont: NSFont,
                               colour: NSColor, badgeBackground: NSColor,
                               badgeForeground: NSColor,
                               alignment: NSTextAlignment = .left,
                               lineBreak: NSLineBreakMode = .byTruncatingTail)
        -> NSAttributedString {
        let font = Theme.validatedFont(rawFont)
        guard Theme.isNonNullFont(font) else { return NSAttributedString(string: label) }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = lineBreak
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: colour, .paragraphStyle: paragraph,
        ]
        let result = NSMutableAttributedString(string: label, attributes: attributes)
        guard !badge.isEmpty,
              let image = Badge.image(badge, labelFont: font,
                                      background: badgeBackground,
                                      foreground: badgeForeground) else { return result }
        let attachment = NSTextAttachment()
        attachment.image = image
        // Centred on the cap-height, measured from the baseline the line itself
        // establishes.
        let size = image.size
        attachment.bounds = NSRect(x: 0, y: (font.capHeight - size.height) / 2,
                                   width: size.width, height: size.height)
        result.append(NSAttributedString(string: " ", attributes: attributes))
        let badgeRun = NSMutableAttributedString(attachment: attachment)
        badgeRun.addAttribute(.paragraphStyle, value: paragraph,
                              range: NSRange(location: 0, length: badgeRun.length))
        result.append(badgeRun)
        return result
    }

    /// `opacity` below 1 fades the icon — an ignored file's, with its name.
    static func icon(_ icon: SidebarIcon?, in rect: NSRect, opacity: CGFloat = 1) {
        switch icon {
        case .material(let name):
            image(FileIcons.image(named: name, dark: true), tint: nil, in: rect, opacity: opacity)
        case .symbol(let symbol, let tint):
            image(symbol, tint: tint, in: rect, opacity: opacity)
        case nil:
            break
        }
    }

    static func image(_ image: NSImage?, tint: NSColor?, in rect: NSRect,
                      opacity: CGFloat = 1) {
        guard let image, rect.width > 0, rect.height > 0 else { return }
        // SF Symbols have different intrinsic aspect ratios (a chevron is much
        // narrower than a folder). Match NSImageView's proportional scaling;
        // stretching every symbol to the target square shifts its visual center.
        let natural = image.size
        let scale = min(rect.width / max(1, natural.width),
                        rect.height / max(1, natural.height))
        let size = NSSize(width: natural.width * scale, height: natural.height * scale)
        let fitted = NSRect(x: floor(rect.midX - size.width / 2),
                            y: floor(rect.midY - size.height / 2),
                            width: ceil(size.width), height: ceil(size.height))
        NSGraphicsContext.saveGraphicsState()
        // `sourceAtop` paints wherever the *destination* is opaque, so tinting
        // straight onto the cell filled the whole box with the colour and left
        // a block where the glyph should be. Tinting inside an image of its
        // own starts from transparency, where the glyph is the only opaque
        // thing there is.
        let painted = tint.map { tinted(image, $0, size: fitted.size) } ?? image
        // The fraction is the image's own alpha: `draw` sets it on the
        // context, so a fade applied to the context beforehand is lost.
        painted.draw(in: fitted, from: .zero, operation: .sourceOver,
                     fraction: opacity, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A symbol in a colour, made once and kept: every visible tree row draws
    /// its chevron on every redraw, and building the tinted copy afresh each
    /// time rasterised the symbol twice per row per frame.
    private static func tinted(_ image: NSImage, _ tint: NSColor, size: NSSize) -> NSImage {
        let colour = tint.usingColorSpace(.sRGB) ?? tint
        let key = "\(ObjectIdentifier(image).hashValue)|\(colour.redComponent)|"
            + "\(colour.greenComponent)|\(colour.blueComponent)|\(colour.alphaComponent)|"
            + "\(size.width)x\(size.height)" as NSString
        // The key names the source by identity, which a later image can reuse
        // once the first is gone; the entry keeps a weak hold on its source and
        // is only trusted while that is still the image being drawn.
        if let cached = tintedImages.object(forKey: key), cached.source === image {
            return cached.image
        }
        let made = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: true, hints: nil)
            tint.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        tintedImages.setObject(TintedImage(source: image, image: made), forKey: key)
        return made
    }

    private final class TintedImage {
        weak var source: NSImage?
        let image: NSImage
        init(source: NSImage, image: NSImage) {
            self.source = source
            self.image = image
        }
    }

    private static let tintedImages: NSCache<NSString, TintedImage> = {
        let cache = NSCache<NSString, TintedImage>()
        cache.countLimit = 256
        return cache
    }()

    /// Draw a primary name at its natural width and let the dim secondary path
    /// consume (and truncate inside) whatever horizontal space remains.
    static func primaryAndSecondary(primary: String, primaryFont rawPrimaryFont: NSFont,
                                    primaryColor: NSColor,
                                    secondary: String, secondaryFont rawSecondaryFont: NSFont,
                                    secondaryColor: NSColor,
                                    in rect: NSRect, gap: CGFloat = 6,
                                    primaryLineBreak: NSLineBreakMode = .byTruncatingTail) {
        guard rect.width > 0 else { return }
        let primaryFont = Theme.validatedFont(rawPrimaryFont)
        let secondaryFont = Theme.validatedFont(rawSecondaryFont)
        guard Theme.isNonNullFont(primaryFont), Theme.isNonNullFont(secondaryFont) else { return }
        let baseline = centeredBaseline(for: primaryFont, in: rect)
        if secondary.isEmpty {
            text(primary, font: primaryFont, color: primaryColor,
                 baseline: baseline, in: rect, lineBreak: primaryLineBreak)
            return
        }

        let naturalPrimary = ceil((primary as NSString).size(
            withAttributes: [.font: primaryFont]).width)
        let primaryWidth = min(naturalPrimary, max(0, rect.width - gap))
        text(primary, font: primaryFont, color: primaryColor, baseline: baseline,
             in: NSRect(x: rect.minX, y: rect.minY,
                        width: primaryWidth, height: rect.height),
             lineBreak: primaryLineBreak)
        let secondaryX = rect.minX + primaryWidth + gap
        text(secondary, font: secondaryFont, color: secondaryColor, baseline: baseline,
             in: NSRect(x: secondaryX, y: rect.minY,
                        width: max(0, rect.maxX - secondaryX), height: rect.height),
             lineBreak: .byTruncatingHead)
    }

    /// A row that reads left to right and ends with its metadata: the leading
    /// text is what the row is about, `trailing` and `trailingPinned` are who
    /// and when. All three sit on the leading font's baseline, so a smaller
    /// metadata font still shares the line.
    ///
    /// Space is given out from the right: `trailingPinned` (the timestamp) keeps
    /// its natural width, `trailing` (the name) takes what is left of the
    /// metadata's share and truncates, and the leading text gets the rest. The
    /// order matters — letting the pair truncate as one string ate the name
    /// whole and left a dangling ellipsis in front of the date.
    /// Where `leadingAndTrailing` put each of its three texts; `.zero` for one
    /// it had nothing to draw for.
    struct LeadingAndTrailingRects {
        var leading = NSRect.zero
        var trailing = NSRect.zero
        var pinned = NSRect.zero
    }

    @discardableResult
    static func leadingAndTrailing(leading: String, leadingFont rawLeadingFont: NSFont, leadingColor: NSColor,
                                   trailing: String, trailingFont rawTrailingFont: NSFont,
                                   trailingColor: NSColor,
                                   trailingPinned: String = "",
                                   in rect: NSRect, gap: CGFloat = 8,
                                   trailingShare: CGFloat = 0.6,
                                   leadingLineBreak: NSLineBreakMode = .byTruncatingTail,
                                   drawPinnedBackground: ((NSRect) -> Void)? = nil)
        -> LeadingAndTrailingRects {
        var drawn = LeadingAndTrailingRects()
        guard rect.width > 0, rect.height > 0 else { return drawn }
        let leadingFont = Theme.validatedFont(rawLeadingFont)
        let trailingFont = Theme.validatedFont(rawTrailingFont)
        guard Theme.isNonNullFont(leadingFont), Theme.isNonNullFont(trailingFont) else { return drawn }
        let baseline = centeredBaseline(for: leadingFont, in: rect)
        func width(_ string: String) -> CGFloat {
            // A point of slack: the measured advance rounds a hair under what
            // is actually drawn, which clipped the last digit of a timestamp.
            ceil((string as NSString).size(withAttributes: [.font: trailingFont]).width) + 2
        }
        let budget = floor(rect.width * trailingShare)
        var metadataX = rect.maxX

        if !trailingPinned.isEmpty {
            let pinnedWidth = min(width(trailingPinned), budget)
            let pinned = NSRect(x: rect.maxX - pinnedWidth, y: rect.minY,
                                width: pinnedWidth, height: rect.height)
            drawPinnedBackground?(pinned)
            text(trailingPinned, font: trailingFont, color: trailingColor, baseline: baseline,
                 in: pinned, lineBreak: .byClipping, alignment: .right)
            drawn.pinned = pinned
            metadataX = pinned.minX
        }
        if !trailing.isEmpty {
            // The gap belongs between the name and the timestamp, not inside
            // the name's own box — right-aligned text would have pushed it to
            // the wrong side and run the two together.
            let separation = trailingPinned.isEmpty ? 0 : gap
            let remaining = max(0, budget - (rect.maxX - metadataX) - separation)
            let nameWidth = min(width(trailing), remaining)
            let name = NSRect(x: metadataX - separation - nameWidth, y: rect.minY,
                              width: nameWidth, height: rect.height)
            text(trailing, font: trailingFont, color: trailingColor, baseline: baseline,
                 in: name, lineBreak: .byTruncatingTail, alignment: .right)
            drawn.trailing = name
            metadataX = name.minX
        }
        let leadingWidth = max(0, metadataX - gap - rect.minX)
        drawn.leading = NSRect(x: rect.minX, y: rect.minY,
                               width: leadingWidth, height: rect.height)
        text(leading, font: leadingFont, color: leadingColor, baseline: baseline,
             in: drawn.leading, lineBreak: leadingLineBreak)
        return drawn
    }
}

/// Base class that keeps the custom-drawn rows useful to VoiceOver and updates
/// their dynamic colors immediately when the effective appearance changes.
class DrawnSidebarCell: NSTableCellView {
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    func exposeToAccessibility(_ label: String) {
        setAccessibilityLabel(label)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
