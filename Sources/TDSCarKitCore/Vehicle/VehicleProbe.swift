struct VehicleProbe {
    enum Event {
        case service(Bool)
        case characteristics(request: Bool, notify: Bool)
        case subscribed
        case notification(Int)
        case failure(String)
        case timeout
    }

    enum Phase: Equatable {
        case service, characteristics, subscribing, waiting, receiving, ended
    }

    private(set) var phase = Phase.service

    mutating func receive(_ event: Event) -> String? {
        guard phase != .ended else { return nil }
        switch (phase, event) {
        case (_, .failure(let reason)):
            phase = .ended
            return reason
        case (.waiting, .timeout):
            phase = .receiving
            return "等待首条通知超时，继续监听"
        case (.receiving, .timeout):
            return nil
        case (_, .timeout):
            phase = .ended
            return "发现或订阅超时"
        case (.service, .service(false)):
            phase = .ended
            return "未找到车况服务 FFF8"
        case (.service, .service(true)):
            phase = .characteristics
            return "发现 FFF8，正在查找特征"
        case (.characteristics, .characteristics(let request, let notify)):
            phase = notify ? .subscribing : .ended
            let prefix = request ? "发现 5352" : "未发现 5352"
            return prefix + (notify ? "，正在订阅 5354" : "，5354 缺失或不支持通知")
        case (.subscribing, .subscribed):
            phase = .waiting
            return "订阅成功，等待主动通知"
        case (.waiting, .notification(let length)), (.receiving, .notification(let length)):
            phase = .receiving
            return "收到通知 · \(length) 字节"
        default:
            return nil
        }
    }
}
