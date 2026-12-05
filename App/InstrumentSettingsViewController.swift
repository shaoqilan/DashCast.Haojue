import UIKit
import AVFoundation
import AVKit

/// 与 iPhone 设置一致的系统分组表单；连接页和设置页写入同一份配置。
final class InstrumentSettingsViewController: UITableViewController {
    enum Purpose { case settings, connect }
    private enum Section: Int, CaseIterable {
        case network, instrument, carPlay, pictureQuality, automatic, background, buttonMapping, about
        var title: String {
            switch self {
            case .network: return "网络设置"
            case .instrument: return "仪表设置"
            case .carPlay: return "CarPlay"
            case .pictureQuality: return "画面质量"
            case .automatic: return "自动连接"
            case .background: return "后台运行"
            case .buttonMapping: return "按键映射"
            case .about: return "关于"
            }
        }
    }
    private enum PictureQualityRow: String, CaseIterable {
        case clarity = "清晰度"
        case frameRate = "目标帧率"
        case bitrate = "编码码率"

        func detail(in quality: InstrumentVideoProfile.Quality) -> String {
            switch self {
            case .clarity: return quality.clarity.title
            case .frameRate: return quality.frameRate.title
            case .bitrate: return quality.bitrate.title
            }
        }
    }
    private enum ButtonMappingRow: Equatable {
        case action(CarPlayButtonAction), listener, volumeListening, resumePlayback, doubleClick, buttonFeedback
    }
    private var buttonMappingRows: [ButtonMappingRow] {
        return CarPlayButtonAction.allCases.map(ButtonMappingRow.action)
            + [.listener, .volumeListening, .resumePlayback, .doubleClick, .buttonFeedback]
    }
    private let purpose: Purpose
    private let embedded: Bool
    private var lastLoadedSettings: InstrumentSettings
    private lazy var audioRoutePicker = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    private var audioOutputTitle = "正在读取"
    // 暂时隐藏实时活动＋BLE 行，保留控件、配置和实现。
    private let liveActivity = UISwitch()
    private let silentAudio = UISwitch()
    private let locationKeepAlive = UISwitch()
    private var backgroundRows: [(title: String, control: UISwitch)] {
        return [("锁屏后台运行-音频", silentAudio), ("锁屏后台运行-定位", locationKeepAlive)]
    }
    private let autoConnect = UISwitch()
    private let autoStart = UISwitch()
    private let autoStop = UISwitch()
    private let diagnosticLogging = UISwitch()
    private let experiments = UISwitch()
    private let buttonListening = UISwitch()
    private let volumeListening = UISwitch()
    private let resumePlaybackAfterButtonListening = UISwitch()
    private let buttonFeedback = UISwitch()
    private let drivingSide = UISegmentedControl(items: ["左舵", "右舵"])
    private let screenCorners = UISegmentedControl(items: ["圆角", "直角"])
    private var routeObserver: AudioSessionNotificationObserver?
    private var resolutionObserver: NSObjectProtocol?
    var onSaved: ((InstrumentSettings) -> Void)?
    /// 嵌入标签栏后读取会话最新配置，避免扫码或连接表单保存后显示旧值。
    var settingsProvider: (() -> InstrumentSettings?)?
    var onConnect: ((InstrumentSettings) -> Void)?

