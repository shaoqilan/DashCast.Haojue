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

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "媒体按键"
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
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return section == 1 ? "操作" : nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return section == 0 ? 4 : actions.count + 1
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
        } else if path.row < actions.count {
            let action = actions[path.row]
            cell.textLabel?.text = action.title
            cell.detailTextLabel?.text = listener.binding(for: action)?.title
            cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
            cell.accessoryType = .disclosureIndicator
        } else {
            configureAddButtonCell(cell, enabled: actions.count < CarPlayButtonAction.allCases.count)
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
            if path.row < actions.count {
                edit(actions[path.row])
            } else {
                chooseButtonAction(CarPlayButtonAction.allCases.filter { listener.binding(for: $0) == nil },
                                   anchor: tableView.cellForRow(at: path)) { [weak self] action in
                    self?.edit(action)
                }
            }
        }
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt path: IndexPath) -> UISwipeActionsConfiguration? {
        guard path.section == 1, path.row < actions.count else { return nil }
        let action = actions[path.row]
        return deleteButtonMappingAction { [weak self] in
            guard let self else { return }
            try self.listener.assign(nil, to: action)
            self.tableView.reloadData()
        }
    }

    private func edit(_ action: CarPlayButtonAction) {
        let editor = ButtonMappingPicker(action: action, binding: listener.binding(for: action)) { [weak self] binding in
            guard let self else { return }
            try self.listener.assign(binding, to: action)
            self.tableView.reloadData()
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

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "蓝牙外设"
        NotificationCenter.default.addObserver(self, selector: #selector(mappingChanged(_:)), name: BLEButtonMapping.changed, object: mapping)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 3 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "设备"
        case 1: return mapping.deviceList.isEmpty ? nil : "可用设备"
        default: return "操作"
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 4
        case 1: return mapping.deviceList.count
        default: return actions.count + 1
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        switch path.section {
        case 0:
            switch path.row {
            case 0:
                cell.textLabel?.text = mapping.deviceName ?? "蓝牙外设"
                cell.detailTextLabel?.text = mapping.status
                cell.detailTextLabel?.adjustsFontSizeToFitWidth = true
                cell.selectionStyle = .none
            case 1:
                cell.textLabel?.text = mapping.deviceName == nil ? "搜索设备" : "更换设备"
                cell.textLabel?.textColor = .systemBlue
            case 2:
                cell.textLabel?.text = "按键特征"
                cell.detailTextLabel?.text = mapping.feature?.characteristic ?? "未选择"
                cell.detailTextLabel?.lineBreakMode = .byTruncatingMiddle
                cell.accessoryType = .disclosureIndicator
            default:
                cell.textLabel?.text = "收到的键值"
                cell.detailTextLabel?.text = mapping.latestValue?.buttonHex ?? "—"
                cell.detailTextLabel?.lineBreakMode = .byTruncatingTail
                cell.selectionStyle = .none
            }
        case 1:
            cell.textLabel?.text = mapping.deviceList[path.row].name
            cell.accessoryType = .disclosureIndicator
        default:
            if path.row < actions.count {
                let action = actions[path.row]
                cell.textLabel?.text = action.title
                cell.detailTextLabel?.text = mapping.bindings[action]?.buttonHex
                cell.detailTextLabel?.lineBreakMode = .byTruncatingTail
                cell.accessoryType = .disclosureIndicator
            } else {
                configureAddButtonCell(cell, enabled: mapping.feature != nil && actions.count < BLEButtonMapping.actions.count)
            }
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        let anchor = tableView.cellForRow(at: path)
        switch (path.section, path.row) {
        case (0, 1): mapping.scan()
        case (0, 2): selectFeature(anchor: anchor)
        case (1, _):
            mapping.connect(to: mapping.deviceList[path.row].id)
        case (2, _):
            if path.row < actions.count {
                edit(actions[path.row])
            } else if mapping.feature != nil {
                chooseButtonAction(BLEButtonMapping.actions.filter { mapping.bindings[$0] == nil }, anchor: anchor) { [weak self] action in
                    self?.edit(action)
                }
            }
        default: break
        }
    }

    override func tableView(_ tableView: UITableView,
                            trailingSwipeActionsConfigurationForRowAt path: IndexPath) -> UISwipeActionsConfiguration? {
        guard path.section == 2, path.row < actions.count else { return nil }
        let action = actions[path.row]
        return deleteButtonMappingAction { [weak self] in
            try self?.mapping.assign(nil, to: action)
        }
    }

    private func selectFeature(anchor: UIView?) {
        let alert = UIAlertController(title: "按键特征", message: mapping.features.isEmpty ? "连接设备后可选择支持通知的特征。" : nil,
                                      preferredStyle: mapping.features.isEmpty ? .alert : .actionSheet)
        for feature in mapping.features {
            let choice = UIAlertAction(title: "\(feature.service) / \(feature.characteristic)", style: .default) { [weak self] _ in
                self?.mapping.selectFeature(feature)
            }
            alert.addAction(choice)
        }
        alert.addAction(UIAlertAction(title: "关闭", style: .cancel))
        alert.popoverPresentationController?.sourceView = anchor ?? view
        alert.popoverPresentationController?.sourceRect = anchor?.bounds ?? view.bounds
        present(alert, animated: true)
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
        if current != nil {
            alert.addAction(UIAlertAction(title: "删除映射", style: .destructive) { [weak self] _ in
                guard let self else { return }
                self.mapping.onCapture = nil
                do { try self.mapping.assign(nil, to: action) }
                catch { self.showBindingError(error.localizedDescription, action: action) }
            })
        }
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
        tableView.reloadData()
    }
}

private func configureAddButtonCell(_ cell: UITableViewCell, enabled: Bool) {
    cell.textLabel?.text = "添加操作"
    cell.textLabel?.textColor = enabled ? .systemBlue : .tertiaryLabel
    cell.imageView?.image = UIImage(systemName: "plus.circle")
    cell.imageView?.tintColor = cell.textLabel?.textColor
    cell.selectionStyle = enabled ? .default : .none
}

private extension UITableViewController {
    func presentButtonEditor(_ editor: UIViewController) {
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .formSheet
        present(navigation, animated: true)
    }

    func chooseButtonAction(_ actions: [CarPlayButtonAction], anchor: UIView?,
                            onSelect: @escaping (CarPlayButtonAction) -> Void) {
        guard !actions.isEmpty else { return }
        let alert = UIAlertController(title: "添加操作", message: nil, preferredStyle: .actionSheet)
        for action in actions {
            alert.addAction(UIAlertAction(title: action.title, style: .default) { _ in onSelect(action) })
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.popoverPresentationController?.sourceView = anchor ?? view
        alert.popoverPresentationController?.sourceRect = anchor?.bounds ?? view.bounds
        present(alert, animated: true)
    }

    func deleteButtonMappingAction(_ delete: @escaping () throws -> Void) -> UISwipeActionsConfiguration {
        let remove = UIContextualAction(style: .destructive, title: "删除映射") { [weak self] _, _, complete in
            do {
                try delete()
                complete(true)
            } catch {
                complete(false)
                let alert = UIAlertController(title: "删除映射失败", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                self?.present(alert, animated: true)
            }
        }
        let configuration = UISwipeActionsConfiguration(actions: [remove])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}

