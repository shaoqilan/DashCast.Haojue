import UIKit

/// 显示真实媒体按键事件，并允许将收到的命令映射为 CarPlay 操作。
final class MediaButtonTestViewController: UIViewController {
    var onShortcutRequest: ((CarPlayShortcut) -> Bool)?
    private let session = MediaButtonTestSession()
    private let mappingSwitch = UISwitch()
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
        let sections = UIStackView(arrangedSubviews: [content, output])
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
            self.toggle.setTitle(self.session.needsStop ? "停止测试" : "开启测试", for: .normal)
        }
        session.onEvent = { [weak self] name, detail, receivedAt in
            self?.record(name: name, detail: detail, receivedAt: receivedAt)
        }
    }

    /// 映射开关只改变本次测试行为；关闭后恢复原静音播放器测试逻辑。
    @objc private func updateMapping() {
        session.mapsButtonsToCarPlay = mappingSwitch.isOn
        RuntimeDiagnostics.shared.record("[媒体按键测试] CarPlay 映射" + (mappingSwitch.isOn ? "已开启" : "已关闭"))
    }

    /// 由页面按钮和快捷指令共用，先接好事件记录再启动测试。
    func startTest() throws {
        loadViewIfNeeded()
        try session.start()
    }

    /// 切换标签页保留测试，重启 App 后默认关闭。
    @objc private func toggleTest() {
        if session.needsStop {
            session.stop()
        } else {
            // 启动失败已由会话发布到页面状态。
            try? startTest()
        }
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
