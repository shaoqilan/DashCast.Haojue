/// 合并单个 iAP2 会话内的导航增量，按路线游标关联转向详情。
struct RouteGuidanceState {
    private(set) var state: UInt8?
    private(set) var source: String?
    private(set) var currentRoad: String?
    private(set) var destination: String?
    private(set) var nextDistance: UInt32?
    private(set) var remainingDistance: UInt32?
    private(set) var remainingTime: UInt64?
    private var nextIndex: UInt16?
    private var maneuvers: [RouteGuidanceMessages.Maneuver] = []

    var nextManeuver: RouteGuidanceMessages.Maneuver? {
        guard state != 0, let nextIndex else { return nil }
        return maneuvers.first { $0.index == nextIndex }
    }

    mutating func apply(_ update: RouteGuidanceMessages.Update) {
        switch update {
        case .route(let route):
            if route.state == 0 { self = RouteGuidanceState() }
            state = route.state ?? state
            source = route.source ?? source
            guard state != 0 else { return }
            currentRoad = route.currentRoad ?? currentRoad
            destination = route.destination ?? destination
            nextDistance = route.nextDistance ?? nextDistance
            remainingDistance = route.remainingDistance ?? remainingDistance
            remainingTime = route.remainingTime ?? remainingTime
            if route.hasCursor { nextIndex = route.nextIndex }
        case .maneuver(let maneuver):
            maneuvers.removeAll { $0.index == maneuver.index }
            maneuvers.append(maneuver)
            if maneuvers.count > RouteGuidanceMessages.maneuverCapacity { maneuvers.removeFirst() }
        }
    }
}
