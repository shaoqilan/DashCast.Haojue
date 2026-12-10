import UIKit

private struct ButtonMappingOption: Sendable {
    let target: CarPlayButtonTarget
    let title: String

    static func installedThemes() -> [ButtonMappingOption] {
        InstrumentThemeStore.load().flatMap { theme in
            (theme.manifest.actions ?? []).map {
                ButtonMappingOption(target: .theme(.init(themeID: theme.manifest.identifier, key: $0.id)),
                                    title: "\(theme.name) · \($0.title)")
            }
        }
    }

    static func options(_ builtIn: [CarPlayButtonAction], themes: [ButtonMappingOption],
                        saved: [ThemeButtonReference]) -> [ButtonMappingOption] {
        let known = Set(themes.map(\.target))
        let missing = saved.filter { !known.contains(.theme($0)) }
            .sorted { ($0.themeID, $0.key) < ($1.themeID, $1.key) }
            .map { ButtonMappingOption(target: .theme($0), title: "\($0.themeID) · \($0.key)") }
        return builtIn.map { ButtonMappingOption(target: .standard($0), title: $0.title) } + themes + missing
    }
}

/// 媒体按键设置及已分配的操作。
final class MediaButtonSettingsViewController: UITableViewController {
    private let listener = DashCastAutomationAccess.buttonListener
    private let media = UISwitch()
    private let volume = UISwitch()
    private let resume = UISwitch()
    private let feedback = UISwitch()
    private var themeActions: [ButtonMappingOption] = []
    var onResumeChanged: ((Bool) -> Void)?

    private var actions: [ButtonMappingOption] {
        return ButtonMappingOption.options(CarPlayButtonAction.allCases, themes: themeActions, saved: Array(listener.themeBindings.keys))
            .filter { listener.binding(for: $0.target) != nil }
    }

