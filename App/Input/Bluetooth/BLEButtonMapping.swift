import CoreBluetooth
import UIKit

/// 当前允许触发映射的输入来源。
enum ButtonMappingDevice: String, CaseIterable {
    case media, bluetooth

    private static let key = "dashCastButtonMappingDevice"

    static var current: Self {
        return UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .media
    }

    var title: String {
        return self == .media ? "媒体按键" : "蓝牙外设"
    }

    @MainActor
    func activate() throws {
        guard self != Self.current else { return }
        let listener = DashCastAutomationAccess.buttonListener
        if self == .bluetooth {
            try listener.disableMediaListening()
        }
        UserDefaults.standard.set(rawValue, forKey: Self.key)
        listener.restoreVolumeListeningPreference()
        if self == .bluetooth {
            BLEButtonMapping.shared.restoreConnection()
        } else {
            BLEButtonMapping.shared.disconnect()
        }
    }
}

/// 在设备之间切换连接，保存每台设备的服务、特征和键值映射。
@MainActor
final class BLEButtonMapping: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    struct Feature: Codable, Hashable {
        let service: String
        let characteristic: String

        var key: String { return service + "/" + characteristic }
    }

    private struct Profile: Codable {
        var name: String
        var feature: Feature?
        var bindings: [String: [CarPlayButtonAction: Data]] = [:]
        var themeBindings: [String: [ThemeButtonReference: Data]]?
    }

    static let shared = BLEButtonMapping()
    private static let profilesKey = "dashCastBLEButtonProfiles"
    private static let selectedKey = "dashCastBLEButtonDevice"
    private static let simulator = Feature(service: "075FAE15-B35C-44EE-82AA-144D477E4B8D",
                                           characteristic: "D0B7F263-8B10-49F0-8001-29C05E95EDCE")
    static let changed = Notification.Name("DashCastBLEButtonMappingChanged")
    static let actions = CarPlayButtonAction.allCases.filter { $0.eventCommands != nil || $0 == .cycleSecondaryScreen }

    private var manager: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var candidates: [UUID: (CBPeripheral, String)] = [:]
    private var characteristics: [Feature: CBCharacteristic] = [:]
    private var pendingServices = Set<ObjectIdentifier>()
    private var activeCharacteristic: CBCharacteristic?
    private var scanTimeout: DispatchWorkItem?
    private var profiles = UserDefaults.standard.data(forKey: BLEButtonMapping.profilesKey).flatMap {
        try? JSONDecoder().decode([UUID: Profile].self, from: $0)
    } ?? [:]
    private var selected = UserDefaults.standard.string(forKey: BLEButtonMapping.selectedKey).flatMap(UUID.init(uuidString:))

    private(set) var status = "未连接"
    private(set) var isSearching = false
    private(set) var searchStatus: String?
    private weak var captureOwner: AnyObject?
    private var onCapture: ((Data) -> Void)?

    var deviceName: String? { return selected.flatMap { profiles[$0]?.name } }
    var isConnected: Bool { return peripheral?.state == .connected }
    var selectedDeviceID: UUID? { return selected }
    var feature: Feature? { return selected.flatMap { profiles[$0]?.feature } }
    var deviceList: [(id: UUID, name: String)] {
        return candidates.map { (id: $0.key, name: $0.value.1) }
            .sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }
    var features: [Feature] { return characteristics.keys.sorted { $0.key < $1.key } }
    var bindings: [CarPlayButtonAction: Data] {
        guard let selected, let feature else { return [:] }
        return profiles[selected]?.bindings[feature.key] ?? [:]
    }
    var themeBindings: [ThemeButtonReference: Data] {
        guard let selected, let feature else { return [:] }
        return profiles[selected]?.themeBindings?[feature.key] ?? [:]
    }

    func value(for target: CarPlayButtonTarget) -> Data? {
        switch target {
        case .standard(let action): return bindings[action]
        case .theme(let action): return themeBindings[action]
        }
    }

    func startCapture(owner: AnyObject, onCapture: @escaping (Data) -> Void) {
        captureOwner = owner
        self.onCapture = onCapture
    }

    func stopCapture(owner: AnyObject) {
        guard captureOwner === owner else { return }
        captureOwner = nil
        onCapture = nil
    }

    func scan() {
        stopScanning()
        candidates.removeAll()
        isSearching = true
        searchStatus = "正在启动蓝牙…"
        if let manager {
            centralManagerDidUpdateState(manager)
        } else {
            manager = CBCentralManager(delegate: self, queue: .main)
        }
        publish()
    }

    func stopScanning() {
        scanTimeout?.cancel()
        scanTimeout = nil
        if manager?.isScanning == true { manager?.stopScan() }
        isSearching = false
    }

    func restoreConnection() {
        guard selected != nil, manager == nil else { return }
        status = "正在启动蓝牙…"
        manager = CBCentralManager(delegate: self, queue: .main)
        publish()
    }

    func disconnect() {
        stopScanning()
        if let peripheral { manager?.cancelPeripheralConnection(peripheral) }
        peripheral?.delegate = nil
        manager?.delegate = nil
        manager = nil
        peripheral = nil
        candidates.removeAll()
        clearSubscription()
        status = "未连接"
        searchStatus = nil
        publish()
    }

    func connect(to id: UUID) -> Bool {
        guard let manager, manager.state == .poweredOn, let (device, name) = candidates[id] else { return false }
        if let previous = peripheral {
            if previous.identifier == id, previous.state == .connected || previous.state == .connecting { return true }
            if previous !== device {
                previous.delegate = nil
                peripheral = nil
                manager.cancelPeripheralConnection(previous)
            }
        }
        clearSubscription()
        selected = id
        var profile = profiles[id] ?? Profile(name: name)
        profile.name = name
        profiles[id] = profile
        saveProfiles()
        UserDefaults.standard.set(id.uuidString, forKey: Self.selectedKey)
        connect(device, using: manager)
        return true
    }

    func selectFeature(_ feature: Feature) {
        guard let selected, let characteristic = characteristics[feature] else { return }
        if activeCharacteristic === characteristic, characteristic.isNotifying { return }
        let previous = activeCharacteristic
        profiles[selected]?.feature = feature
        saveProfiles()
        activeCharacteristic = characteristic
        if let previous, previous !== characteristic { peripheral?.setNotifyValue(false, for: previous) }
        status = "正在订阅按键特征…"
        peripheral?.setNotifyValue(true, for: characteristic)
        publish()
    }

    func assign(_ value: Data?, to action: CarPlayButtonAction) throws {
        guard let selected, let feature else { throw ConfigurationError("请先选择按键特征。") }
        var bindings = self.bindings
        if let value, let conflict = bindings.first(where: { $0.key != action && $0.value == value }) {
            throw ConfigurationError("这个键值已绑定「\(conflict.key.title)」。")
        }
        if let value, themeBindings.values.contains(value) {
            throw ConfigurationError("这个键值已绑定主题操作。")
        }
        bindings[action] = value
        profiles[selected]?.bindings[feature.key] = bindings
        saveProfiles()
        publish()
    }

    func assignTarget(_ value: Data?, to target: CarPlayButtonTarget) throws {
        switch target {
        case .standard(let action): try assign(value, to: action)
        case .theme(let action):
            guard let selected, let feature, var profile = profiles[selected] else {
                throw ConfigurationError("请先选择按键特征。")
            }
            if let value, bindings.values.contains(value) || themeBindings.contains(where: {
                $0.key != action && $0.key.themeID == action.themeID && $0.value == value
            }) {
                throw ConfigurationError("这个键值已绑定其他操作。")
            }
            var byFeature = profile.themeBindings ?? [:]
            var values = byFeature[feature.key] ?? [:]
            values[action] = value
            byFeature[feature.key] = values
            profile.themeBindings = byFeature
            profiles[selected] = profile
            saveProfiles()
            publish()
        }
    }

    private func connect(_ device: CBPeripheral, using central: CBCentralManager) {
        peripheral = device
        device.delegate = self
        if device.state == .connected {
            status = "正在读取按键特征…"
            device.discoverServices(nil)
        } else {
            status = "正在连接 \(deviceName ?? "蓝牙外设")…"
            central.connect(device, options: nil)
        }
        publish()
    }

    private func beginDiscovery(using central: CBCentralManager) {
        searchStatus = "正在搜索蓝牙外设…"
        for device in central.retrieveConnectedPeripherals(withServices: [CBUUID(string: Self.simulator.service)]) {
            candidates[device.identifier] = (device, device.name ?? "蓝牙手把")
        }
        if let peripheral, isConnected {
            candidates[peripheral.identifier] = (peripheral, deviceName ?? peripheral.name ?? "未命名设备")
        }
        central.scanForPeripherals(withServices: nil)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isSearching else { return }
            self.stopScanning()
            self.searchStatus = self.candidates.isEmpty ? "没有发现可连接的外设，下拉重新搜索。" : nil
            self.publish()
        }
        scanTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        publish()
    }

    private func clearSubscription() {
        characteristics.removeAll()
        pendingServices.removeAll()
        activeCharacteristic = nil
    }

    private func saveProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Self.profilesKey)
        }
    }

    private func publish() {
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager else { return }
        switch central.state {
        case .poweredOn:
            if isSearching {
                beginDiscovery(using: central)
            } else if let selected, let device = central.retrievePeripherals(withIdentifiers: [selected]).first {
                connect(device, using: central)
            } else {
                status = "找不到上次连接的设备，请重新搜索"
                publish()
            }
        case .poweredOff, .unauthorized, .unsupported, .resetting:
            let wasSearching = isSearching
            stopScanning()
            peripheral?.delegate = nil
            peripheral = nil
            candidates.removeAll()
            clearSubscription()
            switch central.state {
            case .poweredOff: status = "请开启手机蓝牙"
            case .unauthorized: status = "请在系统设置中允许 App 使用蓝牙"
            case .unsupported: status = "此设备不支持 BLE"
            default: status = "蓝牙正在重置…"
            }
            if wasSearching { searchStatus = status }
            publish()
        case .unknown: break
        @unknown default:
            status = "蓝牙不可用"
            if isSearching {
                stopScanning()
                searchStatus = status
            }
            publish()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover device: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager, isSearching, central.isScanning,
              (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue != false else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? device.name ?? "未命名设备"
        if candidates[device.identifier]?.1 != name {
            candidates[device.identifier] = (device, name)
            publish()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect device: CBPeripheral) {
        guard central === manager, device === peripheral else { return }
        status = "正在读取按键特征…"
        if isSearching { candidates[device.identifier] = (device, deviceName ?? device.name ?? "未命名设备") }
        device.discoverServices(nil)
        publish()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        guard central === manager, device === peripheral else { return }
        status = "连接失败，请重新搜索设备"
        publish()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        guard central === manager, device === peripheral else { return }
        clearSubscription()
        if ButtonMappingDevice.current == .bluetooth, central.state == .poweredOn {
            connect(device, using: central)
        } else {
            status = "设备已断开"
            publish()
        }
    }

    func peripheral(_ device: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard device === peripheral else { return }
        clearSubscription()
        device.discoverServices(nil)
    }

    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        guard device === peripheral else { return }
        guard error == nil, let services = device.services, !services.isEmpty else {
            status = "未发现可用的蓝牙服务"
            publish()
            return
        }
        pendingServices = Set(services.map { ObjectIdentifier($0) })
        for service in services { device.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard device === peripheral, pendingServices.remove(ObjectIdentifier(service)) != nil else { return }
        if error == nil {
            for characteristic in service.characteristics ?? [] {
                guard characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) else { continue }
                let feature = Feature(service: service.uuid.uuidString, characteristic: characteristic.uuid.uuidString)
                characteristics[feature] = characteristic
            }
        }
        guard pendingServices.isEmpty else { return }
        if let preferred = feature ?? (characteristics[Self.simulator] == nil ? nil : Self.simulator),
           characteristics[preferred] != nil {
            selectFeature(preferred)
        } else {
            status = characteristics.isEmpty ? "设备没有可订阅的特征" : "已连接，请选择按键特征"
            publish()
        }
    }

    func peripheral(_ device: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral, characteristic === activeCharacteristic else { return }
        status = error == nil && characteristic.isNotifying ? "已连接" : "订阅失败，请重新选择按键特征"
        publish()
    }

    func peripheral(_ device: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral, characteristic === activeCharacteristic, characteristic.isNotifying,
              error == nil, let value = characteristic.value, !value.isEmpty else { return }
        if captureOwner != nil, let onCapture {
            onCapture(value)
            return
        }
        guard ButtonMappingDevice.current == .bluetooth else { return }
        if let activeID = DashCastAutomationAccess.activeThemeIDForButtons,
           let target = themeBindings.first(where: { $0.key.themeID == activeID && $0.value == value })?.key {
            _ = DashCastAutomationAccess.requestThemeButton(target.key, themeID: target.themeID, source: "ble")
            return
        }
        guard let action = bindings.first(where: { $0.value == value })?.key else { return }
        if action == .cycleSecondaryScreen {
            let submitted = DashCastAutomationAccess.requestSecondaryScreenCycle { result in
                switch result {
                case .success(let source): RuntimeDiagnostics.shared.record("[蓝牙按键] 已切换副屏到「\(source)」")
                case .failure(let error): RuntimeDiagnostics.shared.record("[蓝牙按键] 切换副屏失败：\(error.localizedDescription)")
                }
            }
            if !submitted { RuntimeDiagnostics.shared.record("[蓝牙按键] 仪表未连接，未切换副屏") }
        } else if let commands = action.eventCommands {
            _ = DashCastAutomationAccess.buttonListener.onCarPlayRequest?(action.title, commands)
        }
    }
}

extension Data {
    var buttonHex: String { return map { String(format: "%02X", $0) }.joined(separator: " ") }

    init?(buttonHex: String) {
        let digits = buttonHex.filter { !$0.isWhitespace }
        guard !digits.isEmpty, digits.utf8.count <= 1024, digits.utf8.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        var index = digits.startIndex
        while index < digits.endIndex {
            guard let end = digits.index(index, offsetBy: 2, limitedBy: digits.endIndex),
                  let byte = UInt8(digits[index..<end], radix: 16) else { return nil }
            bytes.append(byte)
            index = end
        }
        self.init(bytes)
    }
}

