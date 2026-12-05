import AVFoundation
import UIKit

/// 展示投屏帧率、音量对照和按键监听记录。
final class ExperimentViewController: UIViewController {
    private enum VolumeSource: String, CaseIterable {
        case kvo = "KVO"
        case system = "SystemVolumeDidChange"
        case legacy = "AVSystemController_SystemVolumeDidChangeNotification"

        var displayName: String {
            switch self {
            case .kvo: return "KVO"
            case .system: return "系统通知"
            case .legacy: return "旧版通知"
            }
        }
    }

    weak var receiver: ReceiverViewController?
    private let clear = UIButton(type: .system)
    private let output = UITextView()
    private var rateLabels: [UILabel] = []
    private let volumeSwitch = UISwitch()
    private let volumeCountsLabel = UILabel()
    private let volumeOutput = UITextView()
    private var volumeRun: UUID?
    private var volumeObservation: NSKeyValueObservation?
    private var volumeNotifications: [NSObjectProtocol] = []
    private var volumeCounts: [VolumeSource: Int] = [:]
    private var volumeEvents: [String] = []
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        clear.setTitle("清除", for: .normal)
        clear.accessibilityLabel = "清除按键监听记录"
        clear.addTarget(self, action: #selector(clearEvents), for: .touchUpInside)
        let header = DashCastPageHeader(title: "实验")
        let ratesHeading = makeSectionTitle("帧率")
        let eventsHeading = UIStackView(arrangedSubviews: [makeSectionTitle("按键日志"), clear])
        eventsHeading.alignment = .center
        let rates = makeFrameRatesPanel()
        output.font = .preferredFont(forTextStyle: .footnote)
        output.adjustsFontForContentSizeCategory = true
        output.isEditable = false
        output.backgroundColor = .secondarySystemGroupedBackground
        output.layer.cornerRadius = 16
        output.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        output.accessibilityIdentifier = "buttonListenerEvents"
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let volumePanel = makeVolumePanel()
        let content = UIStackView(arrangedSubviews: [header, ratesHeading, rates, volumePanel, eventsHeading, output])
        content.axis = .vertical
        content.spacing = 8
        content.setCustomSpacing(DashCastPageHeader.contentSpacing, after: header)
        content.setCustomSpacing(16, after: rates)
        content.setCustomSpacing(16, after: volumePanel)
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        let fillPage = content.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -36)
        fillPage.priority = .defaultHigh
        NSLayoutConstraint.activate([
            fillPage,
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
            clear.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            clear.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            output.heightAnchor.constraint(greaterThanOrEqualToConstant: 160)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(eventsDidChange(_:)),
            name: CarPlayButtonListener.eventsChanged, object: DashCastAutomationAccess.buttonListener)
        updateEvents()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateFrameRates(nil)
        receiver?.setVideoFrameRateObserver { [weak self] sample in
            self?.updateFrameRates(sample)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        receiver?.setVideoFrameRateObserver(nil)
    }

    deinit {
        volumeObservation?.invalidate()
        volumeNotifications.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func makeVolumePanel() -> UIStackView {
        volumeSwitch.accessibilityLabel = "音量监听"
        volumeSwitch.addTarget(self, action: #selector(volumeListeningChanged), for: .valueChanged)
        let heading = UIStackView(arrangedSubviews: [makeSectionTitle("音量监听"), UIView(), volumeSwitch])
        heading.alignment = .center
        volumeCountsLabel.font = .preferredFont(forTextStyle: .footnote)
        volumeCountsLabel.adjustsFontForContentSizeCategory = true
        volumeCountsLabel.textColor = .secondaryLabel
        volumeCountsLabel.numberOfLines = 0
        updateVolumeCounts()
        volumeOutput.font = .preferredFont(forTextStyle: .footnote)
        volumeOutput.adjustsFontForContentSizeCategory = true
        volumeOutput.isEditable = false
        volumeOutput.backgroundColor = .secondarySystemGroupedBackground
        volumeOutput.layer.cornerRadius = 16
        volumeOutput.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        volumeOutput.accessibilityLabel = "音量监听日志"
        volumeOutput.text = "开启后可切到其他页面或锁屏，返回这里查看记录。"
        volumeOutput.heightAnchor.constraint(equalToConstant: 112).isActive = true
        let panel = UIStackView(arrangedSubviews: [heading, volumeCountsLabel, volumeOutput])
        panel.axis = .vertical
        panel.spacing = 8
        return panel
    }

    @objc private func volumeListeningChanged() {
        if volumeSwitch.isOn {
            startVolumeListening()
        } else {
            volumeRun = nil
            volumeObservation?.invalidate()
            volumeObservation = nil
            volumeNotifications.forEach { NotificationCenter.default.removeObserver($0) }
            volumeNotifications.removeAll()
            DiagnosticFileLog.shared.append("[音量监听] 已停止")
        }
    }

    /// 仅注册观察，保留未去重的回调供前台和锁屏对照。
    private func startVolumeListening() {
        guard volumeRun == nil else { return }
        let run = UUID()
        volumeRun = run
        volumeCounts.removeAll()
        updateVolumeCounts()
        let session = AVAudioSession.sharedInstance()
        let initial = String(format: "%.3f", session.outputVolume)
        volumeEvents = ["\(clock.string(from: Date()))  开始监听 · 当前音量 \(initial)"]
        volumeOutput.text = volumeEvents[0]
        volumeOutput.setContentOffset(.zero, animated: false)
        DiagnosticFileLog.shared.append("[音量监听] 开始 · 当前音量 \(initial)")

        volumeObservation = session.observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
            let time = Date()
            let old = change.oldValue.map { String(format: "%.3f", $0) } ?? "—"
            let new = change.newValue.map { String(format: "%.3f", $0) } ?? "—"
            DispatchQueue.main.async { [weak self] in
                self?.recordVolumeEvent(.kvo, detail: "\(old) → \(new)", at: time, run: run)
            }
        }
        volumeNotifications = [VolumeSource.system, .legacy].map { source in
            NotificationCenter.default.addObserver(forName: Notification.Name(source.rawValue), object: nil, queue: nil) { [weak self] note in
                let time = Date()
                let info = note.userInfo
                let value = (info?["Volume"] ?? info?["AVSystemController_AudioVolumeNotificationParameter"]) as? NSNumber
                let reason = (info?["Reason"] ?? info?["AVSystemController_AudioVolumeChangeReasonNotificationParameter"]) as? String
                let volume = value.map { String(format: "%.3f", $0.doubleValue) } ?? "无音量值"
                let detail = reason.map { "\(volume) · \($0)" } ?? volume
                DispatchQueue.main.async { [weak self] in
                    self?.recordVolumeEvent(source, detail: detail, at: time, run: run)
                }
            }
        }
    }

    private func recordVolumeEvent(_ source: VolumeSource, detail: String, at time: Date, run: UUID) {
        guard volumeRun == run else { return }
        volumeCounts[source, default: 0] += 1
        updateVolumeCounts()
        let stamp = clock.string(from: time)
        volumeEvents.insert("\(stamp)  \(source.displayName) · \(detail)", at: 0)
        if volumeEvents.count > 30 { volumeEvents.removeLast() }
        volumeOutput.text = volumeEvents.joined(separator: "\n")
        DiagnosticFileLog.shared.append("[音量监听] 回调时间=\(stamp) \(source.rawValue) · \(detail)")
    }

    private func updateVolumeCounts() {
        volumeCountsLabel.text = VolumeSource.allCases.map { "\($0.displayName) \(volumeCounts[$0, default: 0])" }.joined(separator: "   ")
    }

    private func makeSectionTitle(_ title: String) -> UILabel {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityTraits.insert(.header)
        return label
    }

    private func makeFrameRatesPanel() -> UIStackView {
        let panel = UIStackView()
        panel.axis = .vertical
        panel.spacing = 10
        panel.isLayoutMarginsRelativeArrangement = true
        panel.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)
        panel.backgroundColor = .secondarySystemGroupedBackground
        panel.layer.cornerRadius = 16

        for title in ["CarPlay 网络收帧", "主线程处理", "仪表转码", "投屏发送", "仪表拉取"] {
            let label = UILabel()
            label.text = title
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.adjustsFontForContentSizeCategory = true
            let rate = UILabel()
            rate.text = "—"
            rate.textColor = .secondaryLabel
            let digits = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
            rate.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: digits)
            rate.adjustsFontForContentSizeCategory = true
            rate.setContentCompressionResistancePriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [label, rate])
            row.spacing = 12
            row.alignment = .firstBaseline
            panel.addArrangedSubview(row)
            rateLabels.append(rate)
        }
        return panel
    }

    private func updateFrameRates(_ sample: VideoFrameDiagnostics.Sample?) {
        guard let sample else {
            rateLabels.forEach { $0.text = "—" }
            return
        }
        guard sample.duration >= 1 else { return }
        let counts = sample.counts
        let values = [counts.received, counts.processed, counts.encoded, counts.nonemptyReplies,
                      counts.nonemptyReplies + counts.emptyReplies]
        for (index, pair) in zip(rateLabels, values).enumerated() {
            let unit = index == values.count - 1 ? "次/秒" : "帧/秒"
            let rate = Double(pair.1) / sample.duration
            pair.0.text = "\(String(format: "%.1f", rate)) \(unit)"
        }
    }

    @objc private func eventsDidChange(_ notification: Notification) {
        updateEvents()
    }

    @objc private func clearEvents() {
        DashCastAutomationAccess.buttonListener.clearEvents()
    }

    private func updateEvents() {
        let events = DashCastAutomationAccess.buttonListener.events
        clear.isEnabled = !events.isEmpty
        if events.isEmpty {
            output.text = "暂无按键记录。"
            output.setContentOffset(.zero, animated: false)
            return
        }
        let offset = output.contentOffset
        output.text = events.map { event in
            let gesture = event.binding.doubleClick ? "双击" : "单击"
            let summary = event.action.map { "\($0.title) · \(event.result)" } ?? event.result
            return "\(clock.string(from: event.time))  \(event.binding.button.title) · \(gesture)\n\(summary)"
        }.joined(separator: "\n\n")
        output.setContentOffset(offset, animated: false)
    }
}
