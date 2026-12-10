import Foundation

/// 将已映射的按键转换成主题事件和分页状态。
struct InstrumentThemeEvents {
    let pageCount: Int
    private(set) var snapshot = InstrumentThemeData.Event()

    mutating func receive(_ key: String, at time: TimeInterval, source: String,
                          gesture: String?, pageStep: Int) {
        snapshot.previousPage = snapshot.page
        snapshot.page = (snapshot.page + pageCount + pageStep) % pageCount
        snapshot.key = key
        snapshot.source = source
        snapshot.gesture = gesture
        snapshot.sequence &+= 1
        snapshot.timestamp = time
    }
}
