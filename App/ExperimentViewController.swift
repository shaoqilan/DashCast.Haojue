import UIKit

/// 展示投屏帧率与按键监听记录。
final class ExperimentViewController: UIViewController {
    weak var receiver: ReceiverViewController?
    private let clear = UIButton(type: .system)
    private let h264Passthrough = UISwitch()
    private let output = UITextView()
    private var rateLabels: [UILabel] = []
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
        let passthroughTitle = UILabel()
        passthroughTitle.text = "原始 H.264 直通"
        passthroughTitle.font = .preferredFont(forTextStyle: .body)
        passthroughTitle.adjustsFontForContentSizeCategory = true
        passthroughTitle.numberOfLines = 0
        h264Passthrough.accessibilityLabel = passthroughTitle.text
        h264Passthrough.addTarget(self, action: #selector(passthroughChanged), for: .valueChanged)
        let passthroughRow = UIStackView(arrangedSubviews: [passthroughTitle, h264Passthrough])
        passthroughRow.alignment = .center
        passthroughRow.spacing = 12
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
        let content = UIStackView(arrangedSubviews: [header, passthroughRow, ratesHeading, rates, eventsHeading, output])
        content.axis = .vertical
        content.spacing = 8
        content.setCustomSpacing(DashCastPageHeader.contentSpacing, after: header)
        content.setCustomSpacing(16, after: rates)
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
        h264Passthrough.isOn = receiver?.h264PassthroughEnabled ?? false
        updateFrameRates(nil)
        receiver?.setVideoFrameRateObserver { [weak self] sample in
            self?.updateFrameRates(sample)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        receiver?.setVideoFrameRateObserver(nil)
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

        for title in ["CarPlay 网络收帧", "主线程处理", "仪表转码", "直通输出", "投屏发送", "仪表拉取"] {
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
        let values = [counts.received, counts.processed, counts.encoded, counts.passthrough, counts.nonemptyReplies,
                      counts.nonemptyReplies + counts.emptyReplies]
        for (index, pair) in zip(rateLabels, values).enumerated() {
            let unit = index == values.count - 1 ? "次/秒" : "帧/秒"
            let rate = Double(pair.1) / sample.duration
            pair.0.text = "\(String(format: "%.1f", rate)) \(unit)"
        }
    }

    @objc private func passthroughChanged() {
        receiver?.setH264PassthroughEnabled(h264Passthrough.isOn)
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
