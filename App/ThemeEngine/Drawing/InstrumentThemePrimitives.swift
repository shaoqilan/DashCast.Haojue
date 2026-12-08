import UIKit

/// 导航图标、车道引导和文字的原生绘制。
enum InstrumentThemePrimitives {
    private static let panel = UIColor(red: 0.09, green: 0.15, blue: 0.21, alpha: 1)
    private static let secondary = UIColor(red: 0.71, green: 0.77, blue: 0.83, alpha: 1)

    static func drawLanes(_ lanes: [InstrumentThemeNavigation.Lane], in rect: CGRect, accent: UIColor, context: CGContext) {
        guard !lanes.isEmpty, rect.width / CGFloat(lanes.count) > 18, rect.height >= 12 else { return }
        let width = min(100, rect.width / CGFloat(lanes.count))
        let symbolSize = min(29, width - 12, rect.height - 8)
        for (index, lane) in lanes.enumerated() {
            let x = rect.midX - width * CGFloat(lanes.count) / 2 + width * CGFloat(index)
            let bounds = CGRect(x: x + 3, y: rect.minY, width: width - 6, height: rect.height)
            panel.setFill()
            UIBezierPath(roundedRect: bounds, cornerRadius: 10).fill()
            let angles = lane.angles.filter { (-180...180).contains($0) }
            let highlight = lane.highlight.flatMap { (-180...180).contains($0) ? $0 : nil }
            let directions = angles.filter { $0 != highlight }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            for angle in directions {
                drawLaneArrow(angle, at: center, size: symbolSize, color: lane.status == 0 ? secondary.withAlphaComponent(0.5) : secondary, in: context)
            }
            if let highlight {
                drawLaneArrow(highlight, at: center, size: symbolSize, color: lane.status == 2 ? accent : .white, in: context)
            } else if lane.status == 2 {
                accent.setFill()
                UIBezierPath(roundedRect: CGRect(x: bounds.minX + 6, y: bounds.maxY - 5, width: bounds.width - 12, height: 2), cornerRadius: 1).fill()
            }
        }
    }

    private static func drawLaneArrow(_ angle: Int16, at center: CGPoint, size: CGFloat, color: UIColor, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: CGFloat(angle) * .pi / 180)
        drawSymbol("arrow.up", at: .zero, size: size, color: color)
        context.restoreGState()
    }

    static func drawSymbol(_ name: String, at center: CGPoint, size: CGFloat, color: UIColor) {
        let config = UIImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        guard let symbol = UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: "location.fill", withConfiguration: config) else { return }
        let factor = size / max(symbol.size.width, symbol.size.height)
        let width = symbol.size.width * factor, height = symbol.size.height * factor
        symbol.withTintColor(color, renderingMode: .alwaysOriginal)
            .draw(in: CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height))
    }

    static func drawText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor,
                                 alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
}
