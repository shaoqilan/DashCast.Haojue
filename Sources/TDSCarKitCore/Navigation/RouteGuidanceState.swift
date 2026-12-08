/// 合并一个 iAP2 会话的导航增量，按索引关联转向和车道详情。
struct RouteGuidanceState {
    private(set) var state: UInt8?
    private(set) var source: String?
    private(set) var sourceSupportsGuidance: Bool?
    private(set) var currentRoad: String?
    private(set) var destination: String?
    private(set) var arrivalTime: UInt64?
    private(set) var nextDistance: UInt32?
    private(set) var remainingDistance: UInt32?
    private(set) var remainingTime: UInt64?
    private(set) var nextIndex: UInt16?
    private(set) var laneIndex: UInt16?
    private(set) var laneCount: UInt16?
    private(set) var lanesShowing: Bool?
    private var maneuvers: [RouteGuidanceMessages.Maneuver] = []
    private var laneGuidance: [RouteGuidanceLane.Update] = []

    var nextManeuver: RouteGuidanceMessages.Maneuver? {
        guard state != 0, let nextIndex else { return nil }
        return maneuvers.first { $0.index == nextIndex }
    }

    var activeLaneGuidance: RouteGuidanceLane.Update? {
        guard state != 0, lanesShowing == true, let laneIndex else { return nil }
        return laneGuidance.first { $0.index == laneIndex }
    }

    mutating func apply(_ update: RouteGuidanceMessages.Update) {
        switch update {
        case .route(let route):
            if let source, let newSource = route.source, source != newSource {
                self = RouteGuidanceState()
            }
            if route.state == 0 {
                let previousSource = source
                let previousSupport = sourceSupportsGuidance
                self = RouteGuidanceState()
                source = previousSource
                sourceSupportsGuidance = previousSupport
            }
            state = route.state ?? state
            source = route.source ?? source
            sourceSupportsGuidance = route.sourceSupportsGuidance ?? sourceSupportsGuidance
            if let index = route.laneIndex { laneIndex = index == UInt16.max ? nil : index }
            laneCount = route.laneCount ?? laneCount
            lanesShowing = route.lanesShowing ?? lanesShowing
            guard state != 0 else { return }
            currentRoad = route.currentRoad ?? currentRoad
            destination = route.destination ?? destination
            arrivalTime = route.arrivalTime ?? arrivalTime
            nextDistance = route.nextDistance ?? nextDistance
            remainingDistance = route.remainingDistance ?? remainingDistance
            remainingTime = route.remainingTime ?? remainingTime
            if route.hasCursor { nextIndex = route.nextIndex }
        case .maneuver(let maneuver):
            let previous = maneuvers.first { $0.index == maneuver.index }
            maneuvers.removeAll { $0.index == maneuver.index }
            maneuvers.append(.init(index: maneuver.index, instruction: maneuver.instruction ?? previous?.instruction,
                                   type: maneuver.type ?? previous?.type, nextRoad: maneuver.nextRoad ?? previous?.nextRoad))
            if maneuvers.count > RouteGuidanceMessages.maneuverCapacity { maneuvers.removeFirst() }
        case .lanes(let lanes):
            let previous = laneGuidance.first { $0.index == lanes.index }
            laneGuidance.removeAll { $0.index == lanes.index }
            laneGuidance.append(.init(index: lanes.index, lanes: lanes.lanes ?? previous?.lanes,
                                      description: lanes.description ?? previous?.description))
            if laneGuidance.count > RouteGuidanceMessages.laneGuidanceCapacity { laneGuidance.removeFirst() }
        }
    }
}
