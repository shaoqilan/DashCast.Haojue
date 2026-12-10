import Foundation

/// 将已映射的按键转换成主题事件。
struct InstrumentThemeEvents {
    private(set) var snapshot = InstrumentThemeData.Event()

    mutating func receive(_ key: String, at time: TimeInterval, source: String, gesture: String?) {
        snapshot.key = key
        snapshot.source = source
        snapshot.gesture = gesture
        snapshot.sequence &+= 1
        snapshot.timestamp = time
    }
}
