import Foundation

/// 将已映射的按键转换成主题事件和分页状态。
struct InstrumentThemeEvents {
    static let buttonNotification = Notification.Name("DashCastInstrumentThemeButton")
    let pageCount: Int
    private(set) var snapshot = InstrumentThemeData.Event()

    mutating func receive(_ key: String, at time: TimeInterval) {
        snapshot.previousPage = snapshot.page
        switch key {
        case "nextItem", "right": snapshot.page = (snapshot.page + 1) % pageCount
        case "previousItem", "left": snapshot.page = (snapshot.page + pageCount - 1) % pageCount
        default: break
        }
        snapshot.key = key
        snapshot.sequence &+= 1
        snapshot.timestamp = time
    }
}
