import UIKit
import AVFoundation

final class EasyConnQRScanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onResult: ((String) -> Void)?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "TDSCarKit.qrCamera")
    private var preview: AVCaptureVideoPreviewLayer?
    private var consumed = false
    private var camera: AVCaptureDevice?
    private var zoomFactor: CGFloat = 1
    private var pinchStartZoom: CGFloat = 1
    private var minimumZoom: CGFloat = 1
    private var maximumZoom: CGFloat = 1
    private var zoomRevision = 0
    private let zoomControls = UIStackView()
    private let zoomLabel = UILabel()
    private var zoomButtons: [UIButton] = []
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = .black; title = "扫描仪表二维码"
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground(); appearance.backgroundColor = .black
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        appearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        navigationItem.standardAppearance = appearance; navigationItem.scrollEdgeAppearance = appearance
        navigationItem.compactAppearance = appearance
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "取消", style: .done, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem?.tintColor = .white
        configureZoomControls()
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinchZoom(_:))))
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.view.window != nil else { return }
                if granted { self.configure() }
                else { self.message("未获得相机权限。可在系统设置中允许相机，或返回手动输入电脑 IP。") }
            }
        }
    }
    private func configure() {
        do {
            guard let device = AVCaptureDevice.default(for: .video) else { throw EasyConnWire.Failure.invalid("没有可用相机") }
            let input = try AVCaptureDeviceInput(device: device), output = AVCaptureMetadataOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else { throw EasyConnWire.Failure.invalid("相机无法启动") }
            session.addInput(input); session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main); output.metadataObjectTypes = [.qr]
            let preview = AVCaptureVideoPreviewLayer(session: session); preview.videoGravity = .resizeAspectFill; preview.frame = view.bounds
            view.layer.insertSublayer(preview, at: 0); self.preview = preview
            camera = device
            minimumZoom = max(1, device.minAvailableVideoZoomFactor)
            maximumZoom = max(minimumZoom, min(8, device.maxAvailableVideoZoomFactor))
            zoomFactor = max(minimumZoom, min(maximumZoom, device.videoZoomFactor))
            for button in zoomButtons { button.isHidden = CGFloat(button.tag) / 10 > maximumZoom }
            zoomControls.isHidden = maximumZoom <= minimumZoom
            updateZoomLabel()
            queue.async { [weak self] in self?.session.startRunning() }
        } catch { message("相机启动失败，请返回手动输入电脑 IP。") }
    }
    /// 使用原生相机倍率放大预览和二维码采集画面，而非仅缩放预览图层。
    private func configureZoomControls() {
        zoomControls.axis = .horizontal; zoomControls.alignment = .center; zoomControls.spacing = 8
        zoomControls.isLayoutMarginsRelativeArrangement = true
        zoomControls.layoutMargins = UIEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        zoomControls.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        zoomControls.layer.cornerRadius = 24; zoomControls.isHidden = true
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        zoomLabel.textColor = .white; zoomLabel.textAlignment = .center
        zoomLabel.widthAnchor.constraint(equalToConstant: 62).isActive = true
        zoomControls.addArrangedSubview(zoomLabel)
        for factor in [1, 2, 3] {
            let button = UIButton(type: .system)
            button.tag = factor * 10; button.setTitle("\(factor)×", for: .normal)
            button.setTitleColor(.white, for: .normal)
            button.accessibilityLabel = "相机放大 \(factor) 倍"
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            button.addTarget(self, action: #selector(chooseZoom(_:)), for: .touchUpInside)
            zoomButtons.append(button); zoomControls.addArrangedSubview(button)
        }
        zoomControls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(zoomControls)
        NSLayoutConstraint.activate([
            zoomControls.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            zoomControls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24)
        ])
    }
    private func updateZoomLabel() {
        zoomLabel.text = String(format: "%.1f×", Double(zoomFactor))
        zoomLabel.accessibilityLabel = "当前相机倍率 " + (zoomLabel.text ?? "")
    }
    @objc private func chooseZoom(_ sender: UIButton) { setZoom(CGFloat(sender.tag) / 10) }
    @objc private func pinchZoom(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .began { pinchStartZoom = zoomFactor }
        if gesture.state == .began || gesture.state == .changed { setZoom(pinchStartZoom * gesture.scale) }
    }
    private func setZoom(_ factor: CGFloat) {
        guard !consumed, let camera, factor.isFinite else { return }
        let target = min(maximumZoom, max(minimumZoom, factor))
        zoomFactor = target; updateZoomLabel()
        zoomRevision += 1; let revision = zoomRevision
        queue.async { [weak self] in
            do {
                try camera.lockForConfiguration()
                camera.videoZoomFactor = min(camera.maxAvailableVideoZoomFactor, max(camera.minAvailableVideoZoomFactor, target))
                camera.unlockForConfiguration()
            } catch {
                RuntimeDiagnostics.shared.record("扫码相机倍率设置失败：\(error.localizedDescription)")
                let actual = camera.videoZoomFactor
                DispatchQueue.main.async {
                    guard let self, self.zoomRevision == revision, self.view.window != nil else { return }
                    self.zoomFactor = actual; self.updateZoomLabel()
                }
            }
        }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); queue.async { [weak self] in self?.session.stopRunning() } }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !consumed, let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        consumed = true; let callback = onResult
        dismiss(animated: true) { callback?(value) }
    }
    private func message(_ text: String) { let label = UILabel(frame: view.bounds.insetBy(dx: 24, dy: 80)); label.text = text; label.numberOfLines = 0; label.textColor = .white; view.addSubview(label) }
    @objc private func cancel() { dismiss(animated: true) }
}
