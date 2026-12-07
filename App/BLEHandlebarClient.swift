import CoreBluetooth
import Foundation

/// 在实验页查找 Windows 手把模拟器并订阅按键通知。
final class BLEHandlebarClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private struct Candidate {
        let device: CBPeripheral
        let name: String?
        let signal: Int
        let matchesService: Bool

        var displayName: String { name ?? "未命名设备" }
    }

    private let serviceID = CBUUID(string: "075FAE15-B35C-44EE-82AA-144D477E4B8D")
    private let buttonID = CBUUID(string: "D0B7F263-8B10-49F0-8001-29C05E95EDCE")
    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var discovered: [UUID: Candidate] = [:]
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
        onStatus?("正在连接 \(selected.displayName)…")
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
        let matches = discovered.values.filter(\.matchesService)
        DiagnosticFileLog.shared.append("[BLE 手把] 扫描结束：可连接设备 \(discovered.count) 台，匹配手把服务 \(matches.count) 台。")
        if let match = matches.first, matches.count == 1 {
            connect(to: match.device.identifier)
        } else if !matches.isEmpty {
            onStatus?("找到多个手把模拟器，请选择。")
            showDevices(matches)
        } else if !discovered.isEmpty {
            onStatus?("未发现标为手把模拟器的广播。请在下方选择 Windows 电脑，连接后将核对手把服务。")
            showDevices(Array(discovered.values))
        } else {
            stop("没有发现可连接的 BLE 广播。请将手机靠近电脑，重新开启 Windows BLE 广播后重试。")
        }
    }

    private func showDevices(_ candidates: [Candidate]) {
        let sorted = candidates.sorted { left, right in
            if (left.name == nil) != (right.name == nil) { return left.name != nil }
            if left.signal != right.signal { return left.signal > right.signal }
            return (left.displayName, left.device.identifier.uuidString) < (right.displayName, right.device.identifier.uuidString)
        }
        onDevices?(sorted.map { (id: $0.device.identifier, name: $0.displayName) })
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager else { return }
        switch central.state {
        case .poweredOn:
            onStatus?("正在搜索手把模拟器…")
            for device in central.retrieveConnectedPeripherals(withServices: [serviceID]) {
                discovered[device.identifier] = Candidate(device: device, name: device.name, signal: Int.min, matchesService: true)
            }
            // 部分广播只在扫描响应中提供服务信息，前台扫描接收全部候选后再核对。
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            scheduleTimeout(after: 10) { $0.finishScan() }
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
        guard (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue != false else { return }
        let previous = discovered[device.identifier]
        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let overflowServices = advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []
        let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        let matchesService = advertisedServices.contains(serviceID) || overflowServices.contains(serviceID)
            || serviceData?[serviceID] != nil || previous?.matchesService == true
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? device.name ?? previous?.name
        let signal = RSSI.intValue == 127 ? (previous?.signal ?? Int.min) : RSSI.intValue
        discovered[device.identifier] = Candidate(device: device, name: name, signal: signal, matchesService: matchesService)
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
            stop(error == nil ? "该设备没有手把模拟服务，请重新连接并选择 Windows 电脑。"
                             : "读取手把模拟服务失败，请重新连接。")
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
