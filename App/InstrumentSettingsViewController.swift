import UIKit
import AVFoundation
import AVKit

/// 与 iPhone 设置一致的系统分组表单；连接页和设置页写入同一份配置。
final class InstrumentSettingsViewController: UITableViewController, UITextFieldDelegate {
    enum Purpose { case settings, connect }
    private enum Section: Int, CaseIterable {
        case network, instrument, automatic, carPlay, background, buttonMapping, about
        var title: String {
            switch self {
            case .network: return "网络设置"
            case .instrument: return "仪表设置"
            case .automatic: return "自动连接"
            case .carPlay: return "CarPlay"
            case .background: return "后台保活"
            case .buttonMapping: return "按键映射"
            case .about: return "关于"
            }
        }
    }
    /// 仅记录需要点击保存的表单值；分辨率和即时生效的系统状态不参与比较。
    private struct FormState: Equatable {
        let textValues: [String]
        let switches: [Bool]
        let drivingSide: Int
    }
    private var savedFormState: FormState?
    private let saveButton = UIButton(type: .system)
    private let purpose: Purpose
    private let embedded: Bool
    private var lastLoadedSettings: InstrumentSettings
    private var draft: InstrumentSettings
    private let ssid = UITextField()
    private let password = UITextField()
    private let host = UITextField()
    private let channel = UITextField()
    private let carPlayPort = UITextField()
    private lazy var audioRoutePicker = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    private var audioOutputTitle = "正在读取"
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
    private let experiments = UISwitch()
    private let buttonListening = UISwitch()
    private let squareCarPlay = UISwitch()
    private let drivingSide = UISegmentedControl(items: ["左舵", "右舵"])
    private var routeObserver: AudioSessionNotificationObserver?
    private var resolutionObserver: NSObjectProtocol?
    var onSaved: ((InstrumentSettings) -> Void)?
    /// 嵌入标签栏后读取会话最新配置，避免扫码或连接表单保存后显示旧值。
    var settingsProvider: (() -> InstrumentSettings?)?
    var onConnect: ((InstrumentSettings) -> Void)?

