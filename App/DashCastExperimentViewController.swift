import UIKit

/// 展示私有 MediaRemote 接收测试，保留最近的原始命令记录。
final class DashCastExperimentViewController: UIViewController {
    private let probe = MediaRemoteCommandProbe()
    private let status = UILabel()
    private let countLabel = UILabel()
    private let toggle = UIButton(type: .system)
    private let output = UITextView()
    private let mode = UISegmentedControl(items: ["仅注册回调", "声明支持命令"])
    private var requested = false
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
        let header = DashCastPageHeader(title: "试验")
        let title = UILabel()
        title.text = "媒体按键接收"
        title.font = .preferredFont(forTextStyle: .headline)
        let hint = UILabel()
        hint.text = "选择模式后开启，操作仪表或耳机按键。声明模式会临时声明支持播放、暂停和上下曲，停止后恢复。两种模式均不设置 Now Playing；注册成功不代表可以全局监听。"
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0
        status.text = "测试未开启"
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.numberOfLines = 0
        status.accessibilityIdentifier = "mediaRemoteProbeStatus"
        countLabel.text = "已收到 0 条命令"
        countLabel.font = .preferredFont(forTextStyle: .footnote)
        toggle.configuration = .filled()
        toggle.setTitle("开启测试", for: .normal)
        toggle.addTarget(self, action: #selector(toggleProbe), for: .touchUpInside)
        let clear = UIButton(type: .system)
        clear.setTitle("清空记录", for: .normal)
        clear.addTarget(self, action: #selector(clearEntries), for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [toggle, clear])
        buttons.spacing = 16
        buttons.distribution = .fillEqually
        mode.selectedSegmentIndex = 1
        mode.accessibilityLabel = "媒体命令接收测试模式"
        let content = UIStackView(arrangedSubviews: [title, hint, mode, status, countLabel, buttons])
        content.axis = .vertical
        content.spacing = 14
        output.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        output.isEditable = false
        output.backgroundColor = .secondarySystemGroupedBackground
        output.layer.cornerRadius = 16
        output.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        output.text = "收到的命令将在这里显示。"
        output.accessibilityIdentifier = "mediaRemoteProbeCommands"
        for child in [header, content, output] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            content.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DashCastPageHeader.contentSpacing),
            content.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            output.topAnchor.constraint(equalTo: content.bottomAnchor, constant: 16),
            output.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            output.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            output.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        probe.onState = { [weak self] state, running in
            guard let self else { return }
            self.status.text = state
            self.requested = running || state == "正在加载接收接口…"
            self.mode.isEnabled = !self.requested
            self.toggle.setTitle(self.requested ? "停止测试" : "开启测试", for: .normal)
            RuntimeDiagnostics.shared.record("[媒体命令私有接口测试] " + state)
        }
        probe.onCommand = { [weak self] command, options, receivedAt in
            self?.record(command: command, options: options, receivedAt: receivedAt)
        }
    }

    /// 只响应手动操作，测试状态不跨 App 启动保存。
    @objc private func toggleProbe() {
        if requested { probe.stop() }
        else { probe.start(withSupportedCommands: mode.selectedSegmentIndex == 1) }
    }

    @objc private func clearEntries() {
        entries.removeAll()
        count = 0
        countLabel.text = "已收到 0 条命令"
        output.text = "收到的命令将在这里显示。"
    }

    /// 命令名采用 WebKit 的枚举顺序，未知编号仍显示原始值。
    private func record(command: UInt32, options: String, receivedAt: Date) {
        let names = ["播放", "暂停", "播放/暂停", "停止", "下一曲", "上一曲", "切换随机播放", "切换循环播放", "开始快进", "结束快进", "开始快退", "结束快退", "后退 15 秒", "前进 15 秒", "后退 30 秒", "前进 30 秒", "切换录制", "向前跳转", "向后跳转", "改变播放速度", "评分", "喜欢", "不喜欢", "书签", "跳到播放位置", "改变循环模式", "改变随机模式", "启用语言选项", "禁用语言选项"]
        let name = Int(command) < names.count ? names[Int(command)] : "未知命令"
        count += 1
        entries.insert("\(clock.string(from: receivedAt))  \(name)\n命令：\(command)（\(String(format: "0x%08X", command))）\n参数：\(options)", at: 0)
        if entries.count > 100 { entries.removeLast(entries.count - 100) }
        countLabel.text = "已收到 \(count) 条命令 · 显示最近 100 条"
        output.text = entries.joined(separator: "\n\n")
        output.setContentOffset(.zero, animated: false)
        RuntimeDiagnostics.shared.record("[媒体命令私有接口测试] 收到编号=\(command) 名称=\(name)；仅记录，未执行。")
    }
}
