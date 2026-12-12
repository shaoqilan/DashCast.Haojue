import CoreMotion
import Foundation

@MainActor
final class InstrumentMotionProvider {
    private let manager = CMMotionManager()
    private var reference: InstrumentLeanReference?
    private var maxLeft = 0.0
    private var maxRight = 0.0
    private var started = 0.0

    var calibrated: Bool { reference != nil }

    func start() {
        guard manager.isDeviceMotionAvailable else { return }
        started = ProcessInfo.processInfo.systemUptime
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates()
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        reference = nil
    }

    private var current: CMDeviceMotion? {
        guard manager.isDeviceMotionActive, let sample = manager.deviceMotion,
              sample.timestamp >= started, ProcessInfo.processInfo.systemUptime - sample.timestamp < 1 else { return nil }
        return sample
    }

    func calibrate() -> Bool {
        guard let sample = current else { return false }
        let gravity = sample.gravity
        let user = sample.userAcceleration
        let rate = sample.rotationRate
        guard hypot(hypot(user.x, user.y), user.z) < 0.06,
              hypot(hypot(rate.x, rate.y), rate.z) < 0.15,
              let baseline = InstrumentLeanReference(gravity: SIMD3(gravity.x, gravity.y, gravity.z)) else { return false }
        reference = baseline
        maxLeft = 0
        maxRight = 0
        return true
    }

    func snapshot() -> [String: Double] {
        guard let sample = current else { return [:] }
        let degrees = 180 / Double.pi
        let gravity = sample.gravity
        let user = sample.userAcceleration
        let rate = sample.rotationRate
        var values = [
            "gravityX": gravity.x, "gravityY": gravity.y, "gravityZ": gravity.z,
            "accelerationX": user.x, "accelerationY": user.y, "accelerationZ": user.z,
            "totalG": hypot(hypot(user.x, user.y), user.z),
            "rotationX": rate.x * degrees, "rotationY": rate.y * degrees, "rotationZ": rate.z * degrees,
            "roll": sample.attitude.roll * degrees, "pitch": sample.attitude.pitch * degrees,
            "yaw": sample.attitude.yaw * degrees
        ]
        if let angle = reference?.angle(gravity: SIMD3(gravity.x, gravity.y, gravity.z)) {
            maxLeft = max(maxLeft, -angle)
            maxRight = max(maxRight, angle)
            values["lean"] = angle
            values["maxLeftLean"] = maxLeft
            values["maxRightLean"] = maxRight
        }
        return values.filter { $0.value.isFinite }
    }
}
