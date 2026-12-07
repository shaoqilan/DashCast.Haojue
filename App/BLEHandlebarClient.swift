import CoreBluetooth
import Foundation

/// 在实验页查找 Windows 手把模拟器并订阅按键通知。
final class BLEHandlebarClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let serviceID = CBUUID(string: "075FAE15-B35C-44EE-82AA-144D477E4B8D")
    private let buttonID = CBUUID(string: "D0B7F263-8B10-49F0-8001-29C05E95EDCE")
    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var discovered: [UUID: (device: CBPeripheral, name: String)] = [:]
    private var timeout: DispatchWorkItem?

    var onStatus: ((String) -> Void)?
    var onDevices: (([(id: UUID, name: String)]) -> Void)?
    var onButton: ((String) -> Void)?
    var isActive: Bool { manager != nil }

    func start() {
        guard manager == nil else { return }
        manager = CBCentralManager(delegate: self, queue: .main)
        onStatus?("正在启动蓝牙…")
        scheduleTimeout(after: 10) { $0.stop("蓝牙启动超时，请重试。") }
    }

    func stop(_ message: String = "未连接手把模拟器") {
        timeout?.cancel()
        timeout = nil
        if manager?.isScanning == true { manager?.stopScan() }
        if let peripheral, manager?.state == .poweredOn {
            manager?.cancelPeripheralConnection(peripheral)
        }
        peripheral?.delegate = nil
        peripheral = nil
        manager?.delegate = nil
        manager = nil
        discovered.removeAll()
        onDevices?([])
        onStatus?(message)
    }

    func connect(to id: UUID) {
        guard let manager, manager.state == .poweredOn,
              peripheral == nil, let selected = discovered[id] else { return }
        peripheral = selected.device
        selected.device.delegate = self
        discovered.removeAll()
        onDevices?([])
        onStatus?("正在连接 \(selected.name)…")
        manager.connect(selected.device, options: nil)
        scheduleTimeout(after: 12) { $0.stop("连接或订阅超时，请确认模拟器仍在广播。") }
    }

    private func scheduleTimeout(after seconds: TimeInterval, perform action: @escaping (BLEHandlebarClient) -> Void) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            if let self { action(self) }
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func finishScan() {
        manager?.stopScan()
        switch discovered.count {
        case 0:
            stop("未找到手把模拟器，请确认 Windows 已开启 BLE 广播。")
        case 1:
            if let id = discovered.keys.first { connect(to: id) }
        default:
            onStatus?("找到多个手把模拟器，请选择。")
            let devices = discovered.map { (id: $0.key, name: $0.value.name) }
            onDevices?(devices.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) })
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager else { return }
        switch central.state {
        case .poweredOn:
            onStatus?("正在搜索手把模拟器…")
            central.scanForPeripherals(withServices: [serviceID], options: nil)
            scheduleTimeout(after: 3) { $0.finishScan() }
        case .poweredOff:
            stop("请开启手机蓝牙后重试。")
        case .unauthorized:
            stop("请在系统设置中允许 App 使用蓝牙。")
        case .unsupported:
            stop("此设备不支持 BLE。")
        case .unknown:
            onStatus?("正在等待蓝牙就绪…")
            scheduleTimeout(after: 10) { $0.stop("蓝牙尚未就绪，请重试。") }
        case .resetting:
            stop("手机蓝牙正在重置，请稍后重新连接。")
        @unknown default:
            stop("蓝牙状态不可用，请重试。")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover device: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager, central.isScanning else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? device.name ?? "手把模拟器"
        discovered[device.identifier] = (device, name)
    }

    func centralManager(_ central: CBCentralManager, didConnect device: CBPeripheral) {
        guard central === manager, device === peripheral else { return }
        device.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        guard central === manager, device === peripheral else { return }
        stop("连接手把模拟器失败，请重试。")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        guard central === manager, device === peripheral else { return }
        stop("手把模拟器已断开，请重新连接。")
    }

    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        guard device === peripheral else { return }
        guard error == nil, let service = device.services?.first(where: { $0.uuid == serviceID }) else {
            stop("未找到手把模拟服务。")
            return
        }
        device.discoverCharacteristics([buttonID], for: service)
    }

    func peripheral(_ device: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard device === peripheral, invalidatedServices.contains(where: { $0.uuid == serviceID }) else { return }
        stop("手把模拟服务已关闭，请重新连接。")
    }

    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard device === peripheral, service.uuid == serviceID else { return }
        guard error == nil, let button = service.characteristics?.first(where: { $0.uuid == buttonID }),
              button.properties.contains(.notify) else {
            stop("未找到支持通知的手把按键特征。")
            return
        }
        device.setNotifyValue(true, for: button)
    }

    func peripheral(_ device: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral, characteristic.uuid == buttonID else { return }
        guard error == nil, characteristic.isNotifying else {
            stop("手把按键订阅失败，请重新连接。")
            return
        }
        timeout?.cancel()
        timeout = nil
        onStatus?("已连接，可以接收按键")
    }

    func peripheral(_ device: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral, characteristic.uuid == buttonID, characteristic.isNotifying,
              error == nil, let data = characteristic.value, data.count == 3 else { return }
        // 前两字节为小端键码，第三字节为按键类型。
        let bytes = Array(data)
        let code = Int(bytes[0]) | (Int(bytes[1]) << 8)
        let name: String
        switch code {
        case 4357: name = "上"
        case 4358: name = "下"
        case 4224: name = "返回"
        case 4359: name = "确认"
        default: return
        }
        let type = bytes[2]
        guard type == 2 || type == 4 else { return }
        onButton?("\(name) · \(type == 2 ? "短按" : "长按")（code=\(code)，type=\(type)）")
    }
}
