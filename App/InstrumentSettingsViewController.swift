import UIKit
import AVFoundation
import AVKit

/// 与 iPhone 设置一致的系统分组表单；连接页和设置页写入同一份配置。
final class InstrumentSettingsViewController: UITableViewController, UITextFieldDelegate {
    enum Purpose { case settings, connect }
    private enum Section: Int, CaseIterable {
        case network, instrument, automatic, carPlay, background, weather, experiments, about
        var title: String {
            switch self {
            case .network: return "网络设置"
            case .instrument: return "仪表连接"
            case .automatic: return "自动连接"
            case .carPlay: return "CarPlay"
            case .background: return "后台保活"
            case .weather: return "天气"
            case .experiments: return "仪表画质实验"
            case .about: return "关于"
            }
        }
    }
    private let purpose: Purpose
    private var draft: InstrumentSettings
    private let ssid = UITextField()
    private let password = UITextField()
    private let host = UITextField()
    private let channel = UITextField()
    private let carPlayPort = UITextField()
    private let audioRoutePicker = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    private let background = UISwitch()
    private let liveActivity = UISwitch()
    private let silentAudio = UISwitch()
    private let residentSilentAudio = UISwitch()
    // 暂时隐藏实时活动＋BLE 行，保留控件、配置和实现。
    private let visibleBackgroundRows = [0, 2, 3]
    private let autoConnect = UISwitch()
    private let autoStart = UISwitch()
    private let autoStop = UISwitch()
    private let diagnosticLogging = UISwitch()
    private let videoDither = UISwitch()
    private let squareCarPlay = UISwitch()
    private let drivingSide = UISegmentedControl(items: ["左舵", "右舵"])
    private var routeObserver: NSObjectProtocol?
    private var resolutionObserver: NSObjectProtocol?
    var onSaved: ((InstrumentSettings) -> Void)?
    var onConnect: ((InstrumentSettings) -> Void)?

