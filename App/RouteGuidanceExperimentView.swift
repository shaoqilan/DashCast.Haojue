import UIKit

/// 实验页导航区块，显示协商状态、实时字段和最近的报文。
final class RouteGuidanceExperimentView: UIStackView {
    private let manager: RouteGuidanceManager
    private let projection: RouteGuidanceProjection
    private let toggle = UISwitch()
    private let status = UILabel()
    private let details = UILabel()
    private let parsed = UITextView()
    private let raw = UITextView()
    private let parsedTitle = UILabel()
    private let rawTitle = UILabel()
    private let preview = UIImageView()
    private let projectionButton = UIButton(type: .system)
    private let projectionStatus = UILabel()
    private let themeLabel = UILabel()
    private let themeSelection = UIButton(type: .system)
    private let sampleToggle = UISwitch()
    private var previewVisible = false
    var onImportTheme: (() -> Void)?

    init(manager: RouteGuidanceManager, projection: RouteGuidanceProjection) {
        self.manager = manager
        self.projection = projection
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
            label.setContentCompressionResistancePriority(UILayoutPriority(998), for: .vertical)
        }
        status.textColor = .secondaryLabel
        parsedTitle.text = "最近报文解析"
        rawTitle.text = "原始报文"
        for heading in [parsedTitle, rawTitle] {
            heading.font = .preferredFont(forTextStyle: .subheadline)
            heading.adjustsFontForContentSizeCategory = true
            heading.accessibilityTraits.insert(.header)
            heading.setContentCompressionResistancePriority(UILayoutPriority(998), for: .vertical)
        }
        configureLog(parsed, height: 176, label: "最近路线、转向和车道报文的解析结果")
        configureLog(raw, height: 100, label: "最近收到的原始导航报文")

        [header, status, makePreviewPanel(), details, parsedTitle, parsed, rawTitle, raw].forEach { addArrangedSubview($0) }
        projection.onChange = { [weak self] in self?.refreshProjection() }
        manager.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setPreviewVisible(_ visible: Bool) {
        previewVisible = visible
        if visible { refresh() }
    }

    @objc private func toggleChanged() {
        manager.setEnabled(toggle.isOn)
    }

    @objc private func toggleProjection() {
        projection.toggle()
    }

    @objc private func importTheme() {
        onImportTheme?()
    }

    @objc private func toggleThemeSelection() {
        projection.toggleThemeSelection()
    }

    @objc private func toggleSample() {
        projection.setSamplePreview(sampleToggle.isOn)
    }

    private func makePreviewPanel() -> UIStackView {
        let heading = UILabel()
        heading.text = "自定义导航画面"
        heading.font = .preferredFont(forTextStyle: .subheadline)
        heading.adjustsFontForContentSizeCategory = true
        heading.accessibilityTraits.insert(.header)
        heading.setContentCompressionResistancePriority(UILayoutPriority(998), for: .vertical)
        preview.contentMode = .scaleAspectFit
        preview.backgroundColor = .black
        preview.clipsToBounds = true
        preview.layer.cornerRadius = 16
        preview.isAccessibilityElement = true
        preview.accessibilityLabel = "仪表导航画面预览"
        let aspect = preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 0.48)
        aspect.priority = UILayoutPriority(999)
        aspect.isActive = true
        projectionButton.addTarget(self, action: #selector(toggleProjection), for: .touchUpInside)
        projectionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        projectionStatus.font = .preferredFont(forTextStyle: .footnote)
        projectionStatus.adjustsFontForContentSizeCategory = true
        projectionStatus.numberOfLines = 0
        projectionStatus.textColor = .secondaryLabel
        projectionStatus.setContentCompressionResistancePriority(UILayoutPriority(998), for: .vertical)
        let stack = UIStackView(arrangedSubviews: [heading, makeThemeControls(), preview, projectionButton, projectionStatus])
        stack.axis = .vertical
        stack.spacing = 8
        return stack
    }

