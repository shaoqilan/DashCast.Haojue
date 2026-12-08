import AVFoundation
import UIKit
import UniformTypeIdentifiers

/// 展示导航信息、音量回调和按键监听记录。
final class ExperimentViewController: UIViewController, UIDocumentPickerDelegate {
    private enum VolumeSource: String, CaseIterable {
        case kvo = "KVO"
        case system = "SystemVolumeDidChange"
        case legacy = "AVSystemController_SystemVolumeDidChangeNotification"

        var displayName: String {
            switch self {
            case .kvo: return "KVO"
            case .system: return "SystemVolumeDidChange"
            case .legacy: return "旧版通知"
            }
        }
    }

    private let clear = UIButton(type: .system)
    private let output = UITextView()
    private let volumeCountsLabel = UILabel()
    private let volumeOutput = UITextView()
    private let routeGuidance: RouteGuidanceManager
    private let navigationProjection: RouteGuidanceProjection
    private lazy var navigationPanel = RouteGuidanceExperimentView(manager: routeGuidance, projection: navigationProjection)
    private var volumeObservation: NSKeyValueObservation?
    private var volumeNotifications: [NSObjectProtocol] = []
    private var volumeCounts: [VolumeSource: Int] = [:]
    private var distinctVolumeCounts: [VolumeSource: Int] = [:]
    private var lastVolumes: [VolumeSource: Float] = [:]
    private var volumeEvents: [String] = []
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    init(receiver: ReceiverViewController) {
        routeGuidance = receiver.routeGuidance
        navigationProjection = receiver.routeGuidanceProjection
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func stopNavigationProjection() {
        navigationProjection.stop()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationPanel.onImportTheme = { [weak self] in self?.chooseTheme() }
        view.backgroundColor = .systemGroupedBackground
        clear.setTitle("清除", for: .normal)
        clear.accessibilityLabel = "清除按键监听记录"
        clear.addTarget(self, action: #selector(clearEvents), for: .touchUpInside)
        let header = DashCastPageHeader(title: "实验")
        let eventsHeading = UIStackView(arrangedSubviews: [makeSectionTitle("按键日志"), clear])
        eventsHeading.alignment = .center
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
        let content = UIStackView(arrangedSubviews: [header, navigationPanel, volumePanel, eventsHeading, output])
        content.axis = .vertical
        content.spacing = 8
        content.setCustomSpacing(DashCastPageHeader.contentSpacing, after: header)
        content.setCustomSpacing(16, after: navigationPanel)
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
        navigationPanel.setPreviewVisible(true)
        startVolumeListening()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        navigationPanel.setPreviewVisible(false)
    }

    private func chooseTheme() {
        let theme = UTType(exportedAs: "com.darklyloner.dashcast.instrument-theme", conformingTo: .zip)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [theme, .zip], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let source = urls.first else { return }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            try navigationProjection.installTheme(source)
        } catch {
            let alert = UIAlertController(title: "主题导入失败", message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            if presentedViewController === controller {
                controller.dismiss(animated: true) { [weak self] in self?.present(alert, animated: true) }
            } else {
                present(alert, animated: true)
            }
        }
    }

    deinit {
        volumeObservation?.invalidate()
        volumeNotifications.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func makeVolumePanel() -> UIStackView {
        let heading = makeSectionTitle("音量回调记录")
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
        volumeOutput.heightAnchor.constraint(equalToConstant: 112).isActive = true
        let panel = UIStackView(arrangedSubviews: [heading, volumeCountsLabel, volumeOutput])
        panel.axis = .vertical
        panel.spacing = 8
        return panel
    }

    /// 首次进入实验页时注册一次，保留未去重回调供前台和锁屏对照。
    private func startVolumeListening() {
        guard volumeObservation == nil else { return }
        let session = AVAudioSession.sharedInstance()
        let currentVolume = session.outputVolume
        lastVolumes[.kvo] = currentVolume
        let initial = String(format: "%.3f", currentVolume)
        volumeEvents = ["\(clock.string(from: Date()))  开始监听 · 当前音量 \(initial)"]
        volumeOutput.text = volumeEvents[0]
        volumeOutput.setContentOffset(.zero, animated: false)
        DiagnosticFileLog.shared.append("[音量监听] 开始 · 当前音量 \(initial)")

        volumeObservation = session.observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
            let time = Date()
            let volume = change.newValue
            let old = change.oldValue.map { String(format: "%.3f", $0) } ?? "—"
            let new = volume.map { String(format: "%.3f", $0) } ?? "—"
            DispatchQueue.main.async { [weak self] in
                self?.recordVolumeEvent(.kvo, volume: volume, detail: "\(old) → \(new)", at: time)
            }
        }
        volumeNotifications = [VolumeSource.system, .legacy].map { source in
            NotificationCenter.default.addObserver(forName: Notification.Name(source.rawValue), object: nil, queue: nil) { [weak self] note in
                let time = Date()
                let info = note.userInfo
                let value = (info?["Volume"] ?? info?["AVSystemController_AudioVolumeNotificationParameter"]) as? NSNumber
                let numericVolume = value?.floatValue
                let reason = (info?["Reason"] ?? info?["AVSystemController_AudioVolumeChangeReasonNotificationParameter"]) as? String
                let volume = value.map { String(format: "%.3f", $0.doubleValue) } ?? "无音量值"
                let detail = reason.map { "\(volume) · \($0)" } ?? volume
                DispatchQueue.main.async { [weak self] in
                    self?.recordVolumeEvent(source, volume: numericVolume, detail: detail, at: time)
                }
            }
        }
    }

    private func recordVolumeEvent(_ source: VolumeSource, volume: Float?, detail: String, at time: Date) {
        volumeCounts[source, default: 0] += 1
        var duplicate = false
        if let volume {
            duplicate = lastVolumes[source].map { abs($0 - volume) < 0.0001 } ?? false
            if !duplicate {
                lastVolumes[source] = volume
                distinctVolumeCounts[source, default: 0] += 1
            }
        }
        updateVolumeCounts()
        let stamp = clock.string(from: time)
        let suffix = duplicate ? " · 重复" : ""
        volumeEvents.insert("\(stamp)  \(source.displayName) · \(detail)\(suffix)", at: 0)
        if volumeEvents.count > 30 { volumeEvents.removeLast() }
        volumeOutput.text = volumeEvents.joined(separator: "\n")
        DiagnosticFileLog.shared.append("[音量监听] 回调时间=\(stamp) \(source.rawValue) · \(detail)\(suffix)")
    }

    private func updateVolumeCounts() {
        volumeCountsLabel.text = VolumeSource.allCases.map { source in
            return "\(source.displayName)  原始 \(volumeCounts[source, default: 0]) · 去重 \(distinctVolumeCounts[source, default: 0])"
        }.joined(separator: "\n")
    }

    private func makeSectionTitle(_ title: String) -> UILabel {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityTraits.insert(.header)
        return label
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
            let summary = event.actionTitle.map { "\($0) · \(event.result)" } ?? event.result
            return "\(clock.string(from: event.time))  \(event.inputTitle)\n\(summary)"
        }.joined(separator: "\n\n")
        output.setContentOffset(offset, animated: false)
    }
}
