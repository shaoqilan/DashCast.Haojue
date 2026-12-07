import UIKit

/// 媒体按键设置及已分配的操作。
final class MediaButtonSettingsViewController: UITableViewController {
    private let listener = DashCastAutomationAccess.buttonListener
    private let volume = UISwitch()
    private let resume = UISwitch()
    private let feedback = UISwitch()
    var onResumeChanged: ((Bool) -> Void)?

    private var actions: [CarPlayButtonAction] {
        return CarPlayButtonAction.allCases.filter { listener.binding(for: $0) != nil }
    }

    private var availableActions: [CarPlayButtonAction] {
        return CarPlayButtonAction.allCases.filter { listener.binding(for: $0) == nil }
    }

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "媒体按键"
        navigationItem.rightBarButtonItem = addButtonMappingItem(target: self, action: #selector(addMapping))
        for (control, label) in [(volume, "音量按键"), (resume, "恢复播放"), (feedback, "按键提示")] {
            control.accessibilityLabel = label
            control.onTintColor = .systemBlue
            control.addTarget(self, action: #selector(preferenceChanged(_:)), for: .valueChanged)
        }
        volume.isOn = listener.isVolumeListeningPreferred
        resume.isOn = InstrumentSettings.isPlaybackResumeEnabled()
        feedback.isOn = listener.isButtonFeedbackEnabled
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        reloadMappings()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return section == 1 ? "操作" : nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return section == 0 ? 4 : actions.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        if path.section == 0 {
            let controls: [UISwitch?] = [volume, resume, nil, feedback]
            if let control = controls[path.row] {
                cell.textLabel?.text = control.accessibilityLabel
                cell.accessoryView = control
                cell.selectionStyle = .none
            } else {
                let interval = DoubleClickSettingsEditor.intervalTitle(listener.doubleClickIntervalMilliseconds)
                cell.textLabel?.text = "按键双击"
                cell.detailTextLabel?.text = listener.keepsSingleClickOnDoubleClick ? "\(interval) · 单击保留" : interval
                cell.accessoryType = .disclosureIndicator
            }
        } else {
            let action = actions[path.row]
            cell.textLabel?.text = action.title
            cell.detailTextLabel?.text = listener.binding(for: action)?.title
            cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        if path.section == 0, path.row == 2 {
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
            try self.listener.assign(nil, to: action)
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

    private func edit(_ action: CarPlayButtonAction) {
        let editor = ButtonMappingPicker(action: action, binding: listener.binding(for: action)) { [weak self] binding in
            guard let self else { return }
            try self.listener.assign(binding, to: action)
            self.reloadMappings()
        }
        presentButtonEditor(editor)
    }

    @objc private func preferenceChanged(_ control: UISwitch) {
        switch control {
        case volume: listener.setVolumeListening(control.isOn, savePreference: true)
        case resume:
            InstrumentSettings.setPlaybackResumeEnabled(control.isOn)
            if !control.isOn { listener.cancelPlaybackResume() }
            onResumeChanged?(control.isOn)
        case feedback: listener.isButtonFeedbackEnabled = control.isOn
        default: break
        }
    }
}

/// 蓝牙连接、通知特征和已分配的外设操作。
final class BLEButtonSettingsViewController: UITableViewController {
    private let mapping = BLEButtonMapping.shared

    private var actions: [CarPlayButtonAction] {
        return BLEButtonMapping.actions.filter { mapping.bindings[$0] != nil }
    }

    private var availableActions: [CarPlayButtonAction] {
        return BLEButtonMapping.actions.filter { mapping.bindings[$0] == nil }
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
            cell.detailTextLabel?.text = mapping.bindings[action]?.buttonHex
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
            try self?.mapping.assign(nil, to: action)
        }
    }

    private func showDevices() {
        let editor = BLEDeviceSettingsViewController(mapping: mapping)
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        navigation.presentationController?.delegate = editor
        present(navigation, animated: true)
    }

    private func edit(_ action: CarPlayButtonAction, suggestedValue: String? = nil) {
        let current = mapping.bindings[action]
        let alert = UIAlertController(title: action.title, message: "按下外设按键自动录入，也可以输入十六进制键值。", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "例如 05 11 02"
            field.text = suggestedValue ?? current?.buttonHex
            field.autocorrectionType = .no
            field.autocapitalizationType = .allCharacters
        }
        var awaitingFirstPress = true
        mapping.onCapture = { [weak alert] value in
            guard awaitingFirstPress, let field = alert?.textFields?.first else { return }
            awaitingFirstPress = false
            field.text = value.buttonHex
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.mapping.onCapture = nil
        })
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            self.mapping.onCapture = nil
            let text = alert?.textFields?.first?.text ?? ""
            guard let value = Data(buttonHex: text) else {
                self.showBindingError("请输入完整的十六进制键值。", action: action, value: text)
                return
            }
            do { try self.mapping.assign(value, to: action) }
            catch { self.showBindingError(error.localizedDescription, action: action, value: text) }
        })
        present(alert, animated: true)
    }

    private func showBindingError(_ message: String, action: CarPlayButtonAction, value: String? = nil) {
        let alert = UIAlertController(title: "按键映射", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "返回编辑", style: .default) { [weak self] _ in
            self?.edit(action, suggestedValue: value)
        })
        present(alert, animated: true)
    }

    @objc private func mappingChanged(_ notification: Notification) {
        reloadMappings()
    }

    private func reloadMappings() {
        navigationItem.rightBarButtonItem?.isEnabled = mapping.feature != nil && !availableActions.isEmpty
        tableView.reloadData()
    }
}

/// 在弹窗中配置已绑定的外设并搜索附近设备。
private final class BLEDeviceSettingsViewController: UITableViewController, UIAdaptivePresentationControllerDelegate {
    private let mapping: BLEButtonMapping

    init(mapping: BLEButtonMapping) {
        self.mapping = mapping
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设备"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self,
                                                           action: #selector(close))
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(search), for: .valueChanged)
        refreshControl = refresh
        NotificationCenter.default.addObserver(self, selector: #selector(mappingChanged(_:)),
                                               name: BLEButtonMapping.changed, object: mapping)
        search()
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
        return section == 0 ? 1 : max(1, mapping.deviceList.count)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        if path.section == 0 {
            cell.textLabel?.text = "按键特征"
            cell.detailTextLabel?.text = mapping.feature?.characteristic ?? "未选择"
            cell.detailTextLabel?.lineBreakMode = .byTruncatingMiddle
            cell.accessoryType = .disclosureIndicator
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
                cell.accessoryType = device.id == mapping.selectedDeviceID ? .checkmark : .none
            }
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        if path.section == 0 {
            showFeatures()
        } else {
            let devices = mapping.deviceList
            guard devices.indices.contains(path.row) else { return }
            mapping.connect(to: devices[path.row].id)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        mapping.stopScanning()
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

    @objc private func close() {
        mapping.stopScanning()
        dismiss(animated: true)
    }

    @objc private func mappingChanged(_ notification: Notification) {
        if !mapping.isSearching { refreshControl?.endRefreshing() }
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
    private let actions: [CarPlayButtonAction]
    private let onSelect: (CarPlayButtonAction) -> Void
    private var visibleActions: [CarPlayButtonAction]
    private let noResults = UILabel()

    init(actions: [CarPlayButtonAction], onSelect: @escaping (CarPlayButtonAction) -> Void) {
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

    func chooseButtonAction(_ actions: [CarPlayButtonAction], onSelect: @escaping (CarPlayButtonAction) -> Void) {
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

