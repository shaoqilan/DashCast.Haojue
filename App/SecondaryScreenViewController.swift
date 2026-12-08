import UIKit
import UniformTypeIdentifiers

/// 副屏入口负责主题安装、示例预览和仪表投屏操作。
final class SecondaryScreenViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate {
    private struct Row {
        let theme: InstrumentThemeStore.Theme
        let thumbnail: UIImage
    }

    private struct OutputState: Equatable {
        let activeID: String?
        let pendingID: String?
        let connected: Bool
    }

    private let projection: RouteGuidanceProjection
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let addButton = UIButton(type: .system)
    private let status = UILabel()
    private var rows: [Row] = []
    private var outputState: OutputState?
    private var installMessage: String?
    private var downloadTask: Task<Void, Never>?

    init(projection: RouteGuidanceProjection) {
        self.projection = projection
        super.init(nibName: nil, bundle: nil)
        title = "副屏"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        DashCastPageHeader.configureActionButton(addButton, icon: .add, prominent: false)
        addButton.accessibilityLabel = "安装主题"
        addButton.menu = UIMenu(children: [
            UIAction(title: "从 URL 下载", image: UIImage(systemName: "link")) { [weak self] _ in self?.askForURL() },
            UIAction(title: "导入文件", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in self?.chooseFile() },
        ])
        addButton.showsMenuAsPrimaryAction = true
        let header = DashCastPageHeader(title: "副屏", trailingView: addButton)
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.numberOfLines = 0
        status.setContentCompressionResistancePriority(UILayoutPriority(998), for: .vertical)
        table.backgroundColor = .clear
        table.contentInsetAdjustmentBehavior = .never
        table.sectionHeaderTopPadding = 0
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 72
        table.dataSource = self
        table.delegate = self
        let statusContainer = UIView()
        status.translatesAutoresizingMaskIntoConstraints = false
        statusContainer.addSubview(status)
        let statusBottom = status.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: -8)
        statusBottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: 20),
            status.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor, constant: -20),
            status.topAnchor.constraint(equalTo: statusContainer.topAnchor),
            statusBottom
        ])
        let body = UIStackView(arrangedSubviews: [statusContainer, table])
        body.axis = .vertical
        body.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(body)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            body.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DashCastPageHeader.contentSpacing),
            body.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        rows = InstrumentThemeStore.load().map { makeRow($0) }
        projection.onChange = { [weak self] in self?.refreshOutput() }
        refreshOutput()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = rows[indexPath.row]
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = row.theme.name
        content.secondaryText = row.theme.version.map { "版本 \($0)" } ?? (row.theme.renderer == nil ? "内置主题" : "已安装")
        content.image = row.thumbnail
        content.imageProperties.maximumSize = CGSize(width: 82, height: 44)
        content.imageProperties.cornerRadius = 8
        cell.contentConfiguration = content
        cell.accessibilityHint = "查看示例预览"
        let button = UIButton(type: .system)
        let active = projection.activeThemeID == row.theme.id
        let preparing = projection.pendingThemeID == row.theme.id
        var style = active ? UIButton.Configuration.borderedTinted() : .gray()
        style.title = active ? "停止" : preparing ? "准备中" : "投屏"
        style.cornerStyle = .capsule
        button.configuration = style
        button.sizeToFit()
        button.frame.size.height = max(button.frame.height, 44)
        button.isEnabled = projection.pendingThemeID == nil && (active || projection.instrumentConnected)
        button.accessibilityLabel = "\(style.title ?? "投屏") · \(row.theme.name)"
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.installMessage = nil
            self.projection.select(row.theme)
            self.refreshOutput()
        }, for: .touchUpInside)
        cell.accessoryView = button
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let theme = rows[indexPath.row].theme
        present(UINavigationController(rootViewController: SecondaryScreenThemePreview(theme: theme)), animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try install(InstrumentThemeStore.read(url)) }
        catch { showInstallFailure(error) }
    }

    private func chooseFile() {
        let theme = UTType(exportedAs: "com.darklyloner.dashcast.instrument-theme", conformingTo: .zip)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [theme, .zip], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func askForURL() {
        let alert = UIAlertController(title: "从 URL 下载", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "https://example.com/theme.dctheme"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.accessibilityLabel = "主题包链接"
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "下载并安装", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.download(text)
        })
        present(alert, animated: true)
    }

    private func download(_ text: String) {
        guard downloadTask == nil else { return }
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else {
            installMessage = "请输入有效的 HTTPS 主题包链接"
            refreshOutput()
            return
        }
        installMessage = "正在下载主题"
        addButton.isEnabled = false
        refreshOutput()
        downloadTask = Task { [weak self] in
            do {
                let data = try await InstrumentThemeStore.download(url)
                try self?.install(data)
            } catch {
                self?.showInstallFailure(error)
            }
            self?.downloadTask = nil
            self?.addButton.isEnabled = true
        }
    }

    private func install(_ data: Data) throws {
        let theme = try InstrumentThemeStore.install(data)
        let row = makeRow(theme)
        if let index = rows.firstIndex(where: { $0.theme.id == theme.id }) { rows[index] = row }
        else { rows.append(row) }
        table.reloadData()
        installMessage = "已安装「\(theme.name)」"
        refreshOutput()
    }

    private func showInstallFailure(_ error: Error) {
        installMessage = "主题安装失败 · \(error.localizedDescription)"
        refreshOutput()
    }

    private func makeRow(_ theme: InstrumentThemeStore.Theme) -> Row {
        let size = InstrumentVideoProfile.Size(width: 328, height: 158) ?? .haojueInstrument
        return Row(theme: theme, thumbnail: theme.image(for: .sample, size: size))
    }

    private func refreshOutput() {
        let output = OutputState(activeID: projection.activeThemeID, pendingID: projection.pendingThemeID,
                                 connected: projection.instrumentConnected)
        if output != outputState {
            outputState = output
            table.reloadData()
        }
        let message = installMessage ?? projection.status
        if status.text != message { status.text = message }
        status.superview?.isHidden = message == nil
    }
}

/// 使用示例数据绘出整张主题，预览无需连接 CarPlay 或仪表。
private final class SecondaryScreenThemePreview: UIViewController {
    private let theme: InstrumentThemeStore.Theme

    init(theme: InstrumentThemeStore.Theme) {
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
        title = theme.name
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        view.backgroundColor = .systemGroupedBackground
        let image = UIImageView(image: theme.image(for: .sample, size: .haojueInstrument))
        image.contentMode = .scaleAspectFit
        image.clipsToBounds = true
        image.layer.cornerRadius = 16
        image.isAccessibilityElement = true
        image.accessibilityLabel = "\(theme.name)示例画面"
        let label = UILabel()
        label.text = "示例预览"
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        let content = UIStackView(arrangedSubviews: [label, image])
        content.axis = .vertical
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            content.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            image.heightAnchor.constraint(equalTo: image.widthAnchor, multiplier: 0.48)
        ])
    }

    @objc private func close() {
        dismiss(animated: true)
    }
}
