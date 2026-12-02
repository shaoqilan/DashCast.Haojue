import UIKit

/// 显示真实媒体按键事件，并允许将收到的命令映射为 CarPlay 操作。
final class MediaButtonTestViewController: UIViewController {
    var onShortcutRequest: ((CarPlayShortcut) -> Bool)?
    private let session = MediaButtonTestSession()
    private let mappingSwitch = UISwitch()
    private let privateProbe = PrivateMediaCommandProbe()
    private let privateStrategy = UISegmentedControl(items: ["仅注册", "主动激活", "系统后备"])
    private let privateStatus = UILabel()
    private let privateToggle = UIButton(type: .system)
    private let privateOutput = UITextView()
    private var privateEntries: [String] = []
    private let status = UILabel()
    private let countLabel = UILabel()
    private let toggle = UIButton(type: .system)
    private let output = UITextView()
    private var count = 0
    private var entries: [String] = []
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let header = DashCastPageHeader(title: "实验")
        let hint = UILabel()
        hint.text = "开启测试会播放静音并接管媒体按键，可能暂停其他音乐。其他音乐 App 接管播放后，可能收不到按键。仅记录系统分发给本 App 的命令及音量变化。"
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0
        status.text = "测试未开启"
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.numberOfLines = 0
        status.accessibilityIdentifier = "mediaButtonTestStatus"
        countLabel.font = .preferredFont(forTextStyle: .footnote)
        toggle.configuration = .filled()
        toggle.setTitle("开启测试", for: .normal)
        toggle.addTarget(self, action: #selector(toggleTest), for: .touchUpInside)
        let clear = UIButton(type: .system)
        clear.setTitle("清空记录", for: .normal)
        clear.addTarget(self, action: #selector(clearEntries), for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [toggle, clear])
        buttons.spacing = 16
        buttons.distribution = .fillEqually
        let mappingTitle = UILabel()
        mappingTitle.text = "映射到 CarPlay"
        mappingTitle.font = .preferredFont(forTextStyle: .subheadline)
        mappingSwitch.isOn = session.mapsButtonsToCarPlay
        mappingSwitch.accessibilityLabel = "媒体按键映射到 CarPlay"
        mappingSwitch.addTarget(self, action: #selector(updateMapping), for: .valueChanged)
        let mappingRow = UIStackView(arrangedSubviews: [mappingTitle, mappingSwitch])
        mappingRow.alignment = .center
        let mappingHint = UILabel()
        mappingHint.text = "上一曲 → 上一项 · 下一曲 → 下一项\n播放/暂停 → 确认；仅在测试开启且 CarPlay 就绪时生效。"
        mappingHint.font = .preferredFont(forTextStyle: .footnote)
        mappingHint.textColor = .secondaryLabel
        mappingHint.numberOfLines = 0
        let content = UIStackView(arrangedSubviews: [hint, mappingRow, mappingHint, status, countLabel, buttons])
        content.axis = .vertical
        content.spacing = 14
        output.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        output.isEditable = false
        output.backgroundColor = .secondarySystemGroupedBackground
        output.layer.cornerRadius = 16
        output.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        output.accessibilityIdentifier = "mediaButtonTestEvents"
        clearEntries()
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        let sections = UIStackView(arrangedSubviews: [content, output, makePrivateProbeSection()])
        sections.axis = .vertical
        sections.spacing = 24
        sections.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(sections)
        output.heightAnchor.constraint(equalToConstant: 220).isActive = true
        for child in [header, scroll] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DashCastPageHeader.contentSpacing),
            scroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            sections.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            sections.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            sections.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            sections.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            sections.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        session.onShortcutRequest = { [weak self] shortcut in
            return self?.onShortcutRequest?(shortcut) ?? false
        }
        session.onState = { [weak self] state in
            guard let self else { return }
            self.status.text = state
            self.refreshTestControls()
        }
        session.onEvent = { [weak self] name, detail, receivedAt in
            self?.record(name: name, detail: detail, receivedAt: receivedAt)
        }
        privateProbe.onShortcutRequest = { [weak self] shortcut in
            return self?.onShortcutRequest?(shortcut) ?? false
        }
        privateProbe.onState = { [weak self] state in
            self?.privateStatus.text = state
            self?.refreshTestControls()
        }
        privateProbe.onEvent = { [weak self] message in self?.recordPrivateEvent(message) }
        refreshTestControls()
    }

    /// 独立验证区放在原始按键记录下方，不替换上方静音测试及 CarPlay 映射。
    private func makePrivateProbeSection() -> UIView {
        let heading = UILabel()
        heading.text = "主动接管验证"
        heading.font = .systemFont(ofSize: 17, weight: .medium)
        heading.accessibilityTraits.insert(.header)
        let hint = UILabel()
        hint.text = "先播放其他音乐，再开启验证。此模式不播放静音，尝试接收媒体按键；观察音乐是否继续、下方是否收到记录。两种测试需分别启动，不能同时运行。沿用上方 CarPlay 映射开关。方法可能改变播放目标，是否可用需真机验证。"
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0
        privateStrategy.selectedSegmentIndex = PrivateMediaCommandProbe.Strategy.becomeActive.rawValue
        privateStrategy.accessibilityLabel = "主动接管验证方式"
        privateStatus.text = "验证未开启"
        privateStatus.font = .preferredFont(forTextStyle: .footnote)
        privateStatus.numberOfLines = 0
        privateStatus.accessibilityIdentifier = "privateMediaProbeStatus"
        privateToggle.configuration = .filled()
        privateToggle.setTitle("开始验证", for: .normal)
        privateToggle.addTarget(self, action: #selector(togglePrivateProbe), for: .touchUpInside)
        let clear = UIButton(type: .system)
        clear.setTitle("清空验证记录", for: .normal)
        clear.addTarget(self, action: #selector(clearPrivateEntries), for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [privateToggle, clear])
        buttons.distribution = .fillEqually
        buttons.spacing = 12
        privateOutput.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        privateOutput.isEditable = false
        privateOutput.backgroundColor = .secondarySystemGroupedBackground
        privateOutput.layer.cornerRadius = 16
        privateOutput.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        privateOutput.heightAnchor.constraint(equalToConstant: 220).isActive = true
        privateOutput.accessibilityIdentifier = "privateMediaProbeEvents"
        clearPrivateEntries()
        let section = UIStackView(arrangedSubviews: [heading, hint, privateStrategy, privateStatus, buttons, privateOutput])
        section.axis = .vertical
        section.spacing = 12
        return section
    }

    /// 共用系统媒体入口的两个验证互斥；清理失败时只保留停止入口。
    private func refreshTestControls() {
        toggle.setTitle(session.needsStop ? "停止测试" : "开启测试", for: .normal)
        toggle.isEnabled = !privateProbe.needsStop
        privateToggle.setTitle(privateProbe.needsStop ? "停止验证" : "开始验证", for: .normal)
        privateToggle.isEnabled = !session.needsStop
        privateStrategy.isEnabled = !session.needsStop && !privateProbe.needsStop
    }

    @objc private func togglePrivateProbe() {
        guard !session.needsStop else { return }
        if privateProbe.needsStop {
            privateProbe.stop()
        } else if let strategy = PrivateMediaCommandProbe.Strategy(rawValue: privateStrategy.selectedSegmentIndex) {
            privateProbe.mapsButtonsToCarPlay = mappingSwitch.isOn
            privateProbe.start(strategy: strategy)
        }
        refreshTestControls()
    }

    @objc private func clearPrivateEntries() {
        privateEntries.removeAll()
        privateOutput.text = "方法探测、调用返回、真实按键与清理结果将在这里显示。"
    }

    private func recordPrivateEvent(_ message: String) {
        privateEntries.insert("\(clock.string(from: Date()))  \(message)", at: 0)
        if privateEntries.count > 100 { privateEntries.removeLast(privateEntries.count - 100) }
        privateOutput.text = privateEntries.joined(separator: "\n\n")
        privateOutput.setContentOffset(.zero, animated: false)
    }

    /// 映射开关只改变本次测试行为；关闭后恢复原静音播放器测试逻辑。
    @objc private func updateMapping() {
        session.mapsButtonsToCarPlay = mappingSwitch.isOn
        privateProbe.mapsButtonsToCarPlay = mappingSwitch.isOn
        RuntimeDiagnostics.shared.record("[媒体按键测试] CarPlay 映射" + (mappingSwitch.isOn ? "已开启" : "已关闭"))
    }

    /// 切换标签页保留测试，重启 App 后默认关闭。
    @objc private func toggleTest() {
        guard !privateProbe.needsStop else { return }
        if session.needsStop { session.stop() }
        else { session.start() }
    }

    @objc private func clearEntries() {
        entries.removeAll()
        count = 0
        countLabel.text = "已收到 0 条事件"
        output.text = "收到的按键和音量变化将在这里显示。"
    }

    private func record(name: String, detail: String, receivedAt: Date) {
        count += 1
        entries.insert("\(clock.string(from: receivedAt))  \(name)\n\(detail)", at: 0)
        if entries.count > 100 { entries.removeLast(entries.count - 100) }
        countLabel.text = "已收到 \(count) 条事件 · 显示最近 \(entries.count) 条"
        output.text = entries.joined(separator: "\n\n")
        output.setContentOffset(.zero, animated: false)
        RuntimeDiagnostics.shared.record("[媒体按键测试] \(name) \(detail)")
    }
}
