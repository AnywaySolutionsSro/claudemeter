import AppKit
import ClaudeMeterCore

/// Renders the menu-bar item per the selected `DisplayMode`. Colours are resolved against the
/// menu bar's appearance by the caller.
enum MenuBarLabel {
    /// Claude brand orange, from the shared `ToolPalette`.
    static let claudeOrange = NSColor(tool: .claude)

    /// Draws Claude's label from its resolved content (`content(mode:…)`), so a caller can
    /// compare what would be drawn before paying for the rasterisation.
    static func image(content: MenuBarContent, scale: TextScale) -> NSImage {
        let (font, verticalPadding) = metrics(for: scale)
        switch content {
        case .signIn:
            return pill(text: "Sign in", textColor: .labelColor, borderColor: claudeOrange,
                        font: font, verticalPadding: verticalPadding)
        case let .battery(remaining):
            return battery(left: remaining, scale: scale)
        case let .glyph(text, color):
            return glyph(text, color: color, font: font, verticalPadding: verticalPadding)
        case let .gauge(text, remaining):
            return gaugePill(text: text, remaining: remaining, font: font, verticalPadding: verticalPadding)
        case let .pill(text, textColor, remaining):
            let borderColor: NSColor = remaining < 10 ? .systemRed : claudeOrange
            return pill(text: text, textColor: textColor, borderColor: borderColor,
                        font: font, verticalPadding: verticalPadding)
        case let .fuel(remaining):
            return fuelGauge(remaining: remaining)
        }
    }

    static func color(forRemaining remaining: Double) -> NSColor {
        switch remaining {
        case ..<10: .systemRed
        case ..<25: .systemOrange
        default: .labelColor
        }
    }

    // MARK: - Drawing

    /// Design-time base size. The clamp never returns below this, so the pill is
    /// never smaller than it was before the text-size setting existed.
    private static let baseFontSize: Double = 11
    private static let basePadding: Double = 2
    static let horizontalPadding: CGFloat = 6
    private static let lineWidth: CGFloat = 1.25
    private static let cornerRadius: CGFloat = 4

    /// Font and vertical padding for a scale, clamped to the real menu-bar height.
    /// The line-height measurement is what `TextScale` cannot compute itself.
    static func metrics(for scale: TextScale) -> (font: NSFont, verticalPadding: CGFloat) {
        let clamped = scale.menuBarMetrics(
            base: baseFontSize,
            padding: basePadding,
            thickness: Double(NSStatusBar.system.thickness),
            textHeight: { size in
                let candidate = NSFont.monospacedDigitSystemFont(ofSize: CGFloat(size), weight: .regular)
                let height = ("0" as NSString).size(withAttributes: [.font: candidate]).height
                // `pill`/`gaugePill` draw with `ceil(textSize.height)`, so the clamp must
                // validate the same ceiled value or the pill could exceed the bar's thickness.
                return Double(ceil(height))
            },
        )
        return (NSFont.monospacedDigitSystemFont(ofSize: CGFloat(clamped.font), weight: .regular),
                CGFloat(clamped.padding))
    }

    private static func pill(text: String, textColor: NSColor, borderColor: NSColor,
                             font: NSFont, verticalPadding: CGFloat) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let width = ceil(textSize.width) + horizontalPadding * 2
        let height = ceil(textSize.height) + verticalPadding * 2

