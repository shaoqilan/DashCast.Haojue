import UIKit

/// 主题绘制共用的导航数据与图形绘制方法。
enum RouteGuidanceDashboard {
    struct Content: Equatable {
        struct Lane: Equatable {
            let status: UInt8?
            let angles: [Int16]
            let highlight: Int16?
        }

        let phase: InstrumentThemePackage.Phase
        let title: String
        let instruction: String?
        let road: String?
        let symbol: String?
        let nextDistance: String?
        let remainingDistance: String?
        let remainingTime: String?
        let arrivalTime: String?
        let lanes: [Lane]

        private init() {
            phase = .sample
            title = "示例导航"
            instruction = "右转进入滨江大道"
            road = "当前道路 · 江南大道"
            symbol = "arrow.turn.up.right"
            nextDistance = "320 米"
            remainingDistance = "8.6 公里"
            remainingTime = "18 分钟"
            arrivalTime = "20:24 到达"
            lanes = [.init(status: 0, angles: [-90], highlight: nil), .init(status: 1, angles: [0], highlight: nil),
                     .init(status: 2, angles: [0, 90], highlight: 90)]
        }

        static let sample = Content()

        init(snapshot: RouteGuidanceState, connected: Bool) {
            let maneuver = snapshot.nextManeuver
            if !connected {
                phase = .waitingCarPlay
                title = "等待连接 CarPlay"
            } else {
                switch snapshot.state {
                case 0: phase = .waitingNavigation; title = "等待开始导航"
                case 2: phase = .arrived; title = "已到达目的地"
                case 3: phase = .loading; title = "正在加载路线"
                case 4: phase = .locating; title = "正在定位"
                case 5: phase = .rerouting; title = "正在重新规划"
                default:
                    let waiting = snapshot.state == nil && snapshot.nextDistance == nil && maneuver == nil
                    phase = waiting ? .waitingNavigation : .navigating
                    title = waiting ? "等待导航数据" : "导航中"
                }
            }
            let navigating = phase == .navigating
            instruction = navigating ? Self.nonempty(maneuver?.instruction) ?? Self.nonempty(maneuver?.nextRoad) : nil
            road = navigating ? Self.nonempty(snapshot.currentRoad) : Self.nonempty(snapshot.destination)
            let type = maneuver?.type
            symbol = navigating ? type.flatMap { Self.maneuverSymbol($0) } : nil
            nextDistance = navigating ? snapshot.nextDistance.map { Self.distance($0) } : nil
            remainingDistance = navigating ? snapshot.remainingDistance.map { Self.distance($0) } : nil
            remainingTime = navigating ? snapshot.remainingTime.map { Self.duration($0) } : nil
            arrivalTime = navigating ? snapshot.arrivalTime.flatMap { Self.arrival($0) } : nil
            lanes = navigating ? (snapshot.activeLaneGuidance?.lanes ?? []).map {
                Lane(status: $0.status, angles: $0.angles, highlight: $0.highlightedAngle)
            } : []
        }

        private static func nonempty(_ value: String?) -> String? {
            guard let value, !value.isEmpty else { return nil }
            return value
        }

        private static func distance(_ meters: UInt32) -> String {
            if meters < 1000 { return "\(meters) 米" }
            return (Double(meters) / 1000).formatted(.number.precision(.fractionLength(0...1))) + " 公里"
        }

        private static func duration(_ seconds: UInt64) -> String {
            let minutes = seconds / 60 + (seconds % 60 == 0 ? 0 : 1)
            if minutes < 60 { return "\(minutes) 分钟" }
            return "\(minutes / 60) 小时 \(minutes % 60) 分钟"
        }

        private static func arrival(_ timestamp: UInt64) -> String? {
            guard (1..<253_402_300_800).contains(timestamp) else { return nil }
            let time = Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(date: .omitted, time: .shortened)
            return "\(time) 到达"
        }

        private static func maneuverSymbol(_ type: UInt8) -> String? {
            switch type {
            case 1, 20, 47: return "arrow.turn.up.left"
            case 2, 21, 48: return "arrow.turn.up.right"
            case 3, 5: return "arrow.up"
            case 4, 18, 26: return "arrow.uturn.down"
            case 13, 22, 49, 52: return "arrow.up.left"
            case 23, 50, 53: return "arrow.up.right"
            case 6, 7, 19, 28...46: return "arrow.clockwise"
            case 10, 12, 24, 25, 27: return "flag.checkered"
            default: return nil
            }
        }
    }

    private static let panel = UIColor(red: 0.09, green: 0.15, blue: 0.21, alpha: 1)
    private static let secondary = UIColor(red: 0.71, green: 0.77, blue: 0.83, alpha: 1)

    static func drawLanes(_ lanes: [Content.Lane], in rect: CGRect, accent: UIColor, context: CGContext) {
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
