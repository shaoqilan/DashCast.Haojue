import UIKit

/// 展示按键监听器最近的输入和处理结果。
final class ExperimentViewController: UIViewController {
    private let clear = UIButton(type: .system)
    private let output = UITextView()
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
        let header = DashCastPageHeader(title: "实验", trailingView: clear)
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        output.font = .preferredFont(forTextStyle: .footnote)
        output.adjustsFontForContentSizeCategory = true
        output.isEditable = false
        output.backgroundColor = .secondarySystemGroupedBackground
        output.layer.cornerRadius = 16
        output.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        output.accessibilityIdentifier = "buttonListenerEvents"
        output.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(output)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            clear.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            clear.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            output.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DashCastPageHeader.contentSpacing),
            output.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            output.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            output.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(eventsDidChange(_:)),
            name: CarPlayButtonListener.eventsChanged, object: DashCastAutomationAccess.buttonListener)
        updateEvents()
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
