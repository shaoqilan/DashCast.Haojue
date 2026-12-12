import Foundation

struct InstrumentRideSample {
    let speed: Double
    let course: Double
    let timestamp: TimeInterval

    func changes(since previous: Self) -> [String: Double] {
        let interval = timestamp - previous.timestamp
        guard (0.2...3).contains(interval), speed.isFinite, previous.speed.isFinite,
              speed >= 0, previous.speed >= 0 else { return [:] }
        let acceleration = (speed - previous.speed) / interval
        let gravity = 9.80665
        var values = ["acceleration": acceleration, "longitudinalG": acceleration / gravity]
        guard min(speed, previous.speed) >= 2, (0..<360).contains(course),
              (0..<360).contains(previous.course) else { return values }
        let delta = (course - previous.course + 540).truncatingRemainder(dividingBy: 360) - 180
        let turnRate = delta / interval
        let lateral = (speed + previous.speed) / 2 * turnRate * .pi / 180
        values["turnRate"] = turnRate
        values["lateralAcceleration"] = lateral
        values["lateralG"] = lateral / gravity
        values["estimatedLean"] = atan(lateral / gravity) * 180 / .pi
        return values
    }
}

struct InstrumentLeanReference {
    private let down: SIMD3<Double>
    private let right: SIMD3<Double>

    init?(gravity: SIMD3<Double>) {
        let projection = hypot(gravity.x, gravity.y)
        guard projection > 0.35 else { return nil }
        down = gravity / sqrt(gravity.x * gravity.x + gravity.y * gravity.y + gravity.z * gravity.z)
        right = SIMD3(-gravity.y, gravity.x, 0) / projection
    }

    func angle(gravity: SIMD3<Double>) -> Double? {
        let vertical = (gravity * down).sum()
        let lateral = (gravity * right).sum()
        guard hypot(vertical, lateral) > 0.5 else { return nil }
        return atan2(lateral, vertical) * 180 / .pi
    }
}