    private var availableActions: [ButtonMappingOption] {
        return ButtonMappingOption.options(CarPlayButtonAction.allCases, themes: themeActions, saved: Array(listener.themeBindings.keys))
            .filter { listener.binding(for: $0.target) == nil }
    }

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "媒体按键"
        navigationItem.rightBarButtonItem = addButtonMappingItem(target: self, action: #selector(addMapping))
        for (control, label) in [(media, "媒体按键"), (volume, "音量按键"), (resume, "恢复播放"), (feedback, "按键提示")] {
            control.accessibilityLabel = label
            control.onTintColor = .systemBlue
            control.addTarget(self, action: #selector(preferenceChanged(_:)), for: .valueChanged)
        }
        resume.isOn = InstrumentSettings.isPlaybackResumeEnabled()
        feedback.isOn = listener.isButtonFeedbackEnabled
        NotificationCenter.default.addObserver(self, selector: #selector(listeningStateChanged(_:)),
                                               name: CarPlayButtonListener.stateChanged, object: listener)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        refreshListeningControls()
        reloadMappings()
        Task { [weak self] in
            let actions = await Task.detached { ButtonMappingOption.installedThemes() }.value
            self?.themeActions = actions
            self?.reloadMappings()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return section == 1 ? "操作" : nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return section == 0 ? 5 : actions.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        if path.section == 0 {
            let controls: [UISwitch?] = [media, volume, resume, nil, feedback]
            if let control = controls[path.row] {
                cell.textLabel?.text = control.accessibilityLabel
                cell.accessoryView = control
                cell.selectionStyle = .none
                if control === media { cell.detailTextLabel?.text = mediaListeningDetail }
            } else {
                let interval = DoubleClickSettingsEditor.intervalTitle(listener.doubleClickIntervalMilliseconds)
                cell.textLabel?.text = "按键双击"
                cell.detailTextLabel?.text = listener.keepsSingleClickOnDoubleClick ? "\(interval) · 单击保留" : interval
                cell.accessoryType = .disclosureIndicator
            }
        } else {
            let action = actions[path.row]
            cell.textLabel?.text = action.title
            cell.detailTextLabel?.text = listener.binding(for: action.target)?.title
            cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        if path.section == 0, path.row == 3 {
            let editor = DoubleClickSettingsEditor(milliseconds: listener.doubleClickIntervalMilliseconds,
                                                    keepsSingleClick: listener.keepsSingleClickOnDoubleClick) { [weak self] interval, keepsSingle in
                guard let self else { return }
                self.listener.setDoubleClickIntervalMilliseconds(interval)
                self.listener.keepsSingleClickOnDoubleClick = keepsSingle
                self.tableView.reloadData()
            }
            presentButtonEditor(editor)
        } else if path.section == 1 {
            edit(actions[path.row])
        }
    }

    override func tableView(_ tableView: UITableView,
                            contextMenuConfigurationForRowAt path: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        guard path.section == 1, path.row < actions.count else { return nil }
        let action = actions[path.row]
        return deleteButtonMappingMenu { [weak self] in
            guard let self else { return }
            try self.listener.assignTarget(nil, to: action.target)
            self.reloadMappings()
        }
    }

    @objc private func addMapping() {
        chooseButtonAction(availableActions) { [weak self] action in
            self?.edit(action)
        }
    }

    private func reloadMappings() {
        navigationItem.rightBarButtonItem?.isEnabled = !availableActions.isEmpty
        tableView.reloadData()
    }

    private func edit(_ action: ButtonMappingOption) {
        let editor = ButtonMappingPicker(action: action.target, actionTitle: action.title, binding: listener.binding(for: action.target)) { [weak self] binding in
            guard let self else { return }
            try self.listener.assignTarget(binding, to: action.target)
            self.reloadMappings()
        }
        presentButtonEditor(editor)
    }

    @objc private func preferenceChanged(_ control: UISwitch) {
        switch control {
        case media: changeMediaListening()
        case volume: listener.setVolumeListening(control.isOn, savePreference: true)
        case resume:
            InstrumentSettings.setPlaybackResumeEnabled(control.isOn)
            if !control.isOn { listener.cancelPlaybackResume() }
            onResumeChanged?(control.isOn)
        case feedback: listener.isButtonFeedbackEnabled = control.isOn
        default: break
        }
    }

    private var mediaListeningDetail: String? {
        return listener.isStartPending ? "等待音频恢复" : nil
    }

    private func changeMediaListening() {
        do {
            if media.isOn {
                try listener.enableMediaListening()
            } else {
                try listener.disableMediaListening()
            }
        } catch {
            let alert = UIAlertController(title: "媒体按键", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        }
        refreshListeningControls()
    }

    @objc private func listeningStateChanged(_ notification: Notification) {
        refreshListeningControls()
    }

    private func refreshListeningControls() {
        let mappingUsesMedia = ButtonMappingDevice.current == .media
        media.isEnabled = mappingUsesMedia
        media.isOn = listener.needsMediaStop
        volume.isOn = mappingUsesMedia ? listener.isVolumeListening : listener.isVolumeListeningPreferred
        tableView.cellForRow(at: IndexPath(row: 0, section: 0))?.detailTextLabel?.text = mediaListeningDetail
    }
}

/// 蓝牙连接、通知特征和已分配的外设操作。
final class BLEButtonSettingsViewController: UITableViewController {
    private let mapping = BLEButtonMapping.shared
    private var themeActions: [ButtonMappingOption] = []

    private var actions: [ButtonMappingOption] {
        return ButtonMappingOption.options(BLEButtonMapping.actions, themes: themeActions, saved: Array(mapping.themeBindings.keys))
            .filter { mapping.value(for: $0.target) != nil }
    }

    private var availableActions: [ButtonMappingOption] {
        return ButtonMappingOption.options(BLEButtonMapping.actions, themes: themeActions, saved: Array(mapping.themeBindings.keys))
            .filter { mapping.value(for: $0.target) == nil }
    }

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "蓝牙外设"
        navigationItem.rightBarButtonItem = addButtonMappingItem(target: self, action: #selector(addMapping))
        NotificationCenter.default.addObserver(self, selector: #selector(mappingChanged(_:)), name: BLEButtonMapping.changed, object: mapping)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        reloadMappings()
        Task { [weak self] in
            let actions = await Task.detached { ButtonMappingOption.installedThemes() }.value
            self?.themeActions = actions
            self?.reloadMappings()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return section == 0 ? "设备" : "操作"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return section == 0 ? 1 : actions.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        if path.section == 0 {
            cell.textLabel?.text = mapping.deviceName ?? "未绑定设备"
            cell.detailTextLabel?.text = mapping.isConnected ? "已连接" : "未连接"
            cell.textLabel?.lineBreakMode = .byTruncatingTail
        } else {
            let action = actions[path.row]
            cell.textLabel?.text = action.title
            cell.detailTextLabel?.text = mapping.value(for: action.target)?.buttonHex
            cell.detailTextLabel?.lineBreakMode = .byTruncatingTail
        }
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        if path.section == 0 {
            showDevices()
        } else {
            edit(actions[path.row])
        }
    }

    @objc private func addMapping() {
        guard mapping.feature != nil else { return }
        chooseButtonAction(availableActions) { [weak self] action in
            self?.edit(action)
        }
    }

    override func tableView(_ tableView: UITableView,
                            contextMenuConfigurationForRowAt path: IndexPath,
                            point: CGPoint) -> UIContextMenuConfiguration? {
        guard path.section == 1, path.row < actions.count else { return nil }
        let action = actions[path.row]
        return deleteButtonMappingMenu { [weak self] in
            try self?.mapping.assignTarget(nil, to: action.target)
        }
    }

    private func showDevices() {
        let editor = BLEDeviceSettingsViewController(mapping: mapping)
        editor.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(editor, animated: true)
    }

    private func edit(_ action: ButtonMappingOption) {
        presentButtonEditor(BLEButtonValueEditor(mapping: mapping, action: action))
    }

    @objc private func mappingChanged(_ notification: Notification) {
        reloadMappings()
    }

    private func reloadMappings() {
        navigationItem.rightBarButtonItem?.isEnabled = mapping.feature != nil && !availableActions.isEmpty
        tableView.reloadData()
    }
}

/// 使用通用表单手动编辑或录入外设键值。
private final class BLEButtonValueEditor: SettingsInputEditor {
    private let mapping: BLEButtonMapping
    private var awaitingFirstPress = true

    init(mapping: BLEButtonMapping, action: ButtonMappingOption) {
        self.mapping = mapping
        super.init(title: action.title, fieldLabel: "按键值", placeholder: "例如 05 11 02",
                   keyboard: .asciiCapable, text: mapping.value(for: action.target)?.buttonHex ?? "",
                   focusesInputOnAppearance: false) { text in
            guard let value = Data(buttonHex: text) else {
                throw ConfigurationError("请输入完整的十六进制键值。")
            }
            try mapping.assignTarget(value, to: action.target)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        field.autocapitalizationType = .allCharacters
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        mapping.startCapture(owner: self) { [weak self] value in
            guard let self, self.awaitingFirstPress else { return }
            self.awaitingFirstPress = false
            self.field.text = value.buttonHex
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        mapping.stopCapture(owner: self)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return "按键值"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        return "按下外设按键自动录入，也可以手动输入十六进制键值。"
    }
}

/// 查看当前外设、设置按键特征并搜索附近设备。
private final class BLEDeviceSettingsViewController: UITableViewController {
    private let mapping: BLEButtonMapping
    private var pendingDeviceID: UUID?

    private var isSwitchingDevice: Bool {
        guard let pendingDeviceID else { return false }
        return pendingDeviceID != mapping.selectedDeviceID
    }

    init(mapping: BLEButtonMapping) {
        self.mapping = mapping
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设备"
        let save = UIBarButtonItem(image: UIImage(systemName: "checkmark"), style: .done, target: self,
                                   action: #selector(saveDevice))
        save.accessibilityLabel = "保存设备"
        save.isEnabled = false
        navigationItem.rightBarButtonItem = save
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(search), for: .valueChanged)
        refreshControl = refresh
        NotificationCenter.default.addObserver(self, selector: #selector(mappingChanged(_:)),
                                               name: BLEButtonMapping.changed, object: mapping)
        search()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || navigationController == nil || navigationController?.isBeingDismissed == true {
            mapping.stopScanning()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return section == 1 ? "附近设备" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 1 {
            return mapping.deviceList.isEmpty ? nil : mapping.searchStatus
        }
        let status = mapping.status
        return status == "已连接" || status == "未连接" || status == mapping.searchStatus ? nil : status
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return section == 0 ? 2 : max(1, mapping.deviceList.count)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        if path.section == 0, path.row == 0 {
            cell.textLabel?.text = "当前设备"
            cell.detailTextLabel?.text = mapping.deviceName ?? "未绑定设备"
            cell.detailTextLabel?.lineBreakMode = .byTruncatingTail
            cell.selectionStyle = .none
        } else if path.section == 0 {
            cell.textLabel?.text = "按键特征"
            cell.detailTextLabel?.text = isSwitchingDevice ? "保存设备后设置" : (mapping.feature?.characteristic ?? "未选择")
            cell.detailTextLabel?.lineBreakMode = .byTruncatingMiddle
            cell.accessoryType = isSwitchingDevice ? .none : .disclosureIndicator
            cell.selectionStyle = isSwitchingDevice ? .none : .default
        } else {
            let devices = mapping.deviceList
            if devices.isEmpty {
                cell.textLabel?.text = mapping.searchStatus ?? "没有发现可连接的外设"
                cell.textLabel?.textColor = .secondaryLabel
                cell.textLabel?.numberOfLines = 0
                cell.selectionStyle = .none
            } else {
                let device = devices[path.row]
                cell.textLabel?.text = device.name
                cell.accessoryType = device.id == (pendingDeviceID ?? mapping.selectedDeviceID) ? .checkmark : .none
            }
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        if path.section == 0 {
            guard path.row == 1, !isSwitchingDevice else { return }
            showFeatures()
        } else {
            let devices = mapping.deviceList
            guard devices.indices.contains(path.row) else { return }
            let id = devices[path.row].id
            pendingDeviceID = id == mapping.selectedDeviceID && mapping.isConnected ? nil : id
            reloadDevices()
        }
    }

    private func showFeatures() {
        let features = mapping.features
        guard !features.isEmpty else {
            let message = mapping.isConnected ? mapping.status : "连接设备后可选择支持通知的特征。"
            let alert = UIAlertController(title: "按键特征", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        let editor = BLEButtonFeaturePicker(features: features, selected: mapping.feature) { [weak self] feature in
            guard let self else { return }
            self.mapping.selectFeature(feature)
            self.navigationController?.popViewController(animated: true)
        }
        navigationController?.pushViewController(editor, animated: true)
    }

    @objc private func search() {
        mapping.scan()
    }

    @objc private func saveDevice() {
        guard let pendingDeviceID else { return }
        guard mapping.connect(to: pendingDeviceID) else {
            reloadDevices()
            let alert = UIAlertController(title: "无法连接设备", message: "请重新搜索并选择设备。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        navigationController?.popViewController(animated: true)
    }

    @objc private func mappingChanged(_ notification: Notification) {
        if !mapping.isSearching { refreshControl?.endRefreshing() }
        reloadDevices()
    }

    private func reloadDevices() {
        navigationItem.rightBarButtonItem?.isEnabled = mapping.deviceList.contains { $0.id == pendingDeviceID }
        tableView.reloadData()
    }
}

/// 显示可订阅特征和对应的服务 UUID。
private final class BLEButtonFeaturePicker: UITableViewController {
    private let features: [BLEButtonMapping.Feature]
    private let selected: BLEButtonMapping.Feature?
    private let onSelect: (BLEButtonMapping.Feature) -> Void

    init(features: [BLEButtonMapping.Feature], selected: BLEButtonMapping.Feature?,
         onSelect: @escaping (BLEButtonMapping.Feature) -> Void) {
        self.features = features
        self.selected = selected
        self.onSelect = onSelect
        super.init(style: .insetGrouped)
        title = "按键特征"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return features.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let feature = features[path.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = feature.characteristic
        cell.textLabel?.numberOfLines = 0
        cell.detailTextLabel?.text = "服务 \(feature.service)"
        cell.detailTextLabel?.numberOfLines = 0
        cell.accessoryType = selected == feature ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        onSelect(features[path.row])
    }
}

/// 用可搜索的操作列表选择要添加的映射。
private final class ButtonActionPicker: UITableViewController, UISearchResultsUpdating {
    private static let reuseIdentifier = "ButtonActionChoice"
    private let actions: [ButtonMappingOption]
    private let onSelect: (ButtonMappingOption) -> Void
    private var visibleActions: [ButtonMappingOption]
    private let noResults = UILabel()

    init(actions: [ButtonMappingOption], onSelect: @escaping (ButtonMappingOption) -> Void) {
        self.actions = actions
        self.onSelect = onSelect
        visibleActions = actions
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "添加操作"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self,
                                                           action: #selector(cancel))
        let search = UISearchController(searchResultsController: nil)
        search.searchBar.placeholder = "搜索操作"
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        navigationItem.searchController = search
        navigationItem.preferredSearchBarPlacement = .stacked
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.reuseIdentifier)
        noResults.text = "未找到匹配的操作"
        noResults.textAlignment = .center
        noResults.textColor = .secondaryLabel
        noResults.font = .preferredFont(forTextStyle: .body)
        noResults.adjustsFontForContentSizeCategory = true
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return visibleActions.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.reuseIdentifier, for: path)
        var content = cell.defaultContentConfiguration()
        content.text = visibleActions[path.row].title
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        let action = visibleActions[path.row]
        navigationController?.presentingViewController?.dismiss(animated: true) { [onSelect] in
            onSelect(action)
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        let query = searchController.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        visibleActions = query.isEmpty ? actions : actions.filter { $0.title.localizedStandardContains(query) }
        tableView.backgroundView = visibleActions.isEmpty ? noResults : nil
        tableView.reloadData()
    }

    @objc private func cancel() {
        navigationController?.presentingViewController?.dismiss(animated: true)
    }
}

@MainActor
private func addButtonMappingItem(target: AnyObject, action: Selector) -> UIBarButtonItem {
    let item = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: target, action: action)
    item.accessibilityLabel = "添加操作"
    return item
}

private extension UITableViewController {
    func presentButtonEditor(_ editor: UIViewController) {
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .formSheet
        present(navigation, animated: true)
    }

    func chooseButtonAction(_ actions: [ButtonMappingOption], onSelect: @escaping (ButtonMappingOption) -> Void) {
        guard !actions.isEmpty else { return }
        let picker = ButtonActionPicker(actions: actions, onSelect: onSelect)
        let navigation = UINavigationController(rootViewController: picker)
        navigation.modalPresentationStyle = .fullScreen
        present(navigation, animated: true)
    }

    func deleteButtonMappingMenu(_ delete: @escaping () throws -> Void) -> UIContextMenuConfiguration {
        let remove = UIAction(title: "删除映射", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            do {
                try delete()
            } catch {
                let alert = UIAlertController(title: "删除映射失败", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                self?.present(alert, animated: true)
            }
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            return UIMenu(children: [remove])
        }
    }
}

