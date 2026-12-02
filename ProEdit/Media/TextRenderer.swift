import UIKit

extension UIColor {
    convenience init(argb: UInt32) {
        self.init(red: CGFloat((argb >> 16) & 0xFF) / 255,
                  green: CGFloat((argb >> 8) & 0xFF) / 255,
                  blue: CGFloat(argb & 0xFF) / 255,
                  alpha: CGFloat((argb >> 24) & 0xFF) / 255)
    }
}

/// Draws titles and stickers. The preview shows these same pictures, and export draws them into
/// the frames, so the text looks the same in both.
enum TextRenderer {
    static func isDark(_ argb: UInt32) -> Bool {
        let r = Double((argb >> 16) & 0xFF), g = Double((argb >> 8) & 0xFF), b = Double(argb & 0xFF)
        return 0.299 * r + 0.587 * g + 0.114 * b < 100
    }

    /// One item as a tight picture, for a frame of `frame` size (in pixels or points).
    /// `center` is where the picture's middle goes in the frame.
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 64
        return c
    }()

    static func image(for item: TextItem, frame: CGSize, scale: CGFloat = 1) -> UIImage? {
        // The preview asks for this on every frame while playing: keep the pictures.
        let key = "\(item.text)|\(item.style.rawValue)|\(item.colorArgb)|\(item.size)|\(item.isSticker)|\(frame.width)x\(frame.height)@\(scale)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let img = makeImage(for: item, frame: frame, scale: scale) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }

    private static func makeImage(for item: TextItem, frame: CGSize, scale: CGFloat) -> UIImage? {
        guard let layout = Layout(item: item, frame: frame) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: layout.imageSize, format: format).image { ctx in
            layout.draw(in: ctx.cgContext, origin: .zero)
        }
    }

    /// All items drawn on one transparent frame (used by export). `atMs` plays caption animations.
    static func renderFrame(_ items: [TextItem], size: CGSize, atMs: Int64? = nil) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            for item in items {
                guard let layout = Layout(item: item, frame: size) else { continue }
                let anim = atMs.map { item.animationState(atMs: $0) } ?? (1, 1, 0)
                if anim.alpha <= 0.01 { continue }
                let cx = CGFloat(item.x) * size.width
                let cy = CGFloat(item.y) * size.height - CGFloat(anim.rise) * size.height
                let cg = ctx.cgContext
                cg.saveGState()
                cg.setAlpha(CGFloat(anim.alpha))
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                cg.translateBy(x: cx, y: cy)
                cg.scaleBy(x: CGFloat(anim.scale), y: CGFloat(anim.scale))
                layout.draw(in: cg, origin: CGPoint(x: -layout.imageSize.width / 2, y: -layout.imageSize.height / 2))
                cg.endTransparencyLayer()
                cg.restoreGState()
            }
        }.cgImage
    }

    /// Size and look of one item.
    struct Layout {
        let item: TextItem
        let text: NSAttributedString
        let textRect: CGRect
        let box: CGRect
        let margin: CGFloat
        let imageSize: CGSize
        let px: CGFloat
        let color: UIColor
        let contrast: UIColor

        init?(item: TextItem, frame: CGSize) {
            if item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            self.item = item
            px = max(8, CGFloat(item.size) * frame.height)
            color = UIColor(argb: item.colorArgb)
            contrast = TextRenderer.isDark(item.colorArgb) ? .white : .black
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            para.lineHeightMultiple = ProFont.lineHeightMultiple(for: item.text)
            let font = item.isSticker ? UIFont.systemFont(ofSize: px) : ProFont.font(size: px, bold: true, for: item.text)
            text = NSAttributedString(string: item.text, attributes: [.font: font, .paragraphStyle: para])
            let maxW = frame.width * 0.9
            let bound = text.boundingRect(with: CGSize(width: maxW, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            let w = ceil(min(bound.width, maxW)), h = ceil(bound.height)
            let pad = px * 0.3
            margin = px * 0.45
            // A little extra height so marks above and below the letters are never cut.
            let extra = ProFont.hasKhmer(item.text) ? px * 0.2 : 0
            box = CGRect(x: margin, y: margin, width: w + pad * 2, height: h + pad * 1.2 + extra * 2)
            textRect = CGRect(x: margin + pad, y: margin + pad * 0.6 + extra, width: w, height: h)
            imageSize = CGSize(width: box.width + margin * 2, height: box.height + margin * 2)
        }

        func draw(in cg: CGContext, origin: CGPoint) {
            UIGraphicsPushContext(cg)
            defer { UIGraphicsPopContext() }
            cg.saveGState()
            cg.translateBy(x: origin.x, y: origin.y)
            defer { cg.restoreGState() }

            let pad = px * 0.3
            func string(_ fill: UIColor, extra: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
                let m = NSMutableAttributedString(attributedString: text)
                var attrs = extra
                attrs[.foregroundColor] = fill
                m.addAttributes(attrs, range: NSRange(location: 0, length: m.length))
                return m
            }

            if item.isSticker {
                string(.white).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                return
            }
            switch item.style {
            case .shadow:
                let s = NSShadow()
                s.shadowColor = UIColor.black.withAlphaComponent(0.67)
                s.shadowOffset = CGSize(width: 0, height: px * 0.04)
                s.shadowBlurRadius = px * 0.12
                string(color, extra: [.shadow: s]).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            case .box:
                UIColor.black.withAlphaComponent(0.7).setFill()
                UIBezierPath(roundedRect: box, cornerRadius: pad).fill()
                string(color).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            case .highlight:
                color.setFill()
                UIBezierPath(roundedRect: box, cornerRadius: pad * 0.6).fill()
                string(contrast).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            case .glow:
                let s = NSShadow()
                s.shadowColor = color
                s.shadowOffset = .zero
                s.shadowBlurRadius = px * 0.45
                string(color, extra: [.shadow: s]).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            case .outline:
                // Stroke width is a percent of the font size; positive means "outline only".
                string(contrast, extra: [.strokeColor: contrast, .strokeWidth: 14]).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                string(color).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
        }
    }
}
