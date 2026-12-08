import CoreGraphics
import CoreImage

/// 缓存五个按键图标，并将它们放在实际视频区域的右上角。
enum InstrumentButtonBadge {
    private static let pixels = 64
    private static let badges: [CarPlayInputButton: CIImage] = {
        var result: [CarPlayInputButton: CIImage] = [:]
        for button in CarPlayInputButton.allCases {
            result[button] = draw(button).map { CIImage(cgImage: $0) }
        }
        return result
    }()

    static func image(for button: CarPlayInputButton, in videoBounds: CGRect) -> CIImage? {
        guard let badge = badges[button], !videoBounds.isEmpty else { return nil }
        let edge = min(videoBounds.width, videoBounds.height)
        let side = max(1, (edge * 0.08).rounded())
        let inset = (edge * 0.04).rounded()
        let scale = side / CGFloat(pixels)
        return badge.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: videoBounds.maxX - inset - side, ty: videoBounds.maxY - inset - side))
    }

    private static func draw(_ button: CarPlayInputButton) -> CGImage? {
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
            bytesPerRow: pixels * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let tile = CGRect(x: 1, y: 1, width: 62, height: 62)
        let outline = CGPath(roundedRect: tile, cornerWidth: 15, cornerHeight: 15, transform: nil)
        context.addPath(outline)
        context.setFillColor(CGColor(red: 0.10, green: 0.13, blue: 0.18, alpha: 0.84))
        context.setStrokeColor(CGColor(red: 0.57, green: 0.63, blue: 0.72, alpha: 0.65))
        context.setLineWidth(1.5)
        context.drawPath(using: .fillStroke)

        context.translateBy(x: 32, y: 32)
        context.setFillColor(CGColor(gray: 0.98, alpha: 1))
        switch button {
        case .volumeUp, .volumeDown:
            fill(context, [(-17, -5), (-11, -5), (-4, -12), (-4, 12), (-11, 5), (-17, 5)])
            bar(context, CGRect(x: 2, y: -1.7, width: 15, height: 3.4))
            if button == .volumeUp {
                bar(context, CGRect(x: 7.8, y: -7.5, width: 3.4, height: 15))
            }
        case .previousTrack:
            bar(context, CGRect(x: -16, y: -12, width: 3.4, height: 24))
            fill(context, [(15, -12), (-10, 0), (15, 12)])
        case .nextTrack:
            fill(context, [(-15, -12), (10, 0), (-15, 12)])
            bar(context, CGRect(x: 12.6, y: -12, width: 3.4, height: 24))
        case .playPause:
            fill(context, [(-17, -12), (1, 0), (-17, 12)])
            bar(context, CGRect(x: 6, y: -12, width: 3.4, height: 24))
            bar(context, CGRect(x: 13, y: -12, width: 3.4, height: 24))
        }
        return context.makeImage()
    }

    private static func fill(_ context: CGContext, _ coordinates: [(CGFloat, CGFloat)]) {
        context.addLines(between: coordinates.map { CGPoint(x: $0.0, y: $0.1) })
        context.closePath()
        context.fillPath()
    }

    private static func bar(_ context: CGContext, _ bounds: CGRect) {
        let radius = min(bounds.width, bounds.height) / 2
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
    }
}
