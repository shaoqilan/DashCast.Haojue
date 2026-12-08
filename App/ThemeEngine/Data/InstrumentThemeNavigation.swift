import Foundation

/// 将 CarPlay 导航报文状态整理成绘图和脚本共用的字段。
struct InstrumentThemeNavigation: Equatable {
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

    static let sample = InstrumentThemeNavigation()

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
