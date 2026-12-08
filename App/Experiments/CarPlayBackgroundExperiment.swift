import Foundation
import CoreBluetooth
import UIKit

/// 无外设实验：保留蓝牙管理器，观察实时活动与真实广播回调，不创建虚假事件。
final class CarPlayBackgroundExperiment: NSObject, CBCentralManagerDelegate {
    private let live = CarPlayLiveActivityController()
    private var manager: CBCentralManager?
    private var active = false
    private var advertisements: UInt64 = 0
    private var lastAdvertisementLog = -Double.infinity
    private var bluetooth = "蓝牙未启动"
    private var phase = "正在连接 CarPlay"
    private var instrument = "仪表未连接"
    private var music = "播放状态未知"
    var onLog: ((String) -> Void)?

    override init() {
        super.init()
        live.onLog = { [weak self] in self?.onLog?($0) }
        live.onStateChanged = { [weak self] _ in self?.syncScan() }
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        stop()
        active = true; advertisements = 0; lastAdvertisementLog = -Double.infinity
        phase = "正在连接 CarPlay"; music = "播放状态未知"; bluetooth = "蓝牙准备中"
        // 先实例化 CBManager，再在同一前台操作中申请实时活动。
        manager = CBCentralManager(delegate: self, queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: false])
        updatePresentation(); live.start()
        onLog?("BLE＋实时活动无外设实验已开始；仅扫描、不连接设备，不记录设备名称、标识或广播内容。")
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        if active { onLog?("BLE＋实时活动实验结束：\(diagnosticSummary)") }
        active = false
        if manager?.isScanning == true { manager?.stopScan() }
        manager?.delegate = nil; manager = nil
        live.stop(); bluetooth = "蓝牙实验已停止"
    }

    func update(phase: String, instrument: String, music: String) {
        self.phase = phase; self.instrument = instrument; self.music = music
        updatePresentation()
    }

    var diagnosticSummary: String {
        "实时活动=\(live.isActive) BLE实验=\(active) 扫描=\(manager?.isScanning == true) 广播回调=\(advertisements) 蓝牙状态=\(manager?.state.rawValue ?? -1)"
    }

    private func updatePresentation() {
        live.update(phase: phase, instrument: instrument, music: music, bluetooth: bluetooth)
    }

    private func syncScan() {
        guard let manager else { return }
        guard active, live.isActive, manager.state == .poweredOn else {
            if manager.isScanning { manager.stopScan() }
            return
        }
        if #available(iOS 26.0, *) {
            if !manager.isScanning {
                manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
                bluetooth = "蓝牙扫描实验中"
                onLog?("iOS 26＋实时活动蓝牙扫描实验已启动；后台 TCP 与视频能否保持仍待实测。")
            }
        } else {
            bluetooth = "此系统不支持蓝牙增强实验"
            onLog?("当前系统低于 iOS 26，仅展示实时活动；不启动无服务过滤的后台扫描。")
        }
        updatePresentation()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard active, central === manager else { return }
        switch central.state {
        case .poweredOn: bluetooth = "蓝牙已开启"
        case .poweredOff: bluetooth = "蓝牙已关闭"
        case .unauthorized: bluetooth = "蓝牙未获授权"
        case .unsupported: bluetooth = "蓝牙不可用"
        default: bluetooth = "蓝牙准备中"
        }
        onLog?("蓝牙实验状态：\(central.state.rawValue)；\(diagnosticSummary)")
        syncScan(); updatePresentation()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard active, central === manager else { return }
        advertisements &+= 1
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAdvertisementLog >= 30 else { return }
        lastAdvertisementLog = now
        onLog?("BLE 实际广播回调 uptime=\(now) app=\(UIApplication.shared.applicationState.rawValue) 累计=\(advertisements)；不保存广播或设备身份。")
    }
}
