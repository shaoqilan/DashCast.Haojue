import UIKit
import CoreBluetooth

/// 独立持有前台诊断连接，避免更改按键外设的代理或订阅。
@MainActor
final class VehicleProbePanel: UIStackView, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private let serviceID = CBUUID(string: "FFF8")
    private let requestID = CBUUID(string: "5352")
    private let notifyID = CBUUID(string: "5354")
    private var central: CBCentralManager?
    private var vehicle: CBPeripheral?
    private var channel: CBCharacteristic?
    private var probe = VehicleProbe()
    private var deadline: DispatchWorkItem?
    private var devices = Set<UUID>()
    private let scan = UIButton(type: .system)
    private let choose = UIButton(type: .system)
    private let stop = UIButton(type: .system)
    private let log = UITextView()
    private var lines = [String]()
    private let clock = DateFormatter()

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        spacing = 6
        clock.dateFormat = "HH:mm:ss.SSS"
        let note = UILabel()
        note.numberOfLines = 0
        note.font = .preferredFont(forTextStyle: .footnote)
        note.textColor = .secondaryLabel
        note.text = "停车后仅选择自己的车辆。只监听 5354，读取指令未确认，未发送请求。\n发动机转速：未知　挡位：未知"
        addArrangedSubview(note)
        scan.setTitle("扫描", for: .normal)
        choose.setTitle("选车并连接", for: .normal)
        choose.showsMenuAsPrimaryAction = true
        choose.isEnabled = false
        stop.setTitle("停止并断开", for: .normal)
        stop.isEnabled = false
        scan.addTarget(self, action: #selector(begin), for: .touchUpInside)
        stop.addTarget(self, action: #selector(endSession), for: .touchUpInside)
        let controls = UIStackView(arrangedSubviews: [scan, choose, stop])
        controls.distribution = .fillEqually
        controls.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        addArrangedSubview(controls)
        let request = UIButton(type: .system)
        request.setTitle("请求一次车况（未启用）", for: .normal)
        request.isEnabled = false
        addArrangedSubview(request)
        log.isEditable = false
        log.backgroundColor = .secondarySystemGroupedBackground
        log.font = .preferredFont(forTextStyle: .footnote)
        log.layer.cornerRadius = 12
        log.heightAnchor.constraint(equalToConstant: 132).isActive = true
        addArrangedSubview(log)
        record("待扫描")
        NotificationCenter.default.addObserver(self, selector: #selector(endSession),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    required init(coder: NSCoder) { fatalError("仅支持程序创建") }

    private func record(_ message: String) {
        lines.insert(clock.string(from: Date()) + "  " + message, at: 0)
        lines = Array(lines.prefix(80))
        log.text = lines.joined(separator: "\n")
        log.contentOffset = .zero
    }

    @objc private func begin() {
        guard central == nil else { return }
        scan.isEnabled = false
        stop.isEnabled = true
        probe = VehicleProbe()
        record("等待系统蓝牙就绪")
        central = CBCentralManager(delegate: self, queue: .main)
        arm("蓝牙初始化超时")
    }

    private func arm(_ reason: String? = nil, seconds: Double = 15) {
        deadline?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let reason { self.finish(reason) }
            else { self.handle(.timeout) }
        }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    @objc func endSession() {
        if central != nil { finish("已停止，已释放诊断连接") }
    }

    private func finish(_ message: String? = nil) {
        deadline?.cancel()
        deadline = nil
        if let message { record(message) }
        central?.delegate = nil
        vehicle?.delegate = nil
        if central?.state == .poweredOn {
            central?.stopScan()
            if let vehicle { central?.cancelPeripheralConnection(vehicle) }
        }
        central = nil
        vehicle = nil
        channel = nil
        devices.removeAll()
        choose.menu = nil
        choose.isEnabled = false
        stop.isEnabled = false
        scan.isEnabled = true
    }

    private func handle(_ event: VehicleProbe.Event) {
        guard let message = probe.receive(event) else { return }
        record(message)
        switch probe.phase {
        case .ended: finish()
        case .receiving: deadline?.cancel()
        default: arm()
        }
    }

    private func fail(_ error: Error?, _ stage: String) {
        guard let error else { finish(stage); return }
        let ns = error as NSError
        let denied = (ns.domain == CBATTErrorDomain && [2, 3, 5, 8, 12, 15].contains(ns.code))
            || (ns.domain == CBErrorDomain && ns.code == CBError.Code.peerRemovedPairingInformation.rawValue)
        handle(.failure(stage + (denied ? " · 系统权限或配对错误" : "") + " · 系统码 \(ns.code)"))
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard manager === central else { return }
        switch manager.state {
        case .poweredOn:
            guard vehicle == nil, !manager.isScanning else { return }
            manager.scanForPeripherals(withServices: nil)
            record("扫描中，请在选车菜单确认设备")
            arm("扫描超时")
        case .unauthorized: finish("系统蓝牙权限错误，请检查设置")
        case .poweredOff: finish("蓝牙未开启")
        case .unknown: break
        default: finish("系统蓝牙不可用")
        }
    }

    func centralManager(_ manager: CBCentralManager, didDiscover device: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard manager === central, vehicle == nil, devices.insert(device.identifier).inserted else { return }
        if devices.count == 1 {
            deadline?.cancel()
            record("已发现设备，60 秒内选车或停止")
            arm("选车超时", seconds: 60)
        }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? device.name ?? "未命名"
        let action = UIAction(title: "\(name) · \(RSSI) dBm · #\(devices.count)") { [weak self, weak manager] _ in
            guard let self, let manager, manager === self.central, self.vehicle == nil else { return }
            manager.stopScan()
            self.choose.isEnabled = false
            self.choose.menu = nil
            self.vehicle = device
            device.delegate = self
            self.record("连接中")
            self.arm("连接超时")
            manager.connect(device)
        }
        choose.menu = UIMenu(children: (choose.menu?.children ?? []) + [action])
        choose.isEnabled = true
    }

    func centralManager(_ manager: CBCentralManager, didConnect device: CBPeripheral) {
        guard manager === central, device === vehicle else { return }
        record("已连接，查找 FFF8")
        arm()
        device.discoverServices([serviceID])
    }

    func centralManager(_ manager: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        if manager === central, device === vehicle { fail(error, "连接失败") }
    }

    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        if manager === central, device === vehicle { fail(error, "已断开") }
    }

    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        guard device === vehicle, probe.phase == .service else { return }
        if let error { fail(error, "服务发现失败"); return }
        let service = device.services?.first { $0.uuid == serviceID }
        handle(.service(service != nil))
        if let service { device.discoverCharacteristics([requestID, notifyID], for: service) }
    }

    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard device === vehicle, service.uuid == serviceID, probe.phase == .characteristics else { return }
        if let error { fail(error, "特征发现失败"); return }
        let items = service.characteristics ?? []
        channel = items.first { $0.uuid == notifyID && !$0.properties.intersection([.notify, .indicate]).isEmpty }
        handle(.characteristics(request: items.contains { $0.uuid == requestID }, notify: channel != nil))
        if let channel { device.setNotifyValue(true, for: channel) }
    }

    func peripheral(_ device: CBPeripheral, didUpdateNotificationStateFor item: CBCharacteristic, error: Error?) {
        guard device === vehicle, item === channel else { return }
        guard error == nil, item.isNotifying else { fail(error, "订阅失败或中断"); return }
        handle(.subscribed)
    }

    func peripheral(_ device: CBPeripheral, didUpdateValueFor item: CBCharacteristic, error: Error?) {
        guard device === vehicle, item === channel else { return }
        guard error == nil, let value = item.value else { fail(error, "通知接收失败"); return }
        handle(.notification(value.count))
    }
}
