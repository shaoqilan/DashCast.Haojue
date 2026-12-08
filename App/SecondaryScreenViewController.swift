import UIKit
import UniformTypeIdentifiers

/// 副屏入口负责主题安装、示例预览和仪表投屏操作。
final class SecondaryScreenViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate {
    private enum Page: Int {
        case themes, arrangement, sources
    }

    private struct Row {
        let theme: InstrumentThemeStore.Theme
        let thumbnail: UIImage?
    }

    private struct OutputState: Equatable {
        let activeID: String?
        let pendingID: String?
        let connected: Bool
    }

    private let projection: RouteGuidanceProjection
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let addButton = UIButton(type: .system)
    private let segments = UISegmentedControl(items: ["副屏主题", "切换编排", "主题源"])
    private var rows: [Row] = []
    private var outputState: OutputState?
    private var downloadTask: Task<Void, Never>?
    private var pendingAlert: UIAlertController?

    private var page: Page { Page(rawValue: segments.selectedSegmentIndex) ?? .themes }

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
        segments.selectedSegmentIndex = Page.themes.rawValue
        segments.addTarget(self, action: #selector(pageChanged), for: .valueChanged)
        segments.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(segments)

        table.backgroundColor = .clear
        table.contentInsetAdjustmentBehavior = .never
        table.sectionHeaderTopPadding = 0
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 72
        table.dataSource = self
        table.delegate = self
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            segments.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DashCastPageHeader.contentSpacing),
            segments.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            segments.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            table.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 10),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        rows = InstrumentThemeStore.load().map { makeRow($0) }
        projection.onChange = { [weak self] in self?.refreshOutput() }
        projection.onFailure = { [weak self] message in self?.showFailure("投屏失败", message: message) }
        refreshOutput()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentPendingAlert()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return page == .sources ? 2 : rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if page == .sources { return sourceCell(row: indexPath.row) }
        let row = rows[indexPath.row]
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = row.theme.name
        content.secondaryText = row.theme.version.map { "版本 \($0)" } ?? "已安装"
        content.image = row.thumbnail
        content.imageProperties.maximumSize = CGSize(width: 82, height: 44)
        content.imageProperties.cornerRadius = 8
        cell.contentConfiguration = content
        if page == .arrangement {
            cell.selectionStyle = .none
            cell.showsReorderControl = true
            return cell
        }
        cell.accessibilityHint = "查看示例预览"
        let button = UIButton(type: .system)
        let active = projection.instrumentConnected && projection.activeThemeID == row.theme.id
        let preparing = projection.instrumentConnected && projection.pendingThemeID == row.theme.id
        let enabled = projection.instrumentConnected && projection.pendingThemeID == nil
        var style = DashCastPageHeader.glassButtonConfiguration(prominent: false)
        style.title = active ? "停止" : preparing ? "准备中" : "投屏"
        style.buttonSize = .small
        style.baseForegroundColor = enabled ? .label : .tertiaryLabel
        style.image = UIImage(systemName: active ? "stop" : "play")
        style.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        style.imagePadding = 5
        style.showsActivityIndicator = preparing
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = UIFontMetrics(forTextStyle: .subheadline)
                .scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
            return result
        }
        style.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        style.background.backgroundInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        button.configuration = style
        button.sizeToFit()
        button.frame.size = CGSize(width: max(button.frame.width, 56), height: max(button.frame.height, 44))
        button.isEnabled = enabled
        button.accessibilityLabel = "\(style.title ?? "投屏") · \(row.theme.name)"
        button.addAction(UIAction { [weak self] _ in
            self?.projection.select(row.theme)
        }, for: .touchUpInside)
        cell.accessoryView = button
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch page {
        case .themes:
            let theme = rows[indexPath.row].theme
            present(UINavigationController(rootViewController: SecondaryScreenThemePreview(theme: theme)), animated: true)
        case .arrangement: break
        case .sources:
            if indexPath.row == 0 { askForURL() }
            else { chooseFile() }
        }
    }

    func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        return page == .arrangement
    }

    func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard page == .arrangement else { return }
        let row = rows.remove(at: sourceIndexPath.row)
        rows.insert(row, at: destinationIndexPath.row)
        saveOrder()
    }

    func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        return .none
    }

    func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        return false
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard page == .themes, projection.pendingThemeID == nil, rows.indices.contains(indexPath.row) else { return nil }
        let id = rows[indexPath.row].theme.id
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmRemoval(id: id)
            }])
        }
    }

    @objc private func pageChanged() {
        table.setEditing(false, animated: false)
        table.reloadData()
        if page == .arrangement { table.setEditing(true, animated: false) }
    }

    private func sourceCell(row: Int) -> UITableViewCell {
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = row == 0 ? "从 URL 下载" : "导入文件"
        content.image = UIImage(systemName: row == 0 ? "link" : "square.and.arrow.down")
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    private func confirmRemoval(id: String) {
        guard projection.pendingThemeID == nil, let theme = rows.first(where: { $0.theme.id == id })?.theme else { return }
        let message = projection.activeThemeID == id ? "删除「\(theme.name)」会停止当前副屏投屏。" : "从副屏主题中删除「\(theme.name)」。"
        let alert = UIAlertController(title: "删除主题？", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in self?.remove(id: id) })
        present(alert, animated: true)
    }

    private func remove(id: String) {
        guard projection.pendingThemeID == nil, let index = rows.firstIndex(where: { $0.theme.id == id }) else { return }
        let theme = rows[index].theme
        do {
            try InstrumentThemeStore.remove(theme)
            rows.remove(at: index)
            saveOrder()
            if projection.activeThemeID == id { projection.stop() }
            table.reloadData()
        } catch {
            showFailure("主题删除失败", message: error.localizedDescription)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try install(InstrumentThemeStore.read(url)) }
        catch { showFailure("主题安装失败", message: error.localizedDescription) }
    }

    private func chooseFile() {
        guard downloadTask == nil else { return }
        let theme = UTType(exportedAs: "com.darklyloner.dashcast.instrument-theme", conformingTo: .zip)
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [theme, .zip], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func askForURL() {
        guard downloadTask == nil else { return }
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
            showFailure("主题下载失败", message: "请输入有效的 HTTPS 主题包链接")
            return
        }
        addButton.isEnabled = false
        addButton.configuration?.showsActivityIndicator = true
        downloadTask = Task { [weak self] in
            do {
                let data = try await InstrumentThemeStore.download(url)
                try self?.install(data)
            } catch {
                self?.showFailure("主题安装失败", message: error.localizedDescription)
            }
            self?.downloadTask = nil
            self?.addButton.configuration?.showsActivityIndicator = false
            self?.addButton.isEnabled = true
        }
    }

    private func install(_ data: Data) throws {
        let theme = try InstrumentThemeStore.install(data)
        let row = makeRow(theme)
        if let index = rows.firstIndex(where: { $0.theme.id == theme.id }) { rows[index] = row }
        else { rows.append(row) }
        saveOrder()
        segments.selectedSegmentIndex = Page.themes.rawValue
        pageChanged()
    }

    private func showFailure(_ title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        pendingAlert = alert
        DispatchQueue.main.async { [weak self] in self?.presentPendingAlert() }
    }

    private func presentPendingAlert() {
        guard let alert = pendingAlert, viewIfLoaded?.window != nil else { return }
        if let presented = presentedViewController {
            if presented.isBeingDismissed {
                presented.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.presentPendingAlert()
                }
            } else if let picker = presented as? UIDocumentPickerViewController {
                picker.dismiss(animated: true) { [weak self] in self?.presentPendingAlert() }
            } else if !(presented is UIAlertController), presented.viewIfLoaded?.window != nil {
                pendingAlert = nil
                presented.present(alert, animated: true)
            }
            return
        }
        pendingAlert = nil
        present(alert, animated: true)
    }

    private func saveOrder() {
        InstrumentThemeStore.saveOrder(rows.map { $0.theme.id })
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
            if page == .themes { table.reloadData() }
        }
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