    init(settings: InstrumentSettings, purpose: Purpose) {
        draft = settings; self.purpose = purpose
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = purpose == .settings ? "设置" : "连接仪表"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: purpose == .settings ? "完成" : "连接", style: .done, target: self, action: #selector(save))
        ssid.text = draft.ssid; password.text = draft.password; host.text = draft.host; channel.text = String(draft.wifiChannel)
        ssid.placeholder = "输入 Wi-Fi 名称"; password.placeholder = "开放网络可留空"
        host.placeholder = "留空自动发现仪表"
        for field in [ssid, password, host, channel] {
            field.font = .preferredFont(forTextStyle: .body); field.textAlignment = .right
            field.autocorrectionType = .no; field.autocapitalizationType = .none
            field.clearButtonMode = .whileEditing; field.delegate = self
            field.accessibilityLabel = field === ssid ? "Wi-Fi 名称" : field === password ? "Wi-Fi 密码" : field === host ? "仪表 IP 地址" : "Wi-Fi 信道"
        }
        password.isSecureTextEntry = true; host.keyboardType = .decimalPad; channel.keyboardType = .numberPad
        channel.placeholder = "36"
        carPlayPort.text = String(draft.carPlayPort); carPlayPort.placeholder = "7000"
        carPlayPort.keyboardType = .numberPad; carPlayPort.textAlignment = .right
        carPlayPort.font = .preferredFont(forTextStyle: .body)
        carPlayPort.accessibilityLabel = "CarPlay 控制端口"
        carPlayPort.frame = CGRect(x: 0, y: 0, width: 110, height: 32)

        ssid.returnKeyType = .next; password.returnKeyType = .next
        ssid.addTarget(self, action: #selector(networkEditingEnded), for: .editingDidEnd)
        password.addTarget(self, action: #selector(passwordEdited), for: .editingChanged)
        diagnosticLogging.isOn = DiagnosticFileLog.shared.isEnabled
        videoDither.isOn = draft.videoExperiment.dither
        videoDither.accessibilityLabel = "轻微抖动（改善渐变色阶）"
        diagnosticLogging.accessibilityLabel = "诊断日志"
        diagnosticLogging.addTarget(self, action: #selector(diagnosticLoggingChanged), for: .valueChanged)
        background.isOn = draft.keepBackground
        liveActivity.isOn = draft.liveActivityKeepAlive; silentAudio.isOn = draft.silentAudioKeepAlive
        liveActivity.accessibilityLabel = "实时活动与 BLE 保活"
        silentAudio.accessibilityLabel = "静音音频保活"
        residentSilentAudio.isOn = draft.silentAudioKeepAlive && draft.residentSilentAudioKeepAlive
        residentSilentAudio.isEnabled = silentAudio.isOn
        residentSilentAudio.accessibilityLabel = "静音音频保活常驻"
        silentAudio.addTarget(self, action: #selector(silentAudioChanged), for: .valueChanged)
        autoConnect.isOn = draft.autoConnectInstrument; autoStart.isOn = draft.autoStartCarPlay
        autoConnect.accessibilityLabel = "打开 App 自动连接仪表"
        autoStart.accessibilityLabel = "连接仪表后自动开启 CarPlay"
        autoStop.isOn = draft.autoStopCarPlayOnDisconnect
        autoStop.accessibilityLabel = "仪表断开后自动停止 CarPlay"
        squareCarPlay.isOn = draft.squareCarPlay; squareCarPlay.accessibilityLabel = "CarPlay 方角画面"
        drivingSide.selectedSegmentIndex = draft.rightHandDrive ? 1 : 0
        drivingSide.accessibilityLabel = "CarPlay 驾驶位置"
        audioRoutePicker.prioritizesVideoDevices = false
        audioRoutePicker.tintColor = .systemBlue
        audioRoutePicker.activeTintColor = .systemBlue
        audioRoutePicker.accessibilityLabel = "选择音频输出设备"
        tableView.keyboardDismissMode = .interactive
        tableView.rowHeight = UITableView.automaticDimension; tableView.estimatedRowHeight = 52
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.purpose == .settings else { return }
            self.tableView.reloadRows(at: [IndexPath(row: 1, section: Section.carPlay.rawValue)], with: .none)
        }
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateResolutionDisplay()
        if resolutionObserver == nil {
            resolutionObserver = NotificationCenter.default.addObserver(forName: InstrumentSettings.resolutionChanged, object: nil, queue: .main) { [weak self] _ in
                self?.updateResolutionDisplay()
            }
        }
    }
    private func updateResolutionDisplay() {
        draft.resolution = InstrumentSettings.lastConnectedResolution ?? .haojueInstrument
        if purpose == .settings {
            tableView.reloadRows(at: [IndexPath(row: 3, section: Section.carPlay.rawValue)], with: .none)
        }
    }
    deinit {
        if let resolutionObserver { NotificationCenter.default.removeObserver(resolutionObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }
    // 两个入口共用网络分组；连接页另外显示仪表 IP 和连接操作。
    override func numberOfSections(in tableView: UITableView) -> Int { purpose == .settings ? Section.allCases.count : 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == Section.network.rawValue { return 3 }
        if section == Section.instrument.rawValue { return 1 }
        guard purpose == .settings, let group = Section(rawValue: section) else { return 1 }
        switch group {
        case .network: return 3
        case .instrument: return 1
        case .automatic: return 3
        case .carPlay: return 6
        case .background: return visibleBackgroundRows.count
        case .weather: return 2
        case .experiments: return 5
        case .about: return 2
        }
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if purpose == .connect && section == 2 { return nil }
        return Section(rawValue: section)?.title
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard purpose == .settings, section == Section.experiments.rawValue else { return nil }
        return "点完成保存，重新连接仪表后生效。每次只调整一项，用同一画面对比。自动矩阵配合指定范围时使用 BT.709；指定矩阵配合自动范围时使用视频范围。6 Mbps 可能超出仪表承受能力；轻微抖动可能增加颗粒感。"
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let section = Section(rawValue: indexPath.section)
        let detail = purpose == .settings && ((section == .carPlay && [0,1,3].contains(indexPath.row)) || section == .weather || section == .about || section == .experiments)
        let cell = UITableViewCell(style: detail ? .value1 : .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if section == .network || section == .instrument {
            let fields = section == .network ? [ssid, password, channel] : [host]
            let titles = section == .network ? ["Wi-Fi 名称", "密码", "Wi-Fi 信道"] : ["仪表 IP 地址"]
            let title = UILabel(); title.font = .preferredFont(forTextStyle: .body)
            title.text = titles[indexPath.row]
            title.setContentHuggingPriority(.required, for: .horizontal)
            title.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [title, fields[indexPath.row]]); row.spacing = 16; row.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(row)
            NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                row.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 13), row.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -13),
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: 26)])
        } else if purpose == .connect {
            cell.textLabel?.text = "连接仪表"; cell.textLabel?.textColor = .systemBlue
            cell.textLabel?.textAlignment = .center; cell.selectionStyle = .default
        } else if section == .automatic {
            cell.textLabel?.text = ["打开 App 自动连接仪表", "连接仪表后自动开启 CarPlay", "仪表断开后自动停止 CarPlay"][indexPath.row]
            cell.textLabel?.numberOfLines = 0; cell.accessoryView = [autoConnect, autoStart, autoStop][indexPath.row]
        } else if section == .carPlay {
            switch indexPath.row {
            case 0: cell.textLabel?.text = "声音输出"; cell.detailTextLabel?.text = "本机输出（iPhone）"
            case 1:
                cell.textLabel?.text = "当前实际输出"; cell.detailTextLabel?.text = currentAudioOutput()
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
                cell.accessoryView = audioRoutePicker
                cell.detailTextLabel?.textColor = .systemBlue
                cell.detailTextLabel?.isUserInteractionEnabled = true
                cell.detailTextLabel?.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showAudioOutputPicker)))
                cell.detailTextLabel?.accessibilityTraits = .button
                cell.detailTextLabel?.accessibilityLabel = "选择音频输出，当前" + currentAudioOutput()
            case 2: cell.textLabel?.text = "左右舵"; cell.accessoryView = drivingSide
            case 3:
                cell.textLabel?.text = "仪表分辨率"
                cell.detailTextLabel?.text = InstrumentSettings.lastConnectedResolution?.title ?? "未连接（默认 800 × 384）"
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            case 4: cell.textLabel?.text = "方角画面"; cell.accessoryView = squareCarPlay
            default: cell.textLabel?.text = "CarPlay 控制端口"; cell.accessoryView = carPlayPort
            }
        } else if section == .background {
            let row = visibleBackgroundRows[indexPath.row]
            cell.textLabel?.text = ["允许后台连接", "实时活动＋BLE 保活", "静音音频保活", "静音音频保活常驻"][row]
            cell.accessoryView = [background, liveActivity, silentAudio, residentSilentAudio][row]
        } else if section == .weather {
            if indexPath.row == 0 {
                cell.textLabel?.text = "天气缓存时间"; cell.detailTextLabel?.text = "\(draft.weatherCacheMinutes) 分钟"
            } else {
                cell.textLabel?.text = "天气数据来源"; cell.detailTextLabel?.text = "Open-Meteo · CC BY 4.0"
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            }
            cell.accessoryType = .disclosureIndicator; cell.selectionStyle = .default
        } else if section == .experiments {
            cell.textLabel?.text = ["输出码率", "色彩转换", "亮度范围", "轻微抖动", "恢复默认画质配置"][indexPath.row]
            switch indexPath.row {
            case 0: cell.detailTextLabel?.text = draft.videoExperiment.bitrate.title
            case 1: cell.detailTextLabel?.text = draft.videoExperiment.matrix.title
            case 2: cell.detailTextLabel?.text = draft.videoExperiment.range.title
            case 3: cell.accessoryView = videoDither
            default: cell.textLabel?.textColor = .systemBlue
            }
            if indexPath.row != 3 {
                cell.selectionStyle = .default
                if indexPath.row < 3 { cell.accessoryType = .disclosureIndicator }
            }
            cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
        } else if section == .about && indexPath.row == 0 {
            cell.textLabel?.text = "诊断日志"; cell.accessoryView = diagnosticLogging
        } else {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
            cell.textLabel?.text = "当前版本"; cell.detailTextLabel?.text = "\(version)（\(build)）"
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if purpose == .connect { if indexPath.section == 2 { save() }; return }
        if indexPath.section == Section.experiments.rawValue {
            chooseVideoExperiment(row: indexPath.row)
            return
        }
        if indexPath.section == Section.weather.rawValue {
            if indexPath.row == 0 { chooseWeatherCache() }
            else if let url = URL(string: "https://open-meteo.com/") { UIApplication.shared.open(url) }
        }
    }
    /// 右侧设备值点击转交系统路由按钮；左侧标题不响应。
    @objc private func showAudioOutputPicker() {
        view.endEditing(true)
        audioRoutePicker.layoutIfNeeded()
        if let button = audioRoutePicker.subviews.compactMap({ $0 as? UIButton }).first,
           button.isEnabled {
            button.sendActions(for: .touchUpInside)
        } else {
            RuntimeDiagnostics.shared.record("系统音频路由按钮未就绪，请点击当前实际输出右侧的系统选择按钮。")
        }
    }
    private func chooseWeatherCache() {
        let alert = UIAlertController(title: "天气缓存时间", message: nil, preferredStyle: .actionSheet)
        for minutes in InstrumentSettings.weatherCacheOptions {
            alert.addAction(UIAlertAction(title: "\(minutes) 分钟", style: .default) { [weak self] _ in
                self?.draft.weatherCacheMinutes = minutes
                self?.tableView.reloadSections(IndexSet(integer: Section.weather.rawValue), with: .none)
            })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = tableView.cellForRow(at: IndexPath(row: 0, section: Section.weather.rawValue)) ?? view
            popover.sourceRect = popover.sourceView?.bounds ?? .zero
        }
        present(alert, animated: true)
    }

    /// 实验选项只修改当前表单，完成时保存；恢复默认不重置网络或保活设置。
    private func chooseVideoExperiment(row: Int) {
        if row == 4 {
            draft.videoExperiment = .defaults; videoDither.isOn = false
            tableView.reloadSections(IndexSet(integer: Section.experiments.rawValue), with: .none)
            return
        }
        guard row < 3 else { return }
        let title = ["输出码率", "色彩转换", "亮度范围"][row]
        let alert = UIAlertController(title: title, message: "保存后重新连接仪表生效", preferredStyle: .actionSheet)
        func add(_ title: String, change: @escaping (inout InstrumentVideoExperiment) -> Void) {
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self else { return }
                change(&self.draft.videoExperiment)
                self.tableView.reloadSections(IndexSet(integer: Section.experiments.rawValue), with: .none)
            })
        }
        switch row {
        case 0: for value in InstrumentVideoExperiment.Bitrate.allCases { add(value.title) { $0.bitrate = value } }
        case 1: for value in InstrumentVideoExperiment.Matrix.allCases { add(value.title) { $0.matrix = value } }
        default: for value in InstrumentVideoExperiment.Range.allCases { add(value.title) { $0.range = value } }
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = tableView.cellForRow(at: IndexPath(row: row, section: Section.experiments.rawValue)) ?? view
            popover.sourceRect = popover.sourceView?.bounds ?? .zero
        }
        present(alert, animated: true)
    }
    private func currentAudioOutput() -> String {
        let names = AVAudioSession.sharedInstance().currentRoute.outputs.map { port -> String in
            switch port.portType {
            case .builtInSpeaker: return "扬声器"
            case .builtInReceiver: return "听筒"
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE: return "蓝牙"
            case .carAudio: return "CarPlay"
            case .headphones: return "有线耳机"
            case .airPlay: return "AirPlay"
            default: return "其他设备"
            }
        }
        return names.isEmpty ? "未激活" : names.joined(separator: "、")
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === ssid { password.becomeFirstResponder() }
        else if textField === password { channel.becomeFirstResponder() }
        else { textField.resignFirstResponder() }
        return true
    }
    /// 诊断开关即时保存，不依赖网络配置校验或“完成”操作。
    @objc private func diagnosticLoggingChanged() {
        DiagnosticFileLog.shared.isEnabled = diagnosticLogging.isOn
        if diagnosticLogging.isOn { RuntimeDiagnostics.shared.record("诊断日志已开启。") }
    }
    @objc private func silentAudioChanged() {
        residentSilentAudio.isEnabled = silentAudio.isOn
        if !silentAudio.isOn { residentSilentAudio.isOn = false }
    }
    @objc private func passwordEdited() { draft.password = password.text ?? "" }
    @objc private func networkEditingEnded() {
        let name = ssid.text ?? ""
        guard name != draft.ssid else { return }
        draft.ssid = name
        do { password.text = try WiFiCredentials.password(for: name) ?? "" }
        catch { password.text = ""; showMessage("无法读取已保存的密码，请重新输入。") }
    }
    private func current() throws -> InstrumentSettings {
        var value = draft
        value.ssid = ssid.text ?? ""; value.password = password.text ?? ""; value.host = host.text ?? ""
        guard let number = Int((channel.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)), (1...196).contains(number) else {
            throw ConfigurationError("Wi-Fi 信道必须是 1～196 的整数。")
        }
        value.wifiChannel = UInt8(number)
        guard let portNumber = UInt16((carPlayPort.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)), portNumber > 0 else {
            throw ConfigurationError("CarPlay 控制端口必须是 1～65535 的整数。")
        }
        value.carPlayPort = portNumber
        value.keepBackground = background.isOn; value.passwordIsKnown = true
        value.liveActivityKeepAlive = liveActivity.isOn; value.silentAudioKeepAlive = silentAudio.isOn
        value.residentSilentAudioKeepAlive = silentAudio.isOn && residentSilentAudio.isOn
        value.autoConnectInstrument = autoConnect.isOn; value.autoStartCarPlay = autoStart.isOn
        value.autoStopCarPlayOnDisconnect = autoStop.isOn
        value.squareCarPlay = squareCarPlay.isOn
        value.rightHandDrive = drivingSide.selectedSegmentIndex == 1
        value.videoExperiment.dither = videoDither.isOn
        return value
    }
    @objc private func save() {
        view.endEditing(true)
        do {
            let value = try current().save(requireInstrument: purpose == .connect)
            onSaved?(value)
            let callback = onConnect, shouldConnect = purpose == .connect
            dismiss(animated: true) { if shouldConnect { callback?(value) } }
        } catch { showMessage(error.localizedDescription) }
    }
    @objc private func cancel() { dismiss(animated: true) }
    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default)); present(alert, animated: true)
    }
}
