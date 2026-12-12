import CoreFoundation
import CoreText
import UIKit

/// 将一次脚本调用的绘图指令依次合成为离屏画面。
struct InstrumentThemeCanvas {
    let context: CGContext
    let bounds: CGRect
    let resources: InstrumentThemeResources
    let lanes: [InstrumentThemeNavigation.Lane]
    let carPlayImage: UIImage?
    let carPlayExpandImage: UIImage?

    func draw(_ commands: [[Any]]) {
        context.saveGState()
        var depth = 0
        for command in commands {
            guard let name = command.first as? String else { continue }
            let values = Array(command.dropFirst())
            func string(_ index: Int, _ fallback: String = "") -> String {
                guard values.indices.contains(index) else { return fallback }
                if let text = values[index] as? String { return String(text.prefix(512)) }
                if let number = values[index] as? NSNumber { return number.stringValue }
                return fallback
            }
            func scalar(_ index: Int, _ fallback: CGFloat = 0) -> CGFloat {
                guard values.indices.contains(index), let number = values[index] as? NSNumber, number.doubleValue.isFinite else {
                    return fallback
                }
                return CGFloat(max(-10_000, min(10_000, number.doubleValue)))
            }
            func rect(_ index: Int = 0) -> CGRect {
                return CGRect(x: scalar(index), y: scalar(index + 1), width: max(0, scalar(index + 2)), height: max(0, scalar(index + 3)))
            }
            func color(_ index: Int) -> UIColor { return Self.color(string(index, "#FFFFFF")) }
            switch name {
            case "save":
                if depth < 128 { context.saveGState(); depth += 1 }
            case "restore":
                if depth > 0 { context.restoreGState(); depth -= 1 }
            case "clear":
                context.setFillColor(color(0).cgColor)
                context.fill(bounds)
            case "setAlpha":
                context.setAlpha(min(1, max(0, scalar(0, 1))))
            case "translate":
                context.translateBy(x: scalar(0), y: scalar(1))
            case "rotate":
                context.rotate(by: scalar(0) * .pi / 180)
            case "scale":
                let x = scalar(0, 1), y = scalar(1, 1)
                if abs(x) >= 0.001, abs(y) >= 0.001 { context.scaleBy(x: min(32, max(-32, x)), y: min(32, max(-32, y))) }
            case "clip":
                context.clip(to: rect())
            case "shadow":
                context.setShadow(offset: CGSize(width: scalar(0), height: scalar(1)), blur: min(80, max(0, scalar(2))), color: color(3).cgColor)
            case "rect":
                color(4).setFill()
                let area = rect()
                UIBezierPath(roundedRect: area, cornerRadius: max(0, min(scalar(5), area.width / 2, area.height / 2))).fill()
            case "line":
                stroke(color(4), width: scalar(5, 1)) {
                    context.move(to: CGPoint(x: scalar(0), y: scalar(1)))
                    context.addLine(to: CGPoint(x: scalar(2), y: scalar(3)))
                }
            case "circle":
                let radius = max(0, scalar(2))
                context.setFillColor(color(3).cgColor)
                context.fillEllipse(in: CGRect(x: scalar(0) - radius, y: scalar(1) - radius, width: radius * 2, height: radius * 2))
            case "arc":
                stroke(color(5), width: scalar(6, 1)) {
                    context.addArc(center: CGPoint(x: scalar(0), y: scalar(1)), radius: max(0, scalar(2)),
                                   startAngle: scalar(3) * .pi / 180, endAngle: scalar(4) * .pi / 180, clockwise: false)
                }
            case "path":
                let points = string(0).split(separator: " ").prefix(64).compactMap { pair -> CGPoint? in
                    let parts = pair.split(separator: ",").compactMap { Double($0) }
                    guard parts.count == 2, parts.allSatisfy({ $0.isFinite && abs($0) <= 10_000 }) else { return nil }
                    return CGPoint(x: parts[0], y: parts[1])
                }
                if let first = points.first {
                    stroke(color(1), width: scalar(2, 1)) {
                        context.move(to: first)
                        points.dropFirst().forEach { context.addLine(to: $0) }
                    }
                }
            case "text":
                let area = rect(1)
                guard !area.isEmpty else { continue }
                let background = string(12)
                if InstrumentThemePackage.colorValue(background) != nil {
                    Self.color(background).setFill()
                    let radius = max(0, min(scalar(13), area.width / 2, area.height / 2))
                    UIBezierPath(roundedRect: area, cornerRadius: radius).fill()
                }
                let fontSize = min(180, max(6, scalar(5, 24)))
                let font: CTFont
                if let custom = resources.font(string(8)) {
                    font = CTFontCreateWithGraphicsFont(custom, fontSize, nil, nil)
                } else {
                    let bold = values.count > 15 ? Self.boolean(values[15]) : nil
                    let weight = Self.fontWeight(string(14), bold: bold)
                    let systemFont = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: weight)
                    font = CTFontCreateWithName(systemFont.fontName as CFString, fontSize, nil)
                }
                drawText(string(0), in: area, font: font, color: color(6), alignment: string(7),
                         verticalAlignment: string(11), offset: CGPoint(x: scalar(9), y: scalar(10)))
            case "symbol":
                let area = rect(1)
                InstrumentThemePrimitives.drawSymbol(string(0), at: CGPoint(x: area.midX, y: area.midY),
                                                    size: min(area.width, area.height, 512), color: color(5))
            case "lanes":
                InstrumentThemePrimitives.drawLanes(lanes, in: rect(), accent: color(4), context: context)
            case "image":
                if let image = resources.image(string(0)) { drawImage(image, in: rect(1), fit: string(5)) }
            case "carplay", "carplayExpand":
                let area = rect()
                guard !area.isEmpty else { continue }
                if let image = name == "carplay" ? carPlayImage : carPlayExpandImage {
                    let fit = string(4)
                    drawImage(image, in: area, fit: fit == "cover" || fit == "stretch" ? fit : "contain")
                } else {
                    drawCarPlayPlaceholder(in: area, text: name == "carplay" ? "等待 CarPlay 画面" : "等待 CarPlay 地图")
                }
            case "linearGradient", "radialGradient":
                let colors = [color(4).cgColor, color(5).cgColor] as CFArray
                guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) else { continue }
                let area = rect()
                let center = CGPoint(x: area.midX, y: area.midY)
                context.saveGState()
                context.clip(to: area)
                if name == "linearGradient" {
                    let angle = scalar(6) * .pi / 180
                    let dx = cos(angle) * area.width / 2, dy = sin(angle) * area.height / 2
                    context.drawLinearGradient(gradient, start: CGPoint(x: center.x - dx, y: center.y - dy),
                                               end: CGPoint(x: center.x + dx, y: center.y + dy), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                } else if !area.isEmpty {
                    context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                               endRadius: hypot(area.width, area.height) / 2, options: .drawsAfterEndLocation)
                }
                context.restoreGState()
            default: continue
            }
        }
        for _ in 0..<depth { context.restoreGState() }
        context.restoreGState()
    }

    private func drawCarPlayPlaceholder(in area: CGRect, text: String) {
        context.saveGState()
        context.clip(to: area)
        context.setFillColor(Self.color("#131C27").cgColor)
        context.fill(area)
        let pointSize = max(1, min(26, area.width / 10, area.height / 4))
        let font = CTFontCreateWithName(UIFont.systemFont(ofSize: pointSize, weight: .medium).fontName as CFString, pointSize, nil)
        drawText(text, in: area, font: font, color: Self.color("#B9C8D9"),
                 alignment: "center", verticalAlignment: "center", offset: .zero)
        context.restoreGState()
    }

    func drawImage(_ image: UIImage, in bounds: CGRect, fit: String) {
        guard !bounds.isEmpty, image.size.width > 0, image.size.height > 0 else { return }
        if fit == "stretch" { image.draw(in: bounds); return }
        let sx = bounds.width / image.size.width, sy = bounds.height / image.size.height
        let scale = fit == "contain" ? min(sx, sy) : max(sx, sy)
        let width = image.size.width * scale, height = image.size.height * scale
        context.saveGState()
        context.clip(to: bounds)
        image.draw(in: CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height))
        context.restoreGState()
    }

    static func color(_ value: String) -> UIColor {
        let number = InstrumentThemePackage.colorValue(value) ?? 0
        return UIColor(red: CGFloat((number >> 16) & 255) / 255, green: CGFloat((number >> 8) & 255) / 255,
                       blue: CGFloat(number & 255) / 255, alpha: 1)
    }

    private static func boolean(_ value: Any) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func fontWeight(_ value: String, bold: Bool?) -> UIFont.Weight {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "100", "ultralight": return .ultraLight
        case "200", "thin": return .thin
        case "300", "light": return .light
        case "400", "regular", "normal": return .regular
        case "500", "medium": return .medium
        case "600", "semibold": return .semibold
        case "700", "bold": return .bold
        case "800", "heavy": return .heavy
        case "900", "black": return .black
        default:
            guard let bold else { return .semibold }
            return bold ? .bold : .regular
        }
    }

    private func stroke(_ color: UIColor, width: CGFloat, path: () -> Void) {
        guard width > 0 else { return }
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(min(256, width))
        context.setLineCap(.round)
        context.beginPath()
        path()
        context.strokePath()
    }

    private func drawText(_ text: String, in area: CGRect, font: CTFont, color: UIColor, alignment: String,
                          verticalAlignment: String, offset: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor
        ]
        let full = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let line: CTLine
        if CTLineGetTypographicBounds(full, nil, nil, nil) > Double(area.width) {
            line = CTLineCreateTruncatedLine(full, Double(area.width), .end, ellipsis) ?? ellipsis
        } else {
            line = full
        }
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let x = alignment == "center" ? max(0, (area.width - width) / 2) : alignment == "right" ? max(0, area.width - width) : 0
        let ascent = CTFontGetAscent(font)
        let remainingHeight = max(0, area.height - ascent - CTFontGetDescent(font))
        let y = verticalAlignment == "center" ? remainingHeight / 2 : verticalAlignment == "bottom" ? remainingHeight : 0
        context.saveGState()
        context.clip(to: area)
        context.translateBy(x: area.minX + x + offset.x, y: area.minY + y + ascent + offset.y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
