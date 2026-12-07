import UIKit

/// 实验页导航区块，显示协商状态、实时字段和最近的报文。
final class RouteGuidanceExperimentView: UIStackView {
    private let manager: RouteGuidanceManager
    private let toggle = UISwitch()
    private let status = UILabel()
    private let details = UILabel()
    private let raw = UITextView()

    init(manager: RouteGuidanceManager) {
        self.manager = manager
        super.init(frame: .zero)
        axis = .vertical
        spacing = 8

        let title = UILabel()
        title.text = "导航信息"
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits.insert(.header)
        toggle.accessibilityLabel = "接收 CarPlay 导航信息"
        toggle.addTarget(self, action: #selector(toggleChanged), for: .valueChanged)
        let header = UIStackView(arrangedSubviews: [title, toggle])
        header.alignment = .center

        for label in [status, details] {
            label.font = .preferredFont(forTextStyle: .footnote)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        status.textColor = .secondaryLabel
        raw.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .regular))
        raw.adjustsFontForContentSizeCategory = true
        raw.isEditable = false
        raw.backgroundColor = .secondarySystemGroupedBackground
        raw.layer.cornerRadius = 16
        raw.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        raw.accessibilityLabel = "最近收到的导航报文"
        let rawHeight = raw.heightAnchor.constraint(equalToConstant: 100)
        rawHeight.priority = UILayoutPriority(999)
        rawHeight.isActive = true

        [header, status, details, raw].forEach { addArrangedSubview($0) }
        manager.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggleChanged() {
        manager.setEnabled(toggle.isOn)
    }

    private func refresh() {
        toggle.isOn = manager.enabled
        toggle.isEnabled = !manager.sessionOpen
        let lastUpdate = manager.lastUpdate.map { " · 最近更新 \($0.formatted(date: .omitted, time: .standard))" } ?? ""
        let count = manager.receivedCount > 0 ? "\n已收 \(manager.receivedCount) 条\(lastUpdate)" : ""
        let hint = manager.sessionOpen ? "\n断开 CarPlay 后可更改开关。" : ""
        status.text = manager.status + count + hint

        let value = manager.snapshot
        let maneuver = value.nextManeuver
        let maneuverType = maneuver?.type
        let fields: [(String, String?)] = [
            ("导航应用", value.source),
            ("路线状态", value.state.map { $0 == 0 ? "未导航" : String($0) }),
            ("当前道路", value.currentRoad), ("目的地", value.destination),
            ("下一步", maneuver?.instruction), ("转向类型", maneuverType.map { String($0) }),
            ("下一道路", maneuver?.nextRoad),
            ("距下一步", value.nextDistance.map { "\($0) 米" }),
            ("剩余距离", value.remainingDistance.map { "\($0) 米" }),
            ("剩余时间", value.remainingTime.map { "\($0) 秒" })
        ]
        details.text = fields.compactMap { label, text in
            guard let text, !text.isEmpty else { return nil }
            return "\(label)  \(text)"
        }.joined(separator: "\n")
        details.isHidden = details.text?.isEmpty != false
        raw.isHidden = manager.rawFrames.isEmpty
        let frames = manager.rawFrames.joined(separator: "\n\n")
        if raw.text != frames {
            let offset = raw.contentOffset
            raw.text = frames
            raw.setContentOffset(offset, animated: false)
        }
    }
}