    init(settings: InstrumentSettings, purpose: Purpose, embedded: Bool = false) {
        self.purpose = purpose; self.embedded = embedded
        lastLoadedSettings = settings
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = purpose == .settings ? "设置" : "连接仪表"
        view.backgroundColor = .systemGroupedBackground
        if !embedded {
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        }
        if purpose == .connect {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "连接", style: .done, target: self, action: #selector(connect))
        }
        diagnosticLogging.accessibilityLabel = "诊断日志"
        diagnosticLogging.onTintColor = .systemBlue
        diagnosticLogging.addTarget(self, action: #selector(diagnosticLoggingChanged), for: .valueChanged)
        experiments.accessibilityLabel = "实验功能"
        experiments.onTintColor = .systemBlue
        experiments.addTarget(self, action: #selector(experimentsChanged), for: .valueChanged)
        buttonListening.accessibilityLabel = "媒体按键"
        buttonListening.onTintColor = .systemBlue
        buttonListening.addTarget(self, action: #selector(buttonListeningChanged), for: .valueChanged)
        volumeListening.accessibilityLabel = "音量按键"
        volumeListening.onTintColor = .systemBlue
        volumeListening.addTarget(self, action: #selector(volumeListeningChanged), for: .valueChanged)
        resumePlaybackAfterButtonListening.accessibilityLabel = "恢复播放"
        buttonFeedback.accessibilityLabel = "按键提示"
        buttonFeedback.onTintColor = .systemBlue
        buttonFeedback.addTarget(self, action: #selector(buttonFeedbackChanged), for: .valueChanged)
        if purpose == .settings {
            NotificationCenter.default.addObserver(self, selector: #selector(buttonListenerDidChange(_:)),
                name: CarPlayButtonListener.stateChanged, object: DashCastAutomationAccess.buttonListener)
        }
        liveActivity.accessibilityLabel = "实时活动与 BLE 保活"
        for row in backgroundRows {
            row.control.accessibilityLabel = row.title
        }
        autoConnect.accessibilityLabel = "启动应用连接仪表"
        autoStart.accessibilityLabel = "连接仪表开启CarPlay"
        autoStop.accessibilityLabel = "仪表断开停止CarPlay"
        drivingSide.accessibilityLabel = "CarPlay 驾驶位置"
        screenCorners.accessibilityLabel = "CarPlay 画面边角"
        audioRoutePicker.prioritizesVideoDevices = false
        audioRoutePicker.tintColor = .systemBlue
        audioRoutePicker.activeTintColor = .systemBlue
        audioRoutePicker.accessibilityLabel = "选择音频输出设备"
        for control in [liveActivity, silentAudio, locationKeepAlive, autoConnect, autoStart, autoStop,
                        resumePlaybackAfterButtonListening] {
            control.onTintColor = .systemBlue
            control.addTarget(self, action: #selector(applyImmediateSettings), for: .valueChanged)
        }
        drivingSide.addTarget(self, action: #selector(applyImmediateSettings), for: .valueChanged)
        screenCorners.addTarget(self, action: #selector(applyImmediateSettings), for: .valueChanged)
        loadImmediateControls(from: lastLoadedSettings)
        tableView.rowHeight = UITableView.automaticDimension; tableView.estimatedRowHeight = 52
        routeObserver = AudioSessionNotificationObserver(AVAudioSession.routeChangeNotification) { [weak self] _ in
            guard let self, self.purpose == .settings else { return }
            self.refreshAudioOutput()
        }
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let latest = settingsProvider?(), latest != lastLoadedSettings {
            lastLoadedSettings = latest
            loadImmediateControls(from: latest)
            tableView.reloadData()
        }
        diagnosticLogging.isOn = DiagnosticFileLog.shared.isEnabled
        if purpose == .settings {
            experiments.isOn = DashCastTabBarController.experimentsEnabled
            refreshButtonListening()
            buttonFeedback.isOn = DashCastAutomationAccess.buttonListener.isButtonFeedbackEnabled
        }
        refreshAudioOutput()
        updateResolutionDisplay()
        if resolutionObserver == nil {
            resolutionObserver = NotificationCenter.default.addObserver(forName: InstrumentSettings.resolutionChanged, object: nil, queue: .main) { [weak self] _ in
                self?.updateResolutionDisplay()
            }
        }
    }
    private func loadImmediateControls(from value: InstrumentSettings) {
        liveActivity.isOn = value.liveActivityKeepAlive; silentAudio.isOn = value.silentAudioKeepAlive
        locationKeepAlive.isOn = value.locationKeepAlive
        autoConnect.isOn = value.autoConnectInstrument; autoStart.isOn = value.autoStartCarPlay
        autoStop.isOn = value.autoStopCarPlayOnDisconnect
        resumePlaybackAfterButtonListening.isOn = value.resumePlaybackAfterButtonListening
        drivingSide.selectedSegmentIndex = value.rightHandDrive ? 1 : 0
        screenCorners.selectedSegmentIndex = value.squareCarPlay ? 1 : 0
    }
    private func updateResolutionDisplay() {
        // 实机协商尺寸属于只读状态，更新比较基准，避免切换标签时误清空尚未保存的编辑。
        lastLoadedSettings.resolution = InstrumentSettings.lastConnectedResolution ?? .haojueInstrument
        if purpose == .settings {
            tableView.reloadRows(at: [IndexPath(row: 1, section: Section.instrument.rawValue)], with: .none)
        }
    }
    deinit {
        if let resolutionObserver { NotificationCenter.default.removeObserver(resolutionObserver) }
        routeObserver?.cancel()
    }
    // 手动连接使用顶部连接按钮，表格只保留网络和仪表输入。
    override func numberOfSections(in tableView: UITableView) -> Int { purpose == .settings ? Section.allCases.count : 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == Section.network.rawValue { return 3 }
        if section == Section.instrument.rawValue { return purpose == .settings ? 2 : 1 }
        guard purpose == .settings, let group = Section(rawValue: section) else { return 0 }
        switch group {
        case .network: return 3
        case .instrument: return 2
        case .automatic: return 3
        case .carPlay: return 5
        case .pictureQuality: return PictureQualityRow.allCases.count
        case .background: return backgroundRows.count
        case .buttonMapping: return buttonMappingRows.count
        case .about: return 3
        }
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return Section(rawValue: section)?.title
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard purpose == .settings else { return nil }
        switch Section(rawValue: section) {
        case .carPlay: return "驾驶位置和画面边角在下次开启 CarPlay 时生效。"
        case .pictureQuality: return "画面质量在下次开启 CarPlay 时生效。"
        case .background: return "「锁屏后台运行-定位」需要「始终」定位权限。请在 iPhone 的设置中打开「仪表投屏 → 位置」，选择「始终」。连接仪表或运行 CarPlay 时会使用定位。"
        default: return nil
        }
    }
    /// 首个分组名保留独立行高，标题与正文的留白由外层容器提供。
    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if embedded && section == Section.network.rawValue {
            return DashCastPageHeader.contentSpacing
        }
        return UITableView.automaticDimension
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let section = Section(rawValue: indexPath.section)
        let input = settingInput(at: indexPath)
        let detail = input != nil || (purpose == .settings && (section == .instrument || section == .carPlay
            || section == .pictureQuality || section == .buttonMapping || section == .about))
        let cell = UITableViewCell(style: detail ? .value1 : .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if purpose == .settings && section == .instrument && indexPath.row == 1 {
            cell.textLabel?.text = "仪表分辨率"
            cell.detailTextLabel?.text = InstrumentSettings.lastConnectedResolution?.title ?? "未连接（默认 800 × 384）"
            cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
        } else if let input {
            cell.textLabel?.text = input.title
            cell.detailTextLabel?.text = input.displayValue(in: lastLoadedSettings)
            cell.detailTextLabel?.lineBreakMode = .byTruncatingMiddle
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
        } else if section == .automatic {
            let control = [autoConnect, autoStart, autoStop][indexPath.row]
            cell.textLabel?.text = control.accessibilityLabel
            cell.textLabel?.numberOfLines = 0
            cell.accessoryView = control
        } else if section == .carPlay {
            switch indexPath.row {
            case 0: cell.textLabel?.text = "声音输出"; cell.detailTextLabel?.text = "本机输出（iPhone）"
            case 1:
                cell.textLabel?.text = "输出设备"; cell.detailTextLabel?.text = currentAudioOutput()
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
                cell.accessoryView = audioRoutePicker
                cell.detailTextLabel?.textColor = .systemBlue
                cell.detailTextLabel?.isUserInteractionEnabled = true
                cell.detailTextLabel?.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showAudioOutputPicker)))
                cell.detailTextLabel?.accessibilityTraits = .button
                cell.detailTextLabel?.accessibilityLabel = "选择音频输出，当前" + currentAudioOutput()
            case 2: cell.textLabel?.text = "驾驶位置"; cell.accessoryView = drivingSide
            case 3: cell.textLabel?.text = "画面边角"; cell.accessoryView = screenCorners
            default: break
            }
        } else if section == .pictureQuality {
            let row = PictureQualityRow.allCases[indexPath.row]
            cell.textLabel?.text = row.rawValue
            cell.detailTextLabel?.text = row.detail(in: lastLoadedSettings.pictureQuality)
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
        } else if section == .background {
            let row = backgroundRows[indexPath.row]
            cell.textLabel?.text = row.title
            cell.textLabel?.numberOfLines = 0
            cell.accessoryView = row.control
        } else if section == .buttonMapping {
            switch buttonMappingRows[indexPath.row] {
            case .action(let action):
                cell.textLabel?.text = action.title
                cell.detailTextLabel?.text = DashCastAutomationAccess.buttonListener.binding(for: action)?.title ?? "未设置"
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
            case .volumeListening:
                cell.textLabel?.text = volumeListening.accessibilityLabel
                cell.accessoryView = volumeListening
            case .listener:
                cell.textLabel?.text = buttonListening.accessibilityLabel
                cell.detailTextLabel?.text = buttonListeningStatus()
                cell.accessoryView = buttonListening
            case .resumePlayback:
                cell.textLabel?.text = resumePlaybackAfterButtonListening.accessibilityLabel
                cell.textLabel?.numberOfLines = 0
                cell.accessoryView = resumePlaybackAfterButtonListening
            case .doubleClick:
                let listener = DashCastAutomationAccess.buttonListener
                let interval = DoubleClickSettingsEditor.intervalTitle(listener.doubleClickIntervalMilliseconds)
                cell.textLabel?.text = "按键双击"
                cell.detailTextLabel?.text = listener.keepsSingleClickOnDoubleClick ? "\(interval) · 单击保留" : interval
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
            case .buttonFeedback:
                cell.textLabel?.text = buttonFeedback.accessibilityLabel
                cell.accessoryView = buttonFeedback
            }
        } else if section == .about && indexPath.row == 0 {
            cell.textLabel?.text = "诊断日志"; cell.accessoryView = diagnosticLogging
        } else if section == .about && indexPath.row == 1 {
            cell.textLabel?.text = "实验功能"; cell.accessoryView = experiments
        } else {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
            cell.textLabel?.text = "当前版本"; cell.detailTextLabel?.text = "\(version)（\(build)）"
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if let input = settingInput(at: indexPath) {
            showInputEditor(for: input)
            return
        }
        guard purpose == .settings else { return }
        if indexPath.section == Section.pictureQuality.rawValue {
            let row = PictureQualityRow.allCases[indexPath.row]
            switch row {
            case .clarity: showPictureQualityOptions(row, at: indexPath, setting: \.clarity, title: \.title)
            case .frameRate: showPictureQualityOptions(row, at: indexPath, setting: \.frameRate, title: \.title)
            case .bitrate: showPictureQualityOptions(row, at: indexPath, setting: \.bitrate, title: \.title)
            }
            return
        }
        guard indexPath.section == Section.buttonMapping.rawValue else { return }
        let row = buttonMappingRows[indexPath.row]
        let listener = DashCastAutomationAccess.buttonListener
        let editor: UIViewController
        switch row {
        case .action(let action):
            editor = ButtonMappingPicker(action: action, binding: listener.binding(for: action)) { [weak self] binding in
                try listener.assign(binding, to: action)
                self?.tableView.reloadRows(at: [indexPath], with: .none)
            }
        case .doubleClick:
            editor = DoubleClickSettingsEditor(
                milliseconds: listener.doubleClickIntervalMilliseconds,
                keepsSingleClick: listener.keepsSingleClickOnDoubleClick
            ) { [weak self] milliseconds, keepsSingleClick in
                if milliseconds != listener.doubleClickIntervalMilliseconds {
                    listener.setDoubleClickIntervalMilliseconds(milliseconds)
                }
                listener.keepsSingleClickOnDoubleClick = keepsSingleClick
                self?.tableView.reloadRows(at: [indexPath], with: .none)
            }
        default: return
        }
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .formSheet
        present(navigation, animated: true)
    }

    private func showPictureQualityOptions<Option: CaseIterable & Equatable>(
        _ row: PictureQualityRow, at indexPath: IndexPath,
        setting: WritableKeyPath<InstrumentVideoProfile.Quality, Option>, title: (Option) -> String
    ) {
        let current = (settingsProvider?() ?? lastLoadedSettings).pictureQuality[keyPath: setting]
        let alert = UIAlertController(title: row.rawValue, message: nil, preferredStyle: .alert)
        for option in Option.allCases {
            let action = UIAlertAction(title: title(option), style: .default) { [weak self] _ in
                guard let self else { return }
                var value = self.settingsProvider?() ?? self.lastLoadedSettings
                value.pictureQuality[keyPath: setting] = option
                self.lastLoadedSettings = value.saveImmediatePreferences()
                self.onSaved?(self.lastLoadedSettings)
                self.tableView.reloadRows(at: [indexPath], with: .none)
            }
            alert.addAction(action)
            if option == current { alert.preferredAction = action }
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    private func settingInput(at indexPath: IndexPath) -> InstrumentSettings.Input? {
        switch Section(rawValue: indexPath.section) {
        case .network: return [.ssid, .password, .channel][indexPath.row]
        case .instrument: return indexPath.row == 0 ? .host : nil
        case .carPlay: return indexPath.row == 4 ? .carPlayPort : nil
        default: return nil
        }
    }

    private func showInputEditor(for input: InstrumentSettings.Input) {
        let settings = settingsProvider?() ?? lastLoadedSettings
        let editor = SettingsInputEditor(input: input, text: input.value(in: settings)) { [weak self] text in
            guard let self else { return }
            let current = self.settingsProvider?() ?? self.lastLoadedSettings
            let saved = try current.saveInput(input, text: text)
            self.lastLoadedSettings = saved
            self.onSaved?(saved)
            self.tableView.reloadData()
        }
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .formSheet
        present(navigation, animated: true)
    }

    @objc private func experimentsChanged() {
        DashCastTabBarController.experimentsEnabled = experiments.isOn
        (tabBarController as? DashCastTabBarController)?.refreshExperimentTab()
    }

    @objc private func buttonListeningChanged() {
        let listener = DashCastAutomationAccess.buttonListener
        do {
            if buttonListening.isOn {
                try listener.enableMediaListening()
            } else {
                try listener.disableMediaListening()
            }
        } catch {
            showMessage(error.localizedDescription)
        }
        refreshButtonListening()
    }

    @objc private func volumeListeningChanged() {
        DashCastAutomationAccess.buttonListener.setVolumeListening(volumeListening.isOn, savePreference: true)
    }

    @objc private func buttonFeedbackChanged() {
        DashCastAutomationAccess.buttonListener.isButtonFeedbackEnabled = buttonFeedback.isOn
    }

    @objc private func buttonListenerDidChange(_ notification: Notification) {
        refreshButtonListening()
    }

    /// 按各监听源的实际状态同步开关，等待媒体键启动时也能取消。
    private func refreshButtonListening() {
        let listener = DashCastAutomationAccess.buttonListener
        volumeListening.isOn = listener.isVolumeListening
        buttonListening.isOn = listener.needsMediaStop
        guard let row = buttonMappingRows.firstIndex(of: .listener) else { return }
        let index = IndexPath(row: row, section: Section.buttonMapping.rawValue)
        tableView.cellForRow(at: index)?.detailTextLabel?.text = buttonListeningStatus()
    }

    private func buttonListeningStatus() -> String? {
        return DashCastAutomationAccess.buttonListener.isStartPending ? "等待媒体键音频恢复" : nil
    }
    /// 右侧设备值点击转交系统路由按钮；左侧标题不响应。
    @objc private func showAudioOutputPicker() {
        view.endEditing(true)
        audioRoutePicker.layoutIfNeeded()
        if let button = audioRoutePicker.subviews.compactMap({ $0 as? UIButton }).first,
           button.isEnabled {
            button.sendActions(for: .touchUpInside)
        } else {
            RuntimeDiagnostics.shared.record("系统音频路由按钮未就绪，请点击「输出设备」右侧的系统选择按钮。")
        }
    }
    private func currentAudioOutput() -> String {
        return audioOutputTitle
    }

    /// 系统路由读取不阻塞主线程；原位更新文字，不拆卸系统路由选择器。
    private func refreshAudioOutput() {
        guard purpose == .settings else { return }
        PlaybackAudioSession.inspectionQueue.async { [weak self] in
            let title = Self.readAudioOutput()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.audioOutputTitle = title
                let indexPath = IndexPath(row: 1, section: Section.carPlay.rawValue)
                let label = self.tableView.cellForRow(at: indexPath)?.detailTextLabel
                label?.text = title
                label?.accessibilityLabel = "选择音频输出，当前" + title
            }
        }
    }

    /// 仅在音频采样队列读取当前输出设备。
    private static func readAudioOutput() -> String {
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
    /// 诊断开关即时保存，不依赖网络配置校验或“完成”操作。
    @objc private func diagnosticLoggingChanged() {
        DiagnosticFileLog.shared.isEnabled = diagnosticLogging.isOn
        if diagnosticLogging.isOn { RuntimeDiagnostics.shared.record("诊断日志已开启。") }
    }
    /// 开关和选项只写入自己的偏好，并通知当前会话应用改动。
    @objc private func applyImmediateSettings() {
        guard purpose == .settings else { return }
        var config = settingsProvider?() ?? lastLoadedSettings
        config.liveActivityKeepAlive = liveActivity.isOn
        config.silentAudioKeepAlive = silentAudio.isOn
        config.locationKeepAlive = locationKeepAlive.isOn
        config.autoConnectInstrument = autoConnect.isOn
        config.autoStartCarPlay = autoStart.isOn
        config.autoStopCarPlayOnDisconnect = autoStop.isOn
        config.resumePlaybackAfterButtonListening = resumePlaybackAfterButtonListening.isOn
        config.squareCarPlay = screenCorners.selectedSegmentIndex == 1
        config.rightHandDrive = drivingSide.selectedSegmentIndex == 1
        let value = config.saveImmediatePreferences()
        lastLoadedSettings = value
        loadImmediateControls(from: value)
        onSaved?(value)
    }

    @objc private func connect() {
        do {
            let value = try (settingsProvider?() ?? lastLoadedSettings).validated(requireInstrument: true)
            guard value.passwordIsKnown else {
                throw ConfigurationError("请先在密码弹窗确认 Wi-Fi 密码。开放网络可留空后点勾。")
            }
            let callback = onConnect
            dismiss(animated: true) { callback?(value) }
        } catch {
            showMessage(error.localizedDescription)
        }
    }
    @objc private func cancel() { dismiss(animated: true) }
    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default)); present(alert, animated: true)
    }
}

private extension InstrumentVideoProfile.Clarity {
    var title: String {
        switch self {
        case .standard: return "标准"
        case .clear: return "清晰"
        case .high: return "高清"
        case .extreme: return "极致"
        }
    }
}

private extension InstrumentVideoProfile.FrameRate {
    var title: String { return "\(rawValue) fps" }
}

private extension InstrumentVideoProfile.Bitrate {
    var title: String { return "\(rawValue) Mbps" }
}

private extension InstrumentSettings.Input {
    var title: String {
        switch self {
        case .ssid: return "Wi-Fi 名称"
        case .password: return "Wi-Fi 密码"
        case .host: return "仪表 IP 地址"
        case .channel: return "Wi-Fi 信道"
        case .carPlayPort: return "控制端口"
        }
    }

    var keyboard: UIKeyboardType {
        switch self {
        case .host: return .decimalPad
        case .channel, .carPlayPort: return .numberPad
        case .ssid, .password: return .default
        }
    }

    var placeholder: String {
        switch self {
        case .ssid: return "输入 Wi-Fi 名称"
        case .password: return "开放网络可留空"
        case .host: return "留空自动发现仪表"
        case .channel: return "36"
        case .carPlayPort: return "7000"
        }
    }

    func value(in settings: InstrumentSettings) -> String {
        switch self {
        case .ssid: return settings.ssid
        case .password: return settings.password
        case .host: return settings.host
        case .channel: return String(settings.wifiChannel)
        case .carPlayPort: return String(settings.carPlayPort)
        }
    }

    func displayValue(in settings: InstrumentSettings) -> String {
        if self == .password && !settings.passwordIsKnown { return "未设置" }
        let text = value(in: settings)
        if !text.isEmpty { return text }
        switch self {
        case .password: return "无密码"
        case .host: return "自动发现"
        default: return "未设置"
        }
    }
}

/// 弹窗保留本次输入，点勾后才保存该字段。
private final class SettingsInputEditor: UITableViewController {
    private let input: InstrumentSettings.Input
    private let field = UITextField()
    private let onSave: (String) throws -> Void

    init(input: InstrumentSettings.Input, text: String, onSave: @escaping (String) throws -> Void) {
        self.input = input
        self.onSave = onSave
        super.init(style: .insetGrouped)
        field.text = text
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = input.title
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        let save = UIBarButtonItem(image: UIImage(systemName: "checkmark"), style: .done, target: self, action: #selector(saveInput))
        save.accessibilityLabel = "保存" + input.title
        navigationItem.rightBarButtonItem = save
        field.accessibilityLabel = input.title
        field.placeholder = input.placeholder
        field.keyboardType = input.keyboard
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.spellCheckingType = .no
        field.clearButtonMode = .whileEditing
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        field.becomeFirstResponder()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(field)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            field.topAnchor.constraint(equalTo: margins.topAnchor),
            field.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
        ])
        return cell
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }

    @objc private func saveInput() {
        do {
            try onSave(field.text ?? "")
            dismiss(animated: true)
        } catch {
            let alert = UIAlertController(title: nil, message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default) { [weak self] _ in
                self?.field.becomeFirstResponder()
            })
            present(alert, animated: true)
        }
    }
}

private final class DoubleClickSettingsEditor: UITableViewController {
    private let interval = UIStepper()
    private let keepsSingleClick = UISwitch()
    private let onSave: (Int, Bool) -> Void

    init(milliseconds: Int, keepsSingleClick: Bool, onSave: @escaping (Int, Bool) -> Void) {
        self.onSave = onSave
        super.init(style: .insetGrouped)
        interval.minimumValue = Double(CarPlayButtonClicks.intervalRange.lowerBound)
        interval.maximumValue = Double(CarPlayButtonClicks.intervalRange.upperBound)
        interval.stepValue = 100
        interval.value = Double(milliseconds)
        self.keepsSingleClick.isOn = keepsSingleClick
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func intervalTitle(_ milliseconds: Int) -> String {
        return String(format: "%.1f 秒", Double(milliseconds) / 1000)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "按键双击"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        let save = UIBarButtonItem(image: UIImage(systemName: "checkmark"), style: .done, target: self, action: #selector(saveSettings))
        save.accessibilityLabel = "保存按键双击设置"
        navigationItem.rightBarButtonItem = save

        interval.accessibilityLabel = "双击间隔"
        interval.addTarget(self, action: #selector(intervalChanged), for: .valueChanged)
        keepsSingleClick.accessibilityLabel = "双击时保留单击"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return 2
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if indexPath.row == 0 {
            cell.textLabel?.text = interval.accessibilityLabel
            cell.detailTextLabel?.text = Self.intervalTitle(Int(interval.value))
            interval.accessibilityValue = cell.detailTextLabel?.text
            cell.accessoryView = interval
        } else {
            cell.textLabel?.text = keepsSingleClick.accessibilityLabel
            cell.accessoryView = keepsSingleClick
        }
        return cell
    }

    @objc private func intervalChanged() {
        let title = Self.intervalTitle(Int(interval.value))
        interval.accessibilityValue = title
        tableView.cellForRow(at: IndexPath(row: 0, section: 0))?.detailTextLabel?.text = title
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }

    @objc private func saveSettings() {
        onSave(Int(interval.value), keepsSingleClick.isOn)
        dismiss(animated: true)
    }
}

/// 按键、点击方式和媒体开启条件保留在草稿中，点勾后保存。
private final class ButtonMappingPicker: UITableViewController {
    private let action: CarPlayButtonAction
    private let currentBinding: CarPlayButtonBinding?
    private let onSave: (CarPlayButtonBinding?) throws -> Void
    private var selectedButton: CarPlayInputButton?
    private let doubleClick = UISwitch()
    private let requiresMediaListening = UISwitch()

    init(action: CarPlayButtonAction, binding: CarPlayButtonBinding?, onSave: @escaping (CarPlayButtonBinding?) throws -> Void) {
        self.action = action
        currentBinding = binding
        selectedButton = binding?.button
        self.onSave = onSave
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = action.title
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        let save = UIBarButtonItem(image: UIImage(systemName: "checkmark"), style: .done, target: self, action: #selector(saveBinding))
        save.accessibilityLabel = "保存按键映射"
        navigationItem.rightBarButtonItem = save
        doubleClick.isOn = currentBinding?.doubleClick ?? false
        doubleClick.accessibilityLabel = "双击"
        requiresMediaListening.isOn = action.allowsMediaCondition && (currentBinding?.requiresMediaListening ?? true)
        requiresMediaListening.isEnabled = action.allowsMediaCondition
        requiresMediaListening.accessibilityLabel = "开启媒体按键时生效"
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return section == 0 ? action.allowedButtons.count + 1 : 2
    }

    private func button(at indexPath: IndexPath) -> CarPlayInputButton? {
        guard indexPath.row > 0 else { return nil }
        return action.allowedButtons[indexPath.row - 1]
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        if indexPath.section == 1 {
            let control = indexPath.row == 0 ? doubleClick : requiresMediaListening
            cell.textLabel?.text = control.accessibilityLabel
            cell.accessoryView = control
            cell.selectionStyle = .none
            return cell
        }
        let item = button(at: indexPath)
        cell.textLabel?.text = item?.title ?? "未设置"
        if item == selectedButton { cell.accessoryType = .checkmark }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 0 else { return }
        selectedButton = button(at: indexPath)
        tableView.reloadSections(IndexSet(integer: 0), with: .none)
    }

    @objc private func saveBinding() {
        let item = selectedButton.map {
            CarPlayButtonBinding(button: $0, doubleClick: doubleClick.isOn, requiresMediaListening: requiresMediaListening.isOn)
        }
        do {
            if item != currentBinding { try onSave(item) }
            dismiss(animated: true)
        } catch {
            let alert = UIAlertController(title: "按键映射冲突", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }
}

/// 将设置标题固定在与其他标签页相同的安全区域位置，表单在标题下独立滚动。
final class DashCastSettingsPageViewController: UIViewController {
    private let form: InstrumentSettingsViewController

    init(form: InstrumentSettingsViewController) {
        self.form = form
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        addChild(form)
        let formView = form.view!
        formView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(formView)
        form.tableView.contentInsetAdjustmentBehavior = .never
        form.tableView.sectionHeaderTopPadding = 0
        let header = DashCastPageHeader(title: "设置")
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            formView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DashCastPageHeader.contentSpacing),
            formView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            formView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            formView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        form.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }
}
