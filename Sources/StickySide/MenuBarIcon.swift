import AppKit

/// 18pt 单色模板。所有倍率直接绘制同一个字形，避免 AppKit 选择不同分辨率时换图。
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    // 菜单栏可能随壁纸变化，按钮与应用不一定同色。只在明暗切换时换模板，
    // 避免 AppKit 在 vibrant 和普通外观之间切换时反复重绘。
    @MainActor
    static func install(on button: NSStatusBarButton) -> NSKeyValueObservation {
        let black = statusImage(whiteInk: false)
        let white = statusImage(whiteInk: true)
        return button.observe(\.effectiveAppearance, options: [.initial, .new]) { button, _ in
            let dark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let image = dark ? white : black
            if button.image !== image { button.image = image }
        }
    }

    static func statusImage(whiteInk: Bool = false) -> NSImage {
        let image = NSImage(size: size)
        for scale in [CGFloat(1), 2, 3] {
            if let rep = bitmap(scale: scale, whiteInk: whiteInk) {
                rep.size = size
                image.addRepresentation(rep)
            }
        }
        let factor = UserDefaults.standard.double(forKey: "MenuBarIconDisplayScale")
        if (1...2).contains(factor) {
            image.size = NSSize(width: size.width * factor, height: size.height * factor)
        }
        image.isTemplate = true
        image.accessibilityDescription = "随手贴"
        return image
    }

    private static func bitmap(scale: CGFloat, whiteInk: Bool) -> NSBitmapImageRep? {
        let px = Int(size.width * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: px, height: px))
        ctx.translateBy(x: 0, y: CGFloat(px))
        ctx.scaleBy(x: scale, y: -scale)
        drawGlyph(in: ctx, scale: scale, whiteInk: whiteInk)
        return rep
    }

    // 设计坐标原点在左上，纸张向左微倾，右下角翻起。
    private static func drawGlyph(in ctx: CGContext, scale: CGFloat, whiteInk: Bool) {
        // 亮色纸面会让深色镂空显细。仅调整笔宽，所有中心线、角度和外轮廓保持不变。
        let correction: CGFloat = whiteInk ? 0.10 : 0
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.saveGState()
        ctx.translateBy(x: 9, y: 10)
        ctx.rotate(by: -.pi / 32)
        ctx.translateBy(x: -9, y: -10)

        let paper = CGMutablePath()
        paper.move(to: CGPoint(x: 1.6, y: 6))
        paper.addArc(tangent1End: CGPoint(x: 1.6, y: 3.65), tangent2End: CGPoint(x: 4, y: 3.65), radius: 2.25)
        paper.addArc(tangent1End: CGPoint(x: 16.4, y: 3.65), tangent2End: CGPoint(x: 16.4, y: 6), radius: 2.25)
        paper.addLine(to: CGPoint(x: 16.4, y: 12.2))
        paper.addLine(to: CGPoint(x: 12.1, y: 16.5))
        paper.addArc(tangent1End: CGPoint(x: 1.6, y: 16.5), tangent2End: CGPoint(x: 1.6, y: 14), radius: 2.25)
        paper.closeSubpath()
        ctx.addPath(paper)
        ctx.fillPath()

        ctx.setBlendMode(.destinationOut)
        ctx.setLineWidth(1 + correction)
        ctx.move(to: CGPoint(x: 12.1, y: 17))
        ctx.addArc(tangent1End: CGPoint(x: 12.1, y: 12.2), tangent2End: CGPoint(x: 17, y: 12.2), radius: 1.6)
        ctx.addLine(to: CGPoint(x: 17, y: 12.2))
        ctx.strokePath()

        // 笑脸用透明笔画，1x 稍加粗，保留眼睛与嘴角之间的空白。
        ctx.setLineWidth((scale == 1 ? 1.65 : 1.45) + correction)
        for x in [CGFloat(6.25), 10.05] {
            ctx.move(to: CGPoint(x: x, y: 8))
            ctx.addLine(to: CGPoint(x: x, y: 8.95))
        }
        ctx.strokePath()
        ctx.move(to: CGPoint(x: 4.65, y: 10.65))
        ctx.addCurve(to: CGPoint(x: 11.65, y: 10.65), control1: CGPoint(x: 5.95, y: 13.7),
                     control2: CGPoint(x: 10.35, y: 13.7))
        ctx.strokePath()
        ctx.restoreGState()

        // 左上保留两笔光芒，呼应应用图标。
        ctx.setLineWidth(1.2 - correction)
        ctx.move(to: CGPoint(x: 2.35, y: 1.9))
        ctx.addLine(to: CGPoint(x: 3.45, y: 2.9))
        ctx.move(to: CGPoint(x: 5.55, y: 1.55))
        ctx.addLine(to: CGPoint(x: 5.85, y: 2.45))
        ctx.strokePath()

        // 图钉和纸面之间留一道透明边。
        ctx.translateBy(x: 12.25, y: 2.25)
        ctx.rotate(by: .pi / 9)
        let pin = CGMutablePath()
        pin.move(to: CGPoint(x: -0.88, y: 0.5))
        pin.addLine(to: CGPoint(x: -0.88, y: 1.9))
        pin.addQuadCurve(to: CGPoint(x: -2.2, y: 3.15), control: CGPoint(x: -2.2, y: 2.25))
        pin.addQuadCurve(to: CGPoint(x: 2.2, y: 3.15), control: CGPoint(x: 0, y: 3.85))
        pin.addQuadCurve(to: CGPoint(x: 0.88, y: 1.9), control: CGPoint(x: 2.2, y: 2.25))
        pin.addLine(to: CGPoint(x: 0.88, y: 0.5))
        pin.closeSubpath()
        let head = CGRect(x: -1.95, y: -1.15, width: 3.9, height: 2.3)
        ctx.setBlendMode(.destinationOut)
        ctx.addPath(pin)
        ctx.setLineWidth(2 + 2 * correction)
        ctx.strokePath()
        ctx.strokeEllipse(in: head)
        ctx.setBlendMode(.normal)
        ctx.fillEllipse(in: head)
        ctx.addPath(pin)
        ctx.fillPath()
    }

    // MARK: - 位图自检

    struct Metrics {
        var coverage: Double
        var bbox: CGRect
        var opaqueCorners: Int
    }

    static func measure(_ rep: NSBitmapImageRep, scale: CGFloat) -> Metrics {
        let w = rep.pixelsWide, h = rep.pixelsHigh
        var ink = 0
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let a = rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
                if a > 0.5 {
                    ink += 1
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        let corners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
            .filter { (rep.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 0) > 0.1 }.count
        let box = maxX < 0
            ? .zero
            : CGRect(x: CGFloat(minX) / scale, y: CGFloat(h - 1 - maxY) / scale,
                     width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
        return Metrics(coverage: Double(ink) / Double(w * h), bbox: box, opaqueCorners: corners)
    }
}
