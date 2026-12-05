import UIKit
import PhotosUI
import UniformTypeIdentifiers
import CoreImage

/// 选择本地媒体并管理仪表投送，标签切换时继续持有当前播放对象。
final class MediaViewController: UIViewController, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    private struct Session {
        let id: UUID
        let content: InstrumentMediaContent
    }

    private weak var receiver: ReceiverViewController?
    private var connected: Bool
    private var session: Session?
    private var pendingID: UUID?
    private var loadTask: Task<Void, Never>?
    private var pickerKind = InstrumentMediaKind.image
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let detailLabel = UILabel()
    private let panel = UIStackView()
    private let card = UIStackView()
    private let thumbnail = UIImageView()
    private let videoPreview = H264Surface()
    private var pageVisible = false
    private var previewSessionID: UUID?
    private let filename = UILabel()
    private let progress = MediaProgressBar()
    private let timeLabel = UILabel()
    private let pauseButton = UIButton(type: .system)
    private let playbackControls = UIStackView()
    private var paused = false

    init(receiver: ReceiverViewController, connected: Bool) {
        self.receiver = receiver
        self.connected = connected
        super.init(nibName: nil, bundle: nil)
        title = "媒体"
        navigationItem.largeTitleDisplayMode = .always
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(previewBecameActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(previewWillResignActive),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        navigationController?.navigationBar.prefersLargeTitles = true
        view.backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        panel.axis = .vertical
        panel.spacing = 12
        panel.layer.cornerRadius = 16
        panel.backgroundColor = .secondarySystemGroupedBackground
        panel.layoutMargins = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        panel.isLayoutMarginsRelativeArrangement = true
        panel.addArrangedSubview(makeStatus())
        panel.addArrangedSubview(makeSessionCard())
        let content = UIStackView(arrangedSubviews: [makeSourceGroup(), panel])
        content.axis = .vertical
        content.spacing = 16
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        refreshStatus()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pageVisible = true
        updatePreviewSubscription(foreground: UIApplication.shared.applicationState == .active)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pageVisible = false
        updatePreviewSubscription(foreground: false)
    }

    @objc private func previewBecameActive() {
        updatePreviewSubscription(foreground: true)
    }

    @objc private func previewWillResignActive() {
        updatePreviewSubscription(foreground: false)
    }

    func setInstrumentConnected(_ connected: Bool) {
        guard self.connected != connected else { return }
        self.connected = connected
        updatePlayback()
        updatePreviewSubscription(foreground: UIApplication.shared.applicationState == .active)
        if isViewLoaded { refreshStatus() }
    }

    /// 只显示当前视频对应的已发送画面；仍未收到画面时保留封面。
    func receiveOutputPreview(mediaID: UUID?, frames: [Data]?) {
        guard let previewSessionID else { return }
        guard let frames else { resetVideoPreview(); return }
        guard mediaID == previewSessionID else { return }
        do {
            for (offset, frame) in frames.enumerated() {
                let display = offset == frames.count - 1
                if try videoPreview.enqueue(accessUnit: frame, displayFrame: display), display {
                    videoPreview.isHidden = false
                }
            }
        } catch {
            resetVideoPreview()
        }
    }

    private func updatePreviewSubscription(foreground: Bool) {
        let id = pageVisible && foreground && connected && session?.content.video != nil ? session?.id : nil
        guard previewSessionID != id else { return }
        previewSessionID = id
        resetVideoPreview()
        if id == nil { videoPreview.suspendRendering() }
        else { videoPreview.resumeRendering() }
        receiver?.setInstrumentPreviewEnabled(id != nil)
    }

    private func resetVideoPreview() {
        videoPreview.reset()
        videoPreview.isHidden = true
    }

    private func makeSourceGroup() -> UIStackView {
        let divider = UIView()
        divider.backgroundColor = .separator
        divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        let group = UIStackView(arrangedSubviews: [
            makeSourceRow(title: "图片", icon: "photo", kind: .image),
            divider,
            makeSourceRow(title: "视频", icon: "play.rectangle", kind: .video)
        ])
        group.axis = .vertical
        group.backgroundColor = .secondarySystemGroupedBackground
        group.layer.cornerRadius = 14
        group.clipsToBounds = true
        return group
    }

    private func makeSourceRow(title: String, icon: String, kind: InstrumentMediaKind) -> UIButton {
        let button = UIButton(type: .system)
        let glyph = UIImageView(image: UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)))
        glyph.contentMode = .scaleAspectFit
        glyph.tintColor = .secondaryLabel
        glyph.widthAnchor.constraint(equalToConstant: 28).isActive = true
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = .tertiaryLabel
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [glyph, label, chevron])
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(row)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            row.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: button.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -10)
        ])
        button.accessibilityLabel = title
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let button else { return }
            self?.choose(kind, anchor: button)
        }, for: .touchUpInside)
        return button
    }

    private func makeStatus() -> UIStackView {
        statusDot.layer.cornerRadius = 4
        statusDot.backgroundColor = .systemBlue
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8)
        ])
        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.adjustsFontForContentSizeCategory = true
        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        let headline = UIStackView(arrangedSubviews: [statusDot, statusLabel])
        headline.spacing = 8
        headline.alignment = .center
        let status = UIStackView(arrangedSubviews: [headline, detailLabel])
        status.axis = .vertical
        status.spacing = 4
        return status
    }

    private func makeSessionCard() -> UIStackView {
        card.axis = .vertical
        card.spacing = 12
        let previewFrame = UIView()
        previewFrame.layer.cornerRadius = 10
        previewFrame.clipsToBounds = true
        thumbnail.contentMode = .scaleAspectFit
        thumbnail.backgroundColor = .black
        videoPreview.isHidden = true
        videoPreview.isUserInteractionEnabled = false
        let previews: [UIView] = [thumbnail, videoPreview]
        for content in previews {
            content.translatesAutoresizingMaskIntoConstraints = false
            previewFrame.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: previewFrame.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: previewFrame.trailingAnchor),
                content.topAnchor.constraint(equalTo: previewFrame.topAnchor),
                content.bottomAnchor.constraint(equalTo: previewFrame.bottomAnchor)
            ])
        }
        let aspect = previewFrame.heightAnchor.constraint(equalTo: previewFrame.widthAnchor, multiplier: 0.48)
        aspect.priority = UILayoutPriority(999)
        aspect.isActive = true
        filename.font = .preferredFont(forTextStyle: .subheadline)
        filename.adjustsFontForContentSizeCategory = true
        filename.lineBreakMode = .byTruncatingMiddle
        let progressHeight = progress.heightAnchor.constraint(equalToConstant: 8)
        progressHeight.priority = UILayoutPriority(999)
        progressHeight.isActive = true
        pauseButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.paused.toggle()
            self.updatePlayback()
            self.refreshStatus()
        }, for: .touchUpInside)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        timeLabel.textColor = .secondaryLabel
        [pauseButton, UIView(), timeLabel].forEach { playbackControls.addArrangedSubview($0) }
        playbackControls.alignment = .center
        let stop = UIButton(type: .system)
        var style = CarPlayDashboardView.capsuleConfiguration()
        style.title = "停止投送"
        style.image = UIImage(systemName: "stop", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        style.imagePadding = 6
        style.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20)
        stop.configuration = style
        let stopHeight = stop.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        stopHeight.priority = UILayoutPriority(999)
        stopHeight.isActive = true
        stop.addAction(UIAction { [weak self] _ in self?.stopCasting() }, for: .touchUpInside)
        let stopRow = UIStackView(arrangedSubviews: [stop])
        stopRow.axis = .vertical
        stopRow.alignment = .center
        [previewFrame, filename, progress, playbackControls, stopRow].forEach { card.addArrangedSubview($0) }
        return card
    }

    private func refreshStatus() {
        guard let session else { panel.isHidden = true; return }
        panel.isHidden = false
        statusDot.backgroundColor = connected ? .systemBlue : .tertiaryLabel
        statusLabel.text = connected ? (paused ? "已暂停" : "正在投送") : "仪表未连接"
        detailLabel.text = pendingID != nil ? "正在读取媒体…" : nil
        detailLabel.isHidden = detailLabel.text == nil
        let hasVideo = session.content.video != nil
        progress.isHidden = !hasVideo
        playbackControls.isHidden = !hasVideo
        pauseButton.isEnabled = connected
        var button = UIButton.Configuration.plain()
        button.title = paused ? "继续" : "暂停"
        button.image = UIImage(systemName: paused ? "play.fill" : "pause.fill")
        button.imagePadding = 6
        button.contentInsets = .zero
        pauseButton.configuration = button
    }

    private func choose(_ kind: InstrumentMediaKind, anchor: UIView) {
        guard connected else { showAlert("请先连接仪表"); return }
        guard pendingID == nil else { return }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "从相册选择", style: .default) { [weak self] _ in self?.showPhotos(kind) })
        sheet.addAction(UIAlertAction(title: "从文件选择", style: .default) { [weak self] _ in self?.showFiles(kind) })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        sheet.popoverPresentationController?.sourceView = anchor
        sheet.popoverPresentationController?.sourceRect = anchor.bounds
        present(sheet, animated: true)
    }

    private func showPhotos(_ kind: InstrumentMediaKind) {
        guard connected else { showAlert("请先连接仪表"); return }
        pickerKind = kind
        var config = PHPickerConfiguration()
        config.filter = kind == .image ? .images : .videos
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func showFiles(_ kind: InstrumentMediaKind) {
        guard connected else { showAlert("请先连接仪表"); return }
        pickerKind = kind
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [kind == .image ? .image : .movie], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let provider = results.first?.itemProvider
        let kind = pickerKind
        picker.dismiss(animated: true) { [weak self] in
            guard let self, let provider, let id = self.beginImport() else { return }
            let identifier = kind == .image ? UTType.image.identifier : UTType.movie.identifier
            let name = provider.suggestedName
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { [weak self] url, error in
                let result = Result {
                    guard let url else { throw error ?? ConfigurationError("无法读取所选媒体") }
                    return try InstrumentMediaFile(copying: url, name: name)
                }
                DispatchQueue.main.async { self?.load(result, kind: kind, id: id) }
            }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let id = beginImport() else { return }
        let kind = pickerKind
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try InstrumentMediaFile(copying: url)
            }
            DispatchQueue.main.async { self?.load(result, kind: kind, id: id) }
        }
    }

    private func beginImport() -> UUID? {
        guard connected else { showAlert("请先连接仪表"); return nil }
        let id = UUID()
        pendingID = id
        refreshStatus()
        return id
    }

    private func load(_ file: Result<InstrumentMediaFile, Error>, kind: InstrumentMediaKind, id: UUID) {
        guard pendingID == id else { return }
        let worker = Task.detached(priority: .userInitiated) {
            try await InstrumentMediaContent.load(file.get(), kind: kind)
        }
        loadTask = Task { [weak self] in
            let result = await withTaskCancellationHandler(operation: { await worker.result }, onCancel: { worker.cancel() })
            guard let self, self.pendingID == id, !Task.isCancelled else { return }
            do {
                let content = try result.get()
                guard self.connected, let receiver = self.receiver else { throw ConfigurationError("请先连接仪表") }
                receiver.beginMedia(id: id, frame: content.firstFrame) { [weak self] result in
                    guard let self, self.pendingID == id else { return }
                    switch result {
                    case .success:
                        self.session?.content.video?.stop()
                        self.session = Session(id: id, content: content)
                        self.pendingID = nil
                        self.paused = false
                        self.thumbnail.image = UIImage(cgImage: content.thumbnail)
                        self.filename.text = content.name
                        self.setProgress(0, duration: content.video?.duration ?? 0)
                        self.updatePreviewSubscription(foreground: UIApplication.shared.applicationState == .active)
                        self.refreshStatus()
                        self.updatePlayback()
                    case .failure(let error):
                        self.importFailed(error)
                    }
                }
            } catch {
                self.importFailed(error)
            }
        }
    }

    private func importFailed(_ error: Error) {
        pendingID = nil
        refreshStatus()
        showAlert(connected ? error.localizedDescription : "请先连接仪表")
    }

    private func updatePlayback() {
        guard let session, let video = session.content.video, let receiver else { return }
        let id = session.id
        let duration = video.duration
        video.setPlaying(connected && !paused, offer: receiver.mediaFrameSink(id: id), progress: { [weak self] seconds in
            guard let self, self.session?.id == id else { return }
            self.setProgress(seconds, duration: duration)
        }, finished: { [weak self] error in
            guard let self, self.session?.id == id else { return }
            self.stopCasting(cancelImport: false)
            if let error { self.showAlert(error.localizedDescription) }
        })
    }

    private func setProgress(_ seconds: TimeInterval, duration: TimeInterval) {
        progress.setFraction(duration > 0 ? CGFloat(seconds / duration) : 0)
        timeLabel.text = "\(Self.timeText(seconds)) / \(Self.timeText(duration))"
    }

    private static func timeText(_ seconds: TimeInterval) -> String {
        let whole = Int(min(seconds, TimeInterval(Int32.max)))
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }

    private func stopCasting(cancelImport: Bool = true) {
        var ids = Set<UUID>()
        if let session {
            ids.insert(session.id)
            session.content.video?.stop()
        }
        if cancelImport {
            if let pendingID { ids.insert(pendingID) }
            pendingID = nil
            loadTask?.cancel()
        }
        session = nil
        thumbnail.image = nil
        updatePreviewSubscription(foreground: UIApplication.shared.applicationState == .active)
        receiver?.endMedia(ids: ids)
        refreshStatus()
    }

    private func showAlert(_ title: String) {
        guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}

/// 用圆头轨道显示播放进度，短进度也按实际宽度计算圆角。
private final class MediaProgressBar: UIView {
    private let fill = UIView()
    private var fraction: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .tertiarySystemFill
        clipsToBounds = true
        fill.backgroundColor = .systemBlue
        addSubview(fill)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setFraction(_ value: CGFloat) {
        fraction = min(1, max(0, value))
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width * fraction
        layer.cornerRadius = bounds.height / 2
        fill.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        fill.layer.cornerRadius = min(width, bounds.height) / 2
    }
}
