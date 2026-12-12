import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// 副屏入口负责主题安装、示例预览和仪表投屏操作。
final class SecondaryScreenViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate,
                                           UIContextMenuInteractionDelegate, PHPickerViewControllerDelegate {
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
        let carPlayExpandReconnectThemeID: String?
    }

    private let projection: RouteGuidanceProjection
    private let table = SecondaryScreenTableView(frame: .zero, style: .insetGrouped)
    private let catalogRefresh = UIRefreshControl()
    private let catalogRefreshIndicator = UIActivityIndicatorView(style: .medium)
    private let addButton = UIButton(type: .system)
    private let segments = UISegmentedControl(items: ["副屏主题", "切换编排", "主题源"])
    private var rows: [Row] = []
    private var catalog: InstrumentThemeCatalog.Listing?
    private var catalogError: String?
    private var catalogTask: Task<Void, Never>?
    private var catalogRequest = UUID()
    private var outputState: OutputState?
    private var downloadTask: Task<Void, Never>?
    private weak var backgroundPicker: UIDocumentPickerViewController?
    private var backgroundThemeID: String?
    private var photoBackgroundTypes: [UTType] = []
    private var pendingAlert: UIAlertController?

    private var page: Page { Page(rawValue: segments.selectedSegmentIndex) ?? .themes }
    private var arrangement: SecondaryScreenArrangement { projection.arrangement }
    private var arrangedRows: [Row] {
        return arrangement.themes.compactMap { id in rows.first { $0.theme.id == id } }
    }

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
        addButton.addTarget(self, action: #selector(addTapped), for: .touchUpInside)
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
        table.sectionHeaderHeight = .leastNormalMagnitude
        table.estimatedSectionHeaderHeight = 0
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 72
        table.dataSource = self
        table.delegate = self
        catalogRefresh.addTarget(self, action: #selector(refreshCatalogFromGesture), for: .valueChanged)
        updateAddButton()
        let tableViewport = UIView()
        tableViewport.clipsToBounds = true
        tableViewport.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableViewport)
        table.translatesAutoresizingMaskIntoConstraints = false
        tableViewport.addSubview(table)
        // 有列表项时表格会上移，独立指示器固定在视口内，避免随表格被裁切。
        catalogRefreshIndicator.translatesAutoresizingMaskIntoConstraints = false
        catalogRefreshIndicator.hidesWhenStopped = true
        catalogRefreshIndicator.isUserInteractionEnabled = false
        tableViewport.addSubview(catalogRefreshIndicator)
        let tableTop = table.topAnchor.constraint(equalTo: tableViewport.topAnchor)
        table.onFirstRowTopMeasured = { [weak tableTop] top in
            tableTop?.constant = -top
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            segments.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DashCastPageHeader.contentSpacing),
            segments.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            segments.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            tableViewport.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 8),
            tableViewport.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableViewport.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableViewport.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            tableTop,
            table.leadingAnchor.constraint(equalTo: tableViewport.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: tableViewport.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: tableViewport.bottomAnchor),
            catalogRefreshIndicator.centerXAnchor.constraint(equalTo: tableViewport.centerXAnchor),
            catalogRefreshIndicator.topAnchor.constraint(equalTo: tableViewport.topAnchor, constant: 14)
        ])
        addButton.isEnabled = false
        downloadTask = Task { [weak self] in
            let themes = await Task.detached(priority: .userInitiated) { InstrumentThemeStore.load() }.value
            guard let self else { return }
            self.rows = themes.map { Row(theme: $0, thumbnail: $0.thumbnail) }
            let installed = Set(themes.map(\.id))
            self.projection.updateArrangement { arrangement in
                for id in arrangement.themes where !installed.contains(id) { arrangement.remove(id) }
            }
            self.downloadTask = nil
            self.addButton.isEnabled = true
            self.pageChanged()
        }
        projection.onChange = { [weak self] in self?.refreshOutput() }
        projection.onFailure = { [weak self] message in self?.showFailure("投屏失败", message: message) }
        updateEmptyState()
        refreshOutput()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
        if page == .arrangement { reloadList() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentPendingAlert()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch page {
        case .themes: return rows.count
        case .arrangement: return arrangedRows.count
        case .sources: return catalog?.entries.count ?? 0
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if page == .sources { return sourceCell(row: indexPath.row) }
        let row = page == .arrangement ? arrangedRows[indexPath.row] : rows[indexPath.row]
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        content.text = row.theme.name
        let isDefault = page == .arrangement && arrangement.defaultTheme == row.theme.id
        content.secondaryText = "版本 \(row.theme.version)" + (isDefault ? " · 默认" : "")
        if projection.carPlayExpandReconnectThemeID == row.theme.id {
            content.secondaryText = "重新连接 CarPlay 以启用独立地图，可保持仪表 Wi‑Fi 连接。"
            content.secondaryTextProperties.numberOfLines = 0
        }
        content.image = row.thumbnail
        content.imageProperties.maximumSize = CGSize(width: 82, height: 44)
        content.imageProperties.cornerRadius = 8
        if page == .arrangement {
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            cell.showsReorderControl = true
            // 在编辑模式下直接绑定行内容，右侧系统排序手柄继续接收拖动。
            cell.contentView.addInteraction(UIContextMenuInteraction(delegate: self))
            let id = row.theme.id
            cell.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: isDefault ? "取消默认" : "设为默认") { [weak self] _ in
                    return self?.changeArrangement(id: id) { $0.toggleDefault(id) } ?? false
                },
                UIAccessibilityCustomAction(name: "从编排移除") { [weak self] _ in
                    return self?.changeArrangement(id: id) { $0.remove(id) } ?? false
                },
            ]
            return cell
        }
        cell.contentConfiguration = content
        cell.accessibilityHint = "查看示例预览"
        let button = UIButton(type: .system)
        let active = projection.instrumentConnected && projection.activeThemeID == row.theme.id
        let preparing = projection.instrumentConnected && projection.pendingThemeID == row.theme.id
        let enabled = projection.instrumentConnected && projection.pendingThemeID == nil && downloadTask == nil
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
            guard let self, self.downloadTask == nil else { return }
            if self.projection.activeThemeID != row.theme.id, !row.theme.actionsApproved,
               !row.theme.manifest.actionPermissionTitles.isEmpty {
                self.confirmThemeActions(row.theme) { [weak self] in self?.projection.select(row.theme) }
            } else {
                self.projection.select(row.theme)
            }
        }, for: .touchUpInside)
        cell.accessoryView = button
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard page == .themes, rows.indices.contains(indexPath.row) else { return }
        let theme = rows[indexPath.row].theme
        present(UINavigationController(rootViewController: SecondaryScreenThemePreview(theme: theme)), animated: true)
    }

    func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        return page == .arrangement
    }

    func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard page == .arrangement else { return }
        let visible = arrangedRows
        guard visible.indices.contains(sourceIndexPath.row), visible.indices.contains(destinationIndexPath.row) else { return }
        let source = visible[sourceIndexPath.row].theme.id
        let target = visible[destinationIndexPath.row].theme.id
        projection.updateArrangement { $0.move(source, toPositionOf: target) }
    }

    func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        return .none
    }

    func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        return false
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard page == .themes, downloadTask == nil, projection.pendingThemeID == nil,
              rows.indices.contains(indexPath.row) else { return nil }
        let theme = rows[indexPath.row].theme
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIAction] = []
            if theme.manifest.sources?.contains(.motion) == true, self?.projection.activeThemeID == theme.id {
                actions.append(UIAction(title: "校准压弯零点", image: UIImage(systemName: "level")) { [weak self] _ in
                    self?.confirmLeanCalibration(theme.id)
                })
            }
            if !theme.manifest.actionPermissionTitles.isEmpty {
                let approved = theme.actionsApproved
                actions.append(UIAction(title: approved ? "撤销操作授权" : "主题操作授权",
                                        image: UIImage(systemName: approved ? "lock" : "lock.open")) { [weak self] _ in
                    if approved { theme.setActionsApproved(false) }
                    else { self?.confirmThemeActions(theme) }
                })
            }
            let extensions = ["png", "jpeg", "heic", "webp", "mp4", "mov"].filter {
                theme.manifest.backgroundOverride?.allows($0) == true
            }
            if !extensions.isEmpty {
                actions.append(UIAction(title: "更换背景",
                                        image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
                    self?.chooseBackgroundSource(themeID: theme.id, extensions: extensions)
                })
            }
            if theme.backgroundSelection.hasSelection {
                actions.append(UIAction(title: "恢复背景",
                                        image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in
                    self?.performInstallation(failureTitle: "恢复背景失败") {
                        try theme.backgroundSelection.restoreBackground()
                        return theme
                    }
                })
            }
            if theme.canRollBack {
                actions.append(UIAction(title: "恢复上一版本", image: UIImage(systemName: "arrow.uturn.backward")) { [weak self] _ in
                    self?.performInstallation { try InstrumentThemeStore.rollBack(theme) }
                })
            }
            actions.append(UIAction(title: "删除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmRemoval(id: theme.id)
            })
            return UIMenu(children: actions)
        }
    }

    private func confirmThemeActions(_ theme: InstrumentThemeStore.Theme, completion: (() -> Void)? = nil) {
        let permissions = theme.manifest.actionPermissionTitles.joined(separator: "\n")
        let alert = UIAlertController(title: "允许「\(theme.name)」执行操作？", message: permissions, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: completion == nil ? "取消" : "仅投屏", style: .cancel) { _ in completion?() })
        alert.addAction(UIAlertAction(title: "允许", style: .default) { _ in
            theme.setActionsApproved(true)
            completion?()
        })
        present(alert, animated: true)
    }

    @objc private func pageChanged() {
        updateAddButton()
        table.setEditing(false, animated: false)
        if page == .sources {
            if table.refreshControl == nil { table.refreshControl = catalogRefresh }
        } else {
            catalogRefresh.endRefreshing()
            table.refreshControl = nil
        }
        table.alwaysBounceVertical = page == .sources
        updateCatalogLoading(reload: false)
        reloadList()
        if page == .arrangement { table.setEditing(true, animated: false) }
        if page == .sources, catalogTask == nil, catalog == nil, catalogError == nil,
           let address = InstrumentThemeCatalog.address {
            refreshCatalog(at: address)
        }
    }

    private func reloadList() {
        table.reloadData()
        table.invalidateFirstRowMeasurement()
        updateEmptyState()
        updateCatalogRefreshIndicator()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === table, page == .sources else { return }
        updateCatalogRefreshIndicator()
    }

    private func updateCatalogRefreshIndicator() {
        let hasVisibleRows = page == .sources && catalog?.entries.isEmpty == false
        // 空列表没有上移，沿用 UIKit 原生的刷新提示和动画。
        catalogRefresh.tintColor = hasVisibleRows ? .clear : nil
        let pulledDistance = -(table.contentOffset.y + table.adjustedContentInset.top)
        let isPulling = table.isDragging && pulledDistance >= 32
        if hasVisibleRows && (catalogRefresh.isRefreshing || isPulling) {
            catalogRefreshIndicator.startAnimating()
        } else {
            catalogRefreshIndicator.stopAnimating()
        }
    }

    private func updateEmptyState() {
        guard tableView(table, numberOfRowsInSection: 0) == 0 else {
            table.backgroundView = nil
            return
        }
        let title: String
        let message: String
        let icon: String
        switch page {
        case .themes:
            icon = "rectangle.stack"
            title = downloadTask == nil ? "暂无副屏主题" : "正在读取主题"
            message = downloadTask == nil ? "点右上角「＋」下载或导入主题。" : ""
        case .arrangement:
            icon = "list.bullet.rectangle"
            title = "暂无切换编排"
            message = "点右上角「＋」添加已安装的主题。"
        case .sources:
            icon = "link"
            if InstrumentThemeCatalog.address == nil {
                title = "尚未配置主题源"
                message = "点右上角「＋」填写主题商店地址。"
            } else if catalogTask != nil {
                title = "正在读取主题源"
                message = ""
            } else if let catalogError {
                title = "无法读取主题源"
                message = catalogError + "\n下拉重试，或点「＋」更改地址。"
            } else {
                title = "主题源暂无主题"
                message = "下拉刷新主题列表。"
            }
        }
        table.backgroundView = SecondaryScreenEmptyView(title: title, message: message, symbol: icon)
    }

    private func updateAddButton() {
        switch page {
        case .themes:
            addButton.accessibilityLabel = "安装主题"
            addButton.menu = UIMenu(children: [
                UIAction(title: "从 URL 下载", image: UIImage(systemName: "link")) { [weak self] _ in self?.askForURL() },
                UIAction(title: "导入文件", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in self?.chooseFile() },
            ])
        case .arrangement:
            addButton.accessibilityLabel = "添加已安装主题"
            addButton.menu = nil
        case .sources:
            addButton.accessibilityLabel = "配置主题源"
            addButton.menu = nil
        }
        addButton.showsMenuAsPrimaryAction = page == .themes
    }

    @objc private func addTapped() {
        guard downloadTask == nil else { return }
        switch page {
        case .themes: break
        case .arrangement: addArrangedThemes()
        case .sources: configureCatalog()
        }
    }

    private func addArrangedThemes() {
        let available = rows.map(\.theme).filter { !arrangement.themes.contains($0.id) }
        guard !available.isEmpty else {
            showFailure("没有可添加的主题", message: "请先在「副屏主题」安装主题，或从编排移除已添加的主题。")
            return
        }
        let picker = SecondaryScreenArrangementPicker(themes: available) { [weak self] ids in
            guard let self else { return }
            self.projection.updateArrangement { $0.add(ids) }
            self.reloadList()
        }
        present(UINavigationController(rootViewController: picker), animated: true)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard page == .arrangement, let source = interaction.view,
              let indexPath = table.indexPathForRow(at: source.convert(location, to: table)) else { return nil }
        let visible = arrangedRows
        guard visible.indices.contains(indexPath.row) else { return nil }
        let id = visible[indexPath.row].theme.id
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return UIMenu(children: []) }
            let selected = self.arrangement.defaultTheme == id
            return UIMenu(children: [
                UIAction(title: selected ? "取消默认" : "设为默认",
                         image: UIImage(systemName: selected ? "star.slash" : "star")) { [weak self] _ in
                    self?.changeArrangement(id: id) { $0.toggleDefault(id) }
                },
                UIAction(title: "从编排移除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.changeArrangement(id: id) { $0.remove(id) }
                },
            ])
        }
    }

    @discardableResult
    private func changeArrangement(id: String, change: (inout SecondaryScreenArrangement) -> Void) -> Bool {
        guard arrangement.themes.contains(id) else { return false }
        projection.updateArrangement(change)
        reloadList()
        return true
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
        guard downloadTask == nil, projection.pendingThemeID == nil, let index = rows.firstIndex(where: { $0.theme.id == id }) else { return }
        let theme = rows[index].theme
        do {
            try InstrumentThemeStore.remove(theme)
            rows.remove(at: index)
            projection.updateArrangement { $0.remove(id) }
            saveOrder()
            if projection.activeThemeID == id { projection.stop() }
            reloadList()
        } catch {
            showFailure("主题删除失败", message: error.localizedDescription)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        if controller === backgroundPicker {
            guard let id = backgroundThemeID else { return }
            backgroundThemeID = nil
            backgroundPicker = nil
            performInstallation(failureTitle: "背景导入失败") {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try Self.importBackground(url, themeID: id)
            }
            return
        }
        performInstallation {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try InstrumentThemeStore.install(InstrumentThemeStore.read(url))
        }
    }

    private func chooseBackgroundSource(themeID: String, extensions: [String]) {
        guard downloadTask == nil, projection.pendingThemeID == nil else { return }
        let types = extensions.compactMap { UTType(filenameExtension: $0) }
        guard !types.isEmpty else { return }

        let alert = UIAlertController(title: "更换背景", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "从文件", style: .default) { [weak self] _ in
            guard let self else { return }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            self.backgroundPicker = picker
            self.backgroundThemeID = themeID
            picker.delegate = self
            self.present(picker, animated: true)
        })
        alert.addAction(UIAlertAction(title: "从相册", style: .default) { [weak self] _ in
            guard let self else { return }
            var configuration = PHPickerConfiguration()
            let allowsImages = types.contains { $0.conforms(to: .image) }
            let allowsVideo = types.contains { $0.conforms(to: .movie) }
            if allowsImages && allowsVideo {
                configuration.filter = .any(of: [.images, .videos])
            } else {
                configuration.filter = allowsVideo ? .videos : .images
            }
            configuration.selectionLimit = 1
            configuration.preferredAssetRepresentationMode = .current
            let picker = PHPickerViewController(configuration: configuration)
            self.backgroundThemeID = themeID
            self.photoBackgroundTypes = types
            picker.delegate = self
            self.present(picker, animated: true)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        present(alert, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let id = backgroundThemeID
        let types = photoBackgroundTypes
        backgroundThemeID = nil
        photoBackgroundTypes = []
        guard let id, let provider = results.first?.itemProvider else {
            picker.dismiss(animated: true)
            return
        }
        let identifiers = Set(types.map { $0.identifier })
        let identifier = provider.registeredTypeIdentifiers.first { identifiers.contains($0) }
            ?? types.first { provider.hasItemConformingToTypeIdentifier($0.identifier) }?.identifier
        picker.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            guard let identifier else {
                self.showFailure("背景导入失败", message: "相册所选素材的格式不受支持。")
                return
            }
            self.performInstallation(failureTitle: "背景导入失败") {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<InstrumentThemeStore.Theme, Error>) in
                    _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, error in
                        // 系统会在回调结束后移除临时文件，须在回调内完成读取和保存。
                        do {
                            if let error { throw error }
                            guard let url else { throw CocoaError(.fileReadUnknown) }
                            continuation.resume(returning: try Self.importBackground(url, themeID: id))
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    private nonisolated static func importBackground(_ url: URL, themeID: String) throws -> InstrumentThemeStore.Theme {
        guard let theme = InstrumentThemeStore.load(id: themeID) else {
            throw InstrumentThemePackage.Failure.manifest
        }
        try theme.selectBackground(url)
        return theme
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
        performInstallation {
            let data = try await InstrumentThemeStore.download(url)
            return try InstrumentThemeStore.install(data)
        }
    }

    private func performInstallation(failureTitle: String = "主题安装失败", _ action: @escaping () async throws -> InstrumentThemeStore.Theme) {
        guard downloadTask == nil, projection.pendingThemeID == nil else { return }
        addButton.isEnabled = false
        addButton.configuration?.showsActivityIndicator = true
        downloadTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { try await action() }
            let result = await work.result
            guard let self else { return }
            self.downloadTask = nil
            self.updateCatalogLoading()
            self.addButton.isEnabled = true
            switch result {
            case .success(let theme): self.didInstall(theme)
            case .failure(let error):
                self.pageChanged()
                self.showFailure(failureTitle, message: error.localizedDescription)
            }
        }
        if page != .arrangement { reloadList() }
    }

    private func didInstall(_ theme: InstrumentThemeStore.Theme) {
        let row = Row(theme: theme, thumbnail: theme.thumbnail)
        if let index = rows.firstIndex(where: { $0.theme.id == theme.id }) { rows[index] = row }
        else { rows.append(row) }
        saveOrder()
        pageChanged()
        projection.replaceIfActive(theme)
    }

    private func confirmLeanCalibration(_ themeID: String) {
        let alert = UIAlertController(title: "校准压弯零点",
            message: "请在平地停车，扶正车身、摆正车把。将手机固定，屏幕朝向骑手，不要平放。保持静止后校准，本次投屏有效，左右峰值将清零。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "校准", style: .default) { [weak self] _ in
            guard let self else { return }
            let success = self.projection.calibrateLean(themeID: themeID)
            self.showFailure(success ? "零点已校准" : "未能校准",
                message: success ? "支架位置改变后请重新校准。倾角仅供参考。" : "请检查投屏及运动传感器，确保停车、手机未平放且保持静止后重试。")
        })
        pendingAlert = alert
        DispatchQueue.main.async { [weak self] in self?.presentPendingAlert() }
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

    private func refreshOutput() {
        let output = OutputState(activeID: projection.activeThemeID, pendingID: projection.pendingThemeID,
                                 connected: projection.instrumentConnected,
                                 carPlayExpandReconnectThemeID: projection.carPlayExpandReconnectThemeID)
        if output != outputState {
            outputState = output
            if page != .arrangement { reloadList() }
        }
    }
}

/// 页面切换后测量分组留白，由外层视口裁切。拖动时保持列表滚动位置由 UIKit 管理。
private final class SecondaryScreenTableView: UITableView {
    var onFirstRowTopMeasured: ((CGFloat) -> Void)?
    private var needsFirstRowMeasurement = true

    func invalidateFirstRowMeasurement() {
        needsFirstRowMeasurement = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard needsFirstRowMeasurement, !bounds.isEmpty else { return }
        needsFirstRowMeasurement = false
        let hasRows = numberOfSections > 0 && numberOfRows(inSection: 0) > 0
        let top = hasRows ? rectForRow(at: IndexPath(row: 0, section: 0)).minY : 0
        onFirstRowTopMeasured?(max(0, top))
    }
}

// 主题源的配置与列表操作。
private extension SecondaryScreenViewController {
    func configureCatalog() {
        let sheet = SecondaryScreenCatalogSheet(address: InstrumentThemeCatalog.address) { [weak self] address in
            self?.saveCatalogAddress(address)
        }
        present(sheet, animated: true)
    }

    func saveCatalogAddress(_ address: URL?) {
        let previous = InstrumentThemeCatalog.address
        InstrumentThemeCatalog.address = address
        if address != previous { catalog = nil }
        guard let address else {
            catalogRequest = UUID()
            catalogTask?.cancel()
            catalogTask = nil
            catalog = nil
            catalogError = nil
            updateCatalogLoading()
            return
        }
        refreshCatalog(at: address)
    }

    @objc func refreshCatalogFromGesture() {
        guard page == .sources, let address = InstrumentThemeCatalog.address else {
            catalogRefresh.endRefreshing()
            updateCatalogRefreshIndicator()
            return
        }
        updateCatalogRefreshIndicator()
        if catalogTask == nil { refreshCatalog(at: address) }
    }

    func refreshCatalog(at url: URL) {
        catalogTask?.cancel()
        let request = UUID()
        catalogRequest = request
        catalogError = nil
        catalogTask = Task { [weak self] in
            do {
                let listing = try await InstrumentThemeCatalog.load(url)
                guard let self, self.catalogRequest == request else { return }
                self.catalog = listing
                self.catalogTask = nil
                self.updateCatalogLoading()
            } catch {
                guard let self, self.catalogRequest == request else { return }
                self.catalogTask = nil
                self.catalogError = error.localizedDescription
                self.updateCatalogLoading()
                if self.page == .sources, self.catalog?.entries.isEmpty == false {
                    self.showFailure("主题源刷新失败", message: error.localizedDescription)
                }
            }
        }
        updateCatalogLoading()
    }

    func updateCatalogLoading(reload: Bool = true) {
        addButton.configuration?.showsActivityIndicator = downloadTask != nil
        if catalogTask == nil { catalogRefresh.endRefreshing() }
        if reload && page == .sources { reloadList() }
    }

    func sourceCell(row: Int) -> UITableViewCell {
        let cell = UITableViewCell()
        guard let catalog else { return cell }
        let entry = catalog.entries[row]
        let local = rows.first { $0.theme.manifest.identifier == entry.id }?.theme
        let requiredBuild = entry.minAppBuild.flatMap { $0 > InstrumentThemeStore.appBuild ? $0 : nil }
        var content = cell.defaultContentConfiguration()
        content.text = entry.name
        content.secondaryText = [entry.version, requiredBuild.map { "需要 Build \($0) 或更高" } ?? entry.description]
            .compactMap { $0 }.joined(separator: " · ")
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        let canUpdate = local.map { entry.version.compare($0.version, options: .numeric) == .orderedDescending } ?? false
        let action: (title: String, symbol: String)
        if requiredBuild != nil {
            action = ("需更新 App", "arrow.up.circle")
        } else if local == nil {
            action = ("安装", "square.and.arrow.down")
        } else if canUpdate {
            action = ("更新", "arrow.clockwise")
        } else {
            action = ("已安装", "checkmark")
        }
        let button = UIButton(type: .system)
        var style = DashCastPageHeader.glassButtonConfiguration(prominent: false)
        style.title = action.title
        style.image = UIImage(systemName: action.symbol)
        style.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        style.imagePadding = 5
        style.buttonSize = .small
        style.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        button.configuration = style
        button.sizeToFit()
        button.isEnabled = requiredBuild == nil && downloadTask == nil && projection.pendingThemeID == nil && (local == nil || canUpdate)
        if requiredBuild == nil, let url = entry.downloadURL(relativeTo: catalog.source) {
            button.addAction(UIAction { [weak self] _ in
                self?.performInstallation {
                    let bytes = try await InstrumentThemeStore.download(url)
                    return try InstrumentThemeStore.install(bytes, matching: entry)
                }
            }, for: .touchUpInside)
        }
        cell.accessoryView = button
        return cell
    }
}