    private func makeThemeControls() -> UIStackView {
        themeLabel.font = .preferredFont(forTextStyle: .footnote)
        themeLabel.adjustsFontForContentSizeCategory = true
        themeLabel.numberOfLines = 0
        themeLabel.setContentCompressionResistancePriority(UILayoutPriority(998), for: .vertical)
        let importButton = UIButton(type: .system)
        importButton.setTitle("导入主题", for: .normal)
        importButton.addTarget(self, action: #selector(importTheme), for: .touchUpInside)
        themeSelection.addTarget(self, action: #selector(toggleThemeSelection), for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [importButton, themeSelection])
        buttons.distribution = .fillEqually
        buttons.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let sampleLabel = UILabel()
        sampleLabel.text = "用示例数据预览"
        sampleLabel.font = .preferredFont(forTextStyle: .footnote)
        sampleLabel.adjustsFontForContentSizeCategory = true
        sampleLabel.numberOfLines = 0
        sampleToggle.accessibilityLabel = sampleLabel.text
        sampleToggle.addTarget(self, action: #selector(toggleSample), for: .valueChanged)
        let sampleRow = UIStackView(arrangedSubviews: [sampleLabel, sampleToggle])
        sampleRow.alignment = .center
        sampleRow.spacing = 8
        let controls = UIStackView(arrangedSubviews: [themeLabel, buttons, sampleRow])
        controls.axis = .vertical
        controls.spacing = 6
        return controls
    }

    private func refreshProjection() {
        if preview.image !== projection.previewImage { preview.image = projection.previewImage }
        themeLabel.text = "当前主题 · \(projection.currentThemeName)"
        themeSelection.setTitle(projection.themeSelectionTitle, for: .normal)
        themeSelection.isHidden = projection.themeSelectionTitle == nil
        sampleToggle.isOn = projection.samplePreviewEnabled
        sampleToggle.isEnabled = !projection.isSelected
        var button = projection.isSelected ? UIButton.Configuration.bordered() : .borderedProminent()
        button.title = projection.isSelected ? "停止导航投送" : "投送导航画面"
        projectionButton.configuration = button
        projectionButton.isEnabled = projection.canToggle && (manager.enabled || projection.isSelected)
        projectionStatus.text = manager.enabled || projection.isSelected ? projection.status : nil
        projectionStatus.isHidden = projectionStatus.text?.isEmpty != false
    }

    private func configureLog(_ view: UITextView, height: CGFloat, label: String) {
        view.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.isEditable = false
        view.backgroundColor = .secondarySystemGroupedBackground
        view.layer.cornerRadius = 16
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.accessibilityLabel = label
        let preferredHeight = view.heightAnchor.constraint(equalToConstant: height)
        preferredHeight.priority = UILayoutPriority(999)
        preferredHeight.isActive = true
    }

    private func refresh() {
        toggle.isOn = manager.enabled
        toggle.isEnabled = !manager.sessionOpen
        let lastUpdate = manager.lastUpdate.map { " · 最近更新 \($0.formatted(date: .omitted, time: .standard))" } ?? ""
        let count = manager.receivedCount > 0 ? "\n收到 \(manager.receivedCount) 条，解析 \(manager.decodedCount) 条\(lastUpdate)" : ""
        let attempts = manager.subscriptionAttempts > 0 ? "\n订阅请求 0x5200 尝试 \(manager.subscriptionAttempts) 次" : ""
        let hint = manager.sessionOpen ? "\n断开 CarPlay 后可更改开关。" : ""
        status.text = manager.status + attempts + count + hint

        let value = manager.snapshot
        if previewVisible || projection.isSelected {
            projection.update(.init(snapshot: value, sessionOpen: manager.sessionOpen, enabled: manager.enabled))
        }
        refreshProjection()
        let maneuver = value.nextManeuver
        let maneuverType = maneuver?.type
        let fields: [(String, String?)] = [
            ("导航应用", value.source),
            ("应用支持导航引导", value.sourceSupportsGuidance.map { $0 ? "是" : "否" }),
            ("路线状态", value.state.map { Self.routeState($0) }),
            ("当前道路", value.currentRoad), ("目的地", value.destination),
            ("下一步索引", value.nextIndex.map { String($0) }),
            ("下一步", maneuver?.instruction), ("转向类型", maneuverType.map { Self.turnType($0) }),
            ("下一道路", maneuver?.nextRoad),
            ("距下一步", value.nextDistance.map { "\($0) 米" }),
            ("剩余距离", value.remainingDistance.map { "\($0) 米" }),
            ("剩余时间", value.remainingTime.map { "\($0) 秒" }),
            ("预计到达", value.arrivalTime.flatMap { Self.arrivalText($0) }),
            ("车道引导", value.lanesShowing.map { $0 ? "正在显示" : "未显示" }),
            ("路线车道引导总数", value.laneCount.map { String($0) }),
            ("当前车道引导索引", value.lanesShowing == true ? value.laneIndex.map { String($0) } : nil),
            ("当前车道", Self.laneText(value))
        ]
        details.text = fields.compactMap { label, text in
            guard let text, !text.isEmpty else { return nil }
            return "\(label)  \(text)"
        }.joined(separator: "\n")
        details.isHidden = details.text?.isEmpty != false
        let reports = RouteGuidanceMessages.updateIDs.compactMap { manager.frameReports[$0] }
        let reportText = reports.map { Self.reportText($0) }.joined(separator: "\n\n")
        updateLog(parsed, title: parsedTitle, text: reportText)
        updateLog(raw, title: rawTitle, text: manager.rawFrames.joined(separator: "\n\n"))
    }

    private func updateLog(_ view: UITextView, title: UILabel, text: String) {
        view.isHidden = text.isEmpty
        title.isHidden = text.isEmpty
        guard view.text != text else { return }
        let offset = view.contentOffset
        view.text = text
        view.setContentOffset(offset, animated: false)
    }

    private static func reportText(_ report: RouteGuidanceManager.FrameReport) -> String {
        let name: String
        switch report.id {
        case RouteGuidanceMessages.routeID: name = "路线更新"
        case RouteGuidanceMessages.maneuverID: name = "转向更新"
        default: name = "车道更新"
        }
        let heading = "#\(report.sequence) " + String(format: "0x%04X", report.id) + " \(name)"
        if let error = report.error { return heading + "\n" + error }
        let fields = report.fields.map { "\(String(format: "0x%04X", $0.id)) \($0.name)  \($0.value)" }
        return ([heading] + fields).joined(separator: "\n")
    }

    private static func laneText(_ state: RouteGuidanceState) -> String? {
        guard state.state != 0, state.lanesShowing == true else { return nil }
        guard let guidance = state.activeLaneGuidance else { return "等待 0x5204 车道详情" }
        var lines: [String] = guidance.lanes?.map { lane in
            var parts = ["车道 \(lane.index)"]
            if let status = lane.status { parts.append(laneStatus(status)) }
            if !lane.angles.isEmpty { parts.append(lane.angles.map { "\($0)°" }.joined(separator: " / ")) }
            if let highlighted = lane.highlightedAngle { parts.append("高亮 \(highlighted)°") }
            return parts.joined(separator: " · ")
        } ?? []
        if let description = guidance.description, !description.isEmpty { lines.insert(description, at: 0) }
        return lines.isEmpty ? "等待车道方向与推荐状态" : "\n" + lines.joined(separator: "\n")
    }

    private static func laneStatus(_ status: UInt8) -> String {
        switch status {
        case 0: return "不推荐"
        case 1: return "可用"
        case 2: return "首选"
        default: return "状态码 \(status)"
        }
    }

    private static func routeState(_ state: UInt8) -> String {
        switch state {
        case 0: return "未导航 (0)"
        case 1: return "导航中 (1)"
        case 2: return "已到达 (2)"
        case 3: return "路线加载中 (3)"
        case 4: return "定位中 (4)"
        case 5: return "重新规划 (5)"
        case 6: return "前往路线 (6)"
        default: return "状态码 \(state)"
        }
    }

    private static func arrivalText(_ timestamp: UInt64) -> String? {
        guard (1..<253_402_300_800).contains(timestamp) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(date: .abbreviated, time: .shortened)
    }

    private static func turnType(_ type: UInt8) -> String {
        switch type {
        case 0: return "无转向 (0)"
        case 1: return "左转 (1)"
        case 2: return "右转 (2)"
        case 3: return "直行 (3)"
        case 4: return "掉头 (4)"
        case 6: return "进入环岛 (6)"
        case 7: return "驶出环岛 (7)"
        case 28...46: return "环岛第 \(type - 27) 出口 (\(type))"
        default: return "类型码 \(type)"
        }
    }
}