        return draw(width: width, height: height) {
            let inset = lineWidth / 2
            let rect = NSRect(x: inset, y: inset, width: width - lineWidth, height: height - lineWidth)
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            path.lineWidth = lineWidth
            borderColor.setStroke()
            path.stroke()

            let origin = NSPoint(x: (width - textSize.width) / 2, y: (height - textSize.height) / 2)
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }
    }

    /// Whether the item is a battery, whose width follows its figures.
    static func followsFigures(mode: DisplayMode, codexShown: Bool) -> Bool {
        codexShown || mode == .battery
    }

    /// Width of the menu-bar slot for `mode`: fixed for the other modes, and the launch
    /// width for the battery (`AppDelegate` then sizes it to the image, popover closed).
    static func slotWidth(mode: DisplayMode, codexShown: Bool, for scale: TextScale) -> CGFloat {
        if codexShown { return batterySlotWidth(dual: true, for: scale) }
        guard mode == .battery else { return recommendedSlotWidth(for: scale) }
        // Launch-time width; signed out, the slot also has to hold the "Sign in" pill.
        return max(batterySlotWidth(dual: false, for: scale), signInSlotWidth(for: scale))
    }

    private static func signInSlotWidth(for scale: TextScale) -> CGFloat {
        let (font, _) = metrics(for: scale)
        let textWidth = ("Sign in" as NSString).size(withAttributes: [.font: font]).width
        return ceil(ceil(textWidth) + horizontalPadding * 2 + 4)
    }

    /// Width of the fixed menu-bar slot, sized to the widest Classic content.
    static func recommendedSlotWidth(for scale: TextScale) -> CGFloat {
        let reference = "100% · 4h59m"
        let (font, _) = metrics(for: scale)
        let textWidth = (reference as NSString).size(withAttributes: [.font: font]).width
        return ceil(textWidth + horizontalPadding * 2 + lineWidth * 2 + 4)
    }

    /// Classic pill whose border is a receding "fuel ring": a faint full track plus a coloured
    /// arc spanning the remaining fraction (green ≥50 %, yellow ≥20 %, red below).
    private static func gaugePill(text: String, remaining: Double,
                                  font: NSFont, verticalPadding: CGFloat) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let width = ceil(textSize.width) + horizontalPadding * 2
        let height = ceil(textSize.height) + verticalPadding * 2

        let level = max(0, min(1, remaining / 100))
        let progressColor: NSColor = remaining >= 50 ? .systemGreen : (remaining >= 20 ? .systemYellow : .systemRed)

        return draw(width: width, height: height) {
            let inset = lineWidth / 2
            let rect = NSRect(x: inset, y: inset, width: width - lineWidth, height: height - lineWidth)
            let radius = min(cornerRadius, rect.width / 2, rect.height / 2)
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            path.lineCapStyle = .round

            path.lineWidth = lineWidth
            NSColor.labelColor.withAlphaComponent(0.18).setStroke()
            path.stroke()

            if level > 0.001 {
                let perimeter = roundedRectPerimeter(rect: rect, radius: radius)
                path.lineWidth = lineWidth + 0.6
                path.setLineDash([perimeter * level, perimeter + 1], count: 2, phase: 0)
                progressColor.setStroke()
                path.stroke()
            }

            let origin = NSPoint(x: (width - textSize.width) / 2, y: (height - textSize.height) / 2)
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }
    }

    private static func roundedRectPerimeter(rect: NSRect, radius: CGFloat) -> CGFloat {
        let straight = 2 * (rect.width - 2 * radius) + 2 * (rect.height - 2 * radius)
        let corners = 2 * .pi * radius
        return straight + corners
    }

    /// A car-style fuel gauge: a 120° dial with E…F, tick marks, and a needle pointing at the
    /// remaining level (echoes the speedometer app icon).
    ///
    /// Deliberately not scaled by `TextScale`: this is a fixed 40x18 vector drawing
    /// whose only text is the 6.5pt E/F labels, so redrawing it at arbitrary sizes
    /// risks regressions in a hand-tuned dial for no readability gain. The pill
    /// modes scale; this one does not.
    static func fuelGauge(remaining: Double) -> NSImage {
        let width: CGFloat = 40, height: CGFloat = 18
        let pivot = NSPoint(x: width / 2, y: 4)
        let radius: CGFloat = 12.5
        let startAngle: CGFloat = 150 // E, upper-left
        let endAngle: CGFloat = 30 // F, upper-right
        let level = CGFloat(min(100, max(0, remaining)))
        let needleColor: NSColor = remaining < 10 ? .systemRed : (remaining < 25 ? .systemOrange : .systemGreen)

        func point(angle: CGFloat, radius r: CGFloat) -> NSPoint {
            let rad = angle * .pi / 180
            return NSPoint(x: pivot.x + cos(rad) * r, y: pivot.y + sin(rad) * r)
        }

        return draw(width: width, height: height) {
            let track = NSBezierPath()
            track.appendArc(
                withCenter: pivot,
                radius: radius,
                startAngle: startAngle,
                endAngle: endAngle,
                clockwise: true,
            )
            track.lineWidth = 1.3
            NSColor.labelColor.withAlphaComponent(0.5).setStroke()
            track.stroke()

            NSColor.labelColor.withAlphaComponent(0.6).setStroke()
            for angle in [startAngle, 90, endAngle] {
                let tick = NSBezierPath()
                tick.move(to: point(angle: angle, radius: radius - 2.5))
                tick.line(to: point(angle: angle, radius: radius))
                tick.lineWidth = 1
                tick.stroke()
            }

            let needleAngle = startAngle - level / 100 * (startAngle - endAngle)
            let needle = NSBezierPath()
            needle.move(to: pivot)
            needle.line(to: point(angle: needleAngle, radius: radius - 1.5))
            needle.lineWidth = 1.6
            needle.lineCapStyle = .round
            needleColor.setStroke()
            needle.stroke()

            let hub = NSBezierPath(ovalIn: NSRect(x: pivot.x - 1.7, y: pivot.y - 1.7, width: 3.4, height: 3.4))
            NSColor.labelColor.setFill()
            hub.fill()

            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 6.5, weight: .semibold),
                .foregroundColor: NSColor.labelColor.withAlphaComponent(0.7),
            ]
            ("E" as NSString).draw(at: NSPoint(x: 1, y: 0), withAttributes: labelAttrs)
            ("F" as NSString).draw(at: NSPoint(x: width - 6.5, y: 0), withAttributes: labelAttrs)
        }
    }

    private static func glyph(_ glyph: String, color: NSColor,
                              font: NSFont, verticalPadding: CGFloat) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (glyph as NSString).size(withAttributes: attributes)
        return draw(width: ceil(size.width) + 4, height: ceil(size.height) + verticalPadding * 2) {
            (glyph as NSString).draw(at: NSPoint(x: 2, y: verticalPadding), withAttributes: attributes)
        }
    }

    /// Pixel densities every label is rasterised at. macOS displays are 1x or 2x.
    private static let backingScales: [CGFloat] = [1, 2]

    /// One bitmap per backing scale, so whichever display the menu bar is on picks the
    /// sharp one by itself. `lockFocus` drew a single bitmap at the scale of the screen
    /// that happened to be main, and `MenuBarRenderKey` skips redraws while the figures
    /// hold — so moving to a Retina display left a blurry label until a figure changed.
    /// The caller's `performAsCurrentDrawingAppearance` applies to every pass.
    static func draw(width: CGFloat, height: CGFloat, _ body: () -> Void) -> NSImage {
        let size = NSSize(width: width, height: height)
        let image = NSImage(size: size)
        for scale in backingScales {
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(ceil(width * scale)), pixelsHigh: Int(ceil(height * scale)),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0,
            ) else { continue }
            rep.size = size // points; the context scales drawing to the rep's pixels
            guard let context = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            body()
            context.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        }
        image.isTemplate = false
        return image
    }
}
