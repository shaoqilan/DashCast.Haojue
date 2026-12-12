import Foundation

/// 副屏主题允许触发的地图操作。会话负责指定仪表显示目标。
enum CarPlayExpandCommand: String, Decodable {
    case zoomIn, zoomOut, day, night, fullArea, insetArea, showMap

    /// 视区使用接收器预先声明的序号，视频尺寸和主题绘制矩形继续沿用当前配置。
    enum ViewArea: Int {
        case full, inset

        var adjacent: [Int] { self == .inset ? [Self.full.rawValue] : [] }
    }

    func event(displayID: String, mapURL: String?) -> [String: Any]? {
        let type: String
        var params: [String: Any] = ["uuid": displayID]
        switch self {
        case .zoomIn, .zoomOut:
            type = "changeMapZoomLevel"
            params["zoomDirection"] = self == .zoomIn ? 0 : 1
        case .day, .night:
            type = "setNightMode"
            params["nightMode"] = self == .night
        case .fullArea, .insetArea:
            let area: ViewArea = self == .fullArea ? .full : .inset
            type = "updateViewArea"
            params["viewAreaIndex"] = area.rawValue
            params["adjacentViewAreas"] = area.adjacent
            params["animationDurationMillis"] = 250
        case .showMap:
            guard let mapURL else { return nil }
            type = "showUI"
            params["url"] = mapURL
        }
        return ["type": type, "params": params]
    }
}