    init(settings: InstrumentSettings, purpose: Purpose, embedded: Bool = false) {
        draft = settings; self.purpose = purpose; self.embedded = embedded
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
        if purpose == .settings {
            DashCastPageHeader.configureActionButton(saveButton, icon: .save, prominent: true)
            saveButton.accessibilityLabel = "保存设置"
            saveButton.addTarget(self, action: #selector(save), for: .touchUpInside)
        }
        if purpose == .connect {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "连接", style: .done, target: self, action: #selector(save))
        }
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
        carPlayPort.placeholder = "7000"
        carPlayPort.keyboardType = .numberPad; carPlayPort.textAlignment = .right
        carPlayPort.font = .preferredFont(forTextStyle: .body)
        carPlayPort.accessibilityLabel = "CarPlay 控制端口"
        carPlayPort.frame = CGRect(x: 0, y: 0, width: 110, height: 32)

        ssid.returnKeyType = .next; password.returnKeyType = .next
        ssid.addTarget(self, action: #selector(networkEditingEnded), for: .editingDidEnd)
        password.addTarget(self, action: #selector(passwordEdited), for: .editingChanged)
        diagnosticLogging.accessibilityLabel = "诊断日志"
        diagnosticLogging.onTintColor = .systemBlue
        diagnosticLogging.addTarget(self, action: #selector(diagnosticLoggingChanged), for: .valueChanged)
        experiments.accessibilityLabel = "实验功能"
        experiments.onTintColor = .systemBlue
        experiments.addTarget(self, action: #selector(experimentsChanged), for: .valueChanged)
        buttonListening.accessibilityLabel = "按键监听"
        buttonListening.onTintColor = .systemBlue
        buttonListening.addTarget(self, action: #selector(buttonListeningChanged), for: .valueChanged)
        if purpose == .settings {
            NotificationCenter.default.addObserver(self, selector: #selector(buttonListenerDidChange(_:)),
                name: CarPlayButtonListener.stateChanged, object: DashCastAutomationAccess.buttonListener)
        }
        liveActivity.accessibilityLabel = "实时活动与 BLE 保活"
        silentAudio.accessibilityLabel = "静音音频保活"
        residentSilentAudio.accessibilityLabel = "静音音频保活常驻"
        silentAudio.addTarget(self, action: #selector(silentAudioChanged), for: .valueChanged)
        autoConnect.accessibilityLabel = "打开 App 自动连接仪表"
        autoStart.accessibilityLabel = "连接仪表后自动开启 CarPlay"
        autoStop.accessibilityLabel = "仪表断开后自动停止 CarPlay"
        squareCarPlay.accessibilityLabel = "CarPlay 方角画面"
        drivingSide.accessibilityLabel = "CarPlay 驾驶位置"
        audioRoutePicker.prioritizesVideoDevices = false
        audioRoutePicker.tintColor = .systemBlue
        audioRoutePicker.activeTintColor = .systemBlue
        audioRoutePicker.accessibilityLabel = "选择音频输出设备"
        for field in [ssid, password, host, channel, carPlayPort] {
            field.addTarget(self, action: #selector(formEdited), for: .editingChanged)
        }
        for control in [background, liveActivity, silentAudio, residentSilentAudio, autoConnect, autoStart, autoStop, squareCarPlay] {
            control.onTintColor = .systemBlue
            control.addTarget(self, action: #selector(formEdited), for: .valueChanged)
        }
        drivingSide.addTarget(self, action: #selector(formEdited), for: .valueChanged)
        loadDraftIntoControls()
        savedFormState = currentFormState()
        updateSaveButton()
        tableView.keyboardDismissMode = .interactive
        tableView.rowHeight = UITableView.automaticDimension; tableView.estimatedRowHeight = 52
        routeObserver = AudioSessionNotificationObserver(AVAudioSession.routeChangeNotification) { [weak self] _ in
            guard let self, self.purpose == .settings else { return }
            self.refreshAudioOutput()
        }
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if embedded, let latest = settingsProvider?(), latest != lastLoadedSettings {
            draft = latest
            lastLoadedSettings = latest
            loadDraftIntoControls()
            savedFormState = currentFormState()
            tableView.reloadData()
        }
        diagnosticLogging.isOn = DiagnosticFileLog.shared.isEnabled
        if purpose == .settings {
            experiments.isOn = DashCastTabBarController.experimentsEnabled
            buttonListening.isOn = DashCastAutomationAccess.buttonListener.needsStop
        }
        refreshAudioOutput()
        updateResolutionDisplay()
        updateSaveButton()
        if resolutionObserver == nil {
            resolutionObserver = NotificationCenter.default.addObserver(forName: InstrumentSettings.resolutionChanged, object: nil, queue: .main) { [weak self] _ in
                self?.updateResolutionDisplay()
            }
        }
    }
    /// 为设置容器提供独立标题，位置不再受表格滚动页头及自动缩进影响。
    func makePageHeader() -> DashCastPageHeader {
        return DashCastPageHeader(title: "设置", trailingView: saveButton)
    }

    /// 使用原始输入值比较编辑状态，输入暂时不合法时仍显示保存入口并由保存操作校验。
    private func currentFormState() -> FormState {
        return FormState(
            textValues: [ssid, password, host, channel, carPlayPort].map { $0.text ?? "" },
            switches: [background, liveActivity, silentAudio, residentSilentAudio, autoConnect, autoStart, autoStop, squareCarPlay].map { $0.isOn },
            drivingSide: drivingSide.selectedSegmentIndex)
    }

    /// 有未保存改动时突出保存图标；保存或恢复原值后使用无强调色的禁用状态。
    private func updateSaveButton() {
        guard purpose == .settings else { return }
        let changed = savedFormState.map { currentFormState() != $0 } ?? false
        var configuration = DashCastPageHeader.actionButtonConfiguration(icon: .save, prominent: changed)
        if !changed { configuration.baseForegroundColor = .tertiaryLabel }
        saveButton.tintColor = changed ? .systemBlue : .tertiaryLabel
        saveButton.isEnabled = changed
        saveButton.configuration = configuration
        saveButton.accessibilityValue = changed ? "有未保存的修改" : "没有未保存的修改"
        if !embedded, navigationItem.rightBarButtonItem == nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(customView: saveButton)
        }
    }

    /// 文本、开关或分段选项改变时重新比较完整表单。
    @objc private func formEdited() {
        updateSaveButton()
    }

    /// 初次加载或外部配置发生变化时同步表单；普通标签切换保留尚未保存的编辑。
    private func loadDraftIntoControls() {
        ssid.text = draft.ssid; password.text = draft.password; host.text = draft.host
        channel.text = String(draft.wifiChannel); carPlayPort.text = String(draft.carPlayPort)
        diagnosticLogging.isOn = DiagnosticFileLog.shared.isEnabled
        background.isOn = draft.keepBackground
        liveActivity.isOn = draft.liveActivityKeepAlive; silentAudio.isOn = draft.silentAudioKeepAlive
        residentSilentAudio.isOn = draft.silentAudioKeepAlive && draft.residentSilentAudioKeepAlive
        residentSilentAudio.isEnabled = silentAudio.isOn
        autoConnect.isOn = draft.autoConnectInstrument; autoStart.isOn = draft.autoStartCarPlay
        autoStop.isOn = draft.autoStopCarPlayOnDisconnect
        squareCarPlay.isOn = draft.squareCarPlay
        drivingSide.selectedSegmentIndex = draft.rightHandDrive ? 1 : 0
    }
    private func updateResolutionDisplay() {
        draft.resolution = InstrumentSettings.lastConnectedResolution ?? .haojueInstrument
        // 实机协商尺寸属于只读状态，更新比较基准，避免切换标签时误清空尚未保存的编辑。
        lastLoadedSettings.resolution = draft.resolution
        if purpose == .settings {
            tableView.reloadRows(at: [IndexPath(row: 1, section: Section.instrument.rawValue)], with: .none)
        }
    }
    deinit {
        if let resolutionObserver { NotificationCenter.default.removeObserver(resolutionObserver) }
        routeObserver?.cancel()
    }
    // 两个入口共用网络分组；连接页另外显示仪表 IP 和连接操作。
    override func numberOfSections(in tableView: UITableView) -> Int { purpose == .settings ? Section.allCases.count : 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == Section.network.rawValue { return 3 }
        if section == Section.instrument.rawValue { return purpose == .settings ? 2 : 1 }
        guard purpose == .settings, let group = Section(rawValue: section) else { return 1 }
        switch group {
        case .network: return 3
        case .instrument: return 2
        case .automatic: return 3
        case .carPlay: return 5
        case .background: return visibleBackgroundRows.count
        case .buttonMapping: return CarPlayButtonAction.allCases.count + 1
        case .about: return 3
        }
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if purpose == .connect && section == 2 { return nil }
        return Section(rawValue: section)?.title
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
        let detail = purpose == .settings && ((section == .instrument && indexPath.row == 1) || (section == .carPlay && [0,1].contains(indexPath.row)) || section == .buttonMapping || section == .about)
        let cell = UITableViewCell(style: detail ? .value1 : .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if purpose == .settings && section == .instrument && indexPath.row == 1 {
            cell.textLabel?.text = "仪表分辨率"
            cell.detailTextLabel?.text = InstrumentSettings.lastConnectedResolution?.title ?? "未连接（默认 800 × 384）"
            cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
        } else if section == .network || section == .instrument {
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
            case 3: cell.textLabel?.text = "方角画面"; cell.accessoryView = squareCarPlay
            default: cell.textLabel?.text = "CarPlay 控制端口"; cell.accessoryView = carPlayPort
            }
        } else if section == .background {
            let row = visibleBackgroundRows[indexPath.row]
            cell.textLabel?.text = ["允许后台连接", "实时活动＋BLE 保活", "静音音频保活", "静音音频保活常驻"][row]
            cell.accessoryView = [background, liveActivity, silentAudio, residentSilentAudio][row]
        } else if section == .buttonMapping {
            let actions = CarPlayButtonAction.allCases
            if indexPath.row < actions.count {
                let action = actions[indexPath.row]
                cell.textLabel?.text = action.title
                cell.detailTextLabel?.text = DashCastAutomationAccess.buttonListener.binding(for: action)?.title ?? "未设置"
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
            } else {
                cell.textLabel?.text = "按键监听"
                cell.accessoryView = buttonListening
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
        if purpose == .connect { if indexPath.section == 2 { save() }; return }
        let actions = CarPlayButtonAction.allCases
        guard indexPath.section == Section.buttonMapping.rawValue, indexPath.row < actions.count else { return }
        let action = actions[indexPath.row]
        let listener = DashCastAutomationAccess.buttonListener
        let picker = ButtonMappingPicker(action: action, binding: listener.binding(for: action)) { [weak self] binding in
            try listener.assign(binding, to: action)
            self?.tableView.reloadRows(at: [indexPath], with: .none)
        }
        let navigation = UINavigationController(rootViewController: picker)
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
                try listener.start()
            } else {
                try listener.disable()
            }
        } catch {
            showMessage(error.localizedDescription)
        }
        buttonListening.isOn = listener.needsStop
    }

    @objc private func buttonListenerDidChange(_ notification: Notification) {
        buttonListening.isOn = DashCastAutomationAccess.buttonListener.needsStop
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
        updateSaveButton()
    }
    @objc private func passwordEdited() { draft.password = password.text ?? "" }
    @objc private func networkEditingEnded() {
        let name = ssid.text ?? ""
        guard name != draft.ssid else { return }
        draft.ssid = name
        do { password.text = try WiFiCredentials.password(for: name) ?? "" }
        catch { password.text = ""; showMessage("无法读取已保存的密码，请重新输入。") }
        updateSaveButton()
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
        return value
    }
    @objc private func save() {
        view.endEditing(true)
        do {
            let value = try current().save(requireInstrument: purpose == .connect)
            draft = value; lastLoadedSettings = value
            loadDraftIntoControls()
            savedFormState = currentFormState()
            updateSaveButton()
            onSaved?(value)
            if embedded {
                tableView.reloadData()
                return
            }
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

/// 独立编辑一个操作的按键和双击状态，验证通过后才保存。
private final class ButtonMappingPicker: UITableViewController {
    private let action: CarPlayButtonAction
    private let onSave: (CarPlayButtonBinding?) throws -> Void
    private var selectedButton: CarPlayInputButton?
    private let doubleClick = UISwitch()

    init(action: CarPlayButtonAction, binding: CarPlayButtonBinding?, onSave: @escaping (CarPlayButtonBinding?) throws -> Void) {
        self.action = action
        self.onSave = onSave
        selectedButton = binding?.button
        super.init(style: .insetGrouped)
        doubleClick.isOn = binding?.doubleClick ?? false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = action.title
        doubleClick.accessibilityLabel = "双击"
        doubleClick.isEnabled = selectedButton != nil
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(save))
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return section == 0 ? CarPlayInputButton.allCases.count + 1 : 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        if indexPath.section == 1 {
            cell.textLabel?.text = "双击"
            cell.accessoryView = doubleClick
            cell.selectionStyle = .none
        } else {
            let button = indexPath.row == 0 ? nil : CarPlayInputButton.allCases[indexPath.row - 1]
            cell.textLabel?.text = button?.title ?? "未设置"
            if button == selectedButton { cell.accessoryType = .checkmark }
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard indexPath.section == 0 else { return }
        selectedButton = indexPath.row == 0 ? nil : CarPlayInputButton.allCases[indexPath.row - 1]
        doubleClick.isEnabled = selectedButton != nil
        if selectedButton == nil { doubleClick.isOn = false }
        tableView.reloadData()
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }

    @objc private func save() {
        let binding = selectedButton.map { CarPlayButtonBinding(button: $0, doubleClick: doubleClick.isOn) }
        do {
            try onSave(binding)
            dismiss(animated: true)
        } catch {
            let alert = UIAlertController(title: "按键映射冲突", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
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
        let header = form.makePageHeader()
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
