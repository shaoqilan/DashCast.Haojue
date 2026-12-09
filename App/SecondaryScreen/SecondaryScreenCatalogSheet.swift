import UIKit

/// 从底部编辑一个主题商店地址。保存空地址时清除现有来源。
final class SecondaryScreenCatalogSheet: UIViewController, UITextFieldDelegate {
    private let originalAddress: URL?
    private let onSave: (URL?) -> Void
    private let addressField = UITextField()
    private let saveButton = UIButton(type: .system)
    private let validation = UILabel()

    init(address: URL?, onSave: @escaping (URL?) -> Void) {
        originalAddress = address
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        let cancel = UIButton(type: .system)
        configure(cancel, title: "取消")
        cancel.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        configure(saveButton, title: "保存")
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        let title = label("主题源设置", style: .headline, color: .label)
        title.textAlignment = .center
        title.accessibilityTraits.insert(.header)
        let header = UIStackView(arrangedSubviews: [cancel, title, saveButton])
        header.alignment = .center
        header.spacing = 8

        addressField.font = .preferredFont(forTextStyle: .body)
        addressField.adjustsFontForContentSizeCategory = true
        addressField.placeholder = "https://example.com/themes/index.json"
        addressField.text = originalAddress?.absoluteString
        addressField.keyboardType = .URL
        addressField.returnKeyType = .done
        addressField.autocapitalizationType = .none
        addressField.autocorrectionType = .no
        addressField.spellCheckingType = .no
        addressField.smartDashesType = .no
        addressField.smartQuotesType = .no
        addressField.clearButtonMode = .whileEditing
        addressField.accessibilityLabel = "主题商店地址"
        addressField.delegate = self
        addressField.addTarget(self, action: #selector(addressChanged), for: .editingChanged)

        let caption = label("主题商店地址", style: .subheadline, color: .secondaryLabel)
        let help = label("填入主题商店的 HTTPS 地址。清空地址并保存即可移除主题源。",
                         style: .footnote, color: .secondaryLabel)
        validation.font = .preferredFont(forTextStyle: .footnote)
        validation.adjustsFontForContentSizeCategory = true
        validation.textColor = .systemRed
        validation.numberOfLines = 0
        validation.isHidden = true

        let card = UIStackView(arrangedSubviews: [addressField, help, validation])
        card.axis = .vertical
        card.spacing = 10
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 14, trailing: 14)
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        let content = UIStackView(arrangedSubviews: [header, caption, card])
        content.axis = .vertical
        content.spacing = 14
        content.setCustomSpacing(8, after: caption)
        content.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            content.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
            cancel.widthAnchor.constraint(equalTo: saveButton.widthAnchor),
            cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            addressField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        addressChanged()
    }

    private var addressText: String {
        return addressField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func configure(_ button: UIButton, title: String) {
        var configuration = DashCastPageHeader.glassButtonConfiguration(prominent: false)
        configuration.title = title
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        button.configuration = configuration
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }

    @objc private func addressChanged() {
        validation.isHidden = true
        saveButton.isEnabled = !addressText.isEmpty || originalAddress != nil
    }

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func saveTapped() {
        guard saveButton.isEnabled else { return }
        let address: URL?
        if addressText.isEmpty {
            address = nil
        } else {
            guard let url = URL(string: addressText), InstrumentThemeCatalog.validHTTPS(url) else {
                validation.text = "请输入有效的 HTTPS 地址。"
                validation.isHidden = false
                UIAccessibility.post(notification: .announcement, argument: validation.text)
                return
            }
            address = url
        }
        let callback = onSave
        dismiss(animated: true) { callback(address) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        saveTapped()
        return false
    }
}
