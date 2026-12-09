import UIKit

/// 在副屏列表没有项目时显示下一步操作。
final class SecondaryScreenEmptyView: UIView {
    init(title: String, message: String, symbol: String) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false

        let image = UIImageView(image: UIImage(systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)))
        image.tintColor = .tertiaryLabel
        image.contentMode = .scaleAspectFit
        image.isAccessibilityElement = false

        let heading = UILabel()
        heading.text = title
        heading.textAlignment = .center
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
        heading.accessibilityTraits.insert(.header)

        let detail = UILabel()
        detail.text = message
        detail.textAlignment = .center
        detail.textColor = .secondaryLabel
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.adjustsFontForContentSizeCategory = true
        detail.numberOfLines = 0
        detail.isHidden = message.isEmpty

        let content = UIStackView(arrangedSubviews: [image, heading, detail])
        content.axis = .vertical
        content.spacing = 8
        content.setCustomSpacing(12, after: image)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            image.heightAnchor.constraint(equalToConstant: 44),
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 28),
            content.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -28),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: 420)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
