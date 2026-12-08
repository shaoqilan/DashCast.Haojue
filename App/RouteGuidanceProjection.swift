import CoreImage
import UIKit

/// 将实验导航画面作为本地视频源送入现有亿连发送端。
final class RouteGuidanceProjection {
    private enum State {
        case idle
        case starting(UUID)
        case projecting(UUID)

        var id: UUID? {
            switch self {
            case .idle: return nil
            case .starting(let id), .projecting(let id): return id
            }
        }
    }

    private weak var receiver: ReceiverViewController?
    private var state = State.idle
    private var content: RouteGuidanceDashboard.Content?
    private var renderedSize: InstrumentVideoProfile.Size?
    private var submittedImage: UIImage?
    private var retry: DispatchWorkItem?
    private var errorMessage: String?
    private var installedTheme: InstrumentThemeRenderer?
    private var themeSelected: Bool
    private var sampleImage: UIImage?
    private var sampleSize: InstrumentVideoProfile.Size?
    private(set) var samplePreviewEnabled = false
    private(set) var image: UIImage?
    var onChange: (() -> Void)?

    init(receiver: ReceiverViewController) {
        self.receiver = receiver
        let installedTheme = try? InstrumentThemeStore.load()
        self.installedTheme = installedTheme
        themeSelected = installedTheme != nil && InstrumentThemeStore.selected
    }

    var isSelected: Bool { state.id != nil }

    var canToggle: Bool {
        return isSelected || (receiver?.instrumentConnected == true && image != nil)
    }

    var currentThemeName: String {
        return activeTheme?.package.manifest.name ?? "内置导航"
    }

    var themeSelectionTitle: String? {
        guard installedTheme != nil else { return nil }
        return themeSelected ? "切换到内置主题" : "使用已安装主题"
    }

    var previewImage: UIImage? { samplePreviewEnabled ? sampleImage : image }

    private var activeTheme: InstrumentThemeRenderer? { themeSelected ? installedTheme : nil }

    func installTheme(_ source: URL) throws {
        installedTheme = try InstrumentThemeStore.install(InstrumentThemeStore.read(source))
        themeSelected = true
        samplePreviewEnabled = !isSelected
        refreshTheme()
    }

    func toggleThemeSelection() {
        guard installedTheme != nil else { return }
        themeSelected.toggle()
        InstrumentThemeStore.selected = themeSelected
        refreshTheme()
    }

    func setSamplePreview(_ enabled: Bool) {
        samplePreviewEnabled = enabled && !isSelected
        updateSampleImage(size: receiver?.instrumentVideoSize ?? .haojueInstrument)
        onChange?()
    }

    var status: String? {
        switch state {
        case .idle: return errorMessage ?? (receiver?.instrumentConnected == true ? nil : "连接仪表后可投送")
        case .starting: return "正在准备导航画面"
        case .projecting: return receiver?.instrumentConnected == true ? "正在向仪表投送导航画面" : "仪表已断开，重连后继续投送"
        }
    }

    func update(_ content: RouteGuidanceDashboard.Content) {
        let size = receiver?.instrumentVideoSize ?? .haojueInstrument
        updateSampleImage(size: size)
        guard self.content != content || renderedSize != size else { return }
        self.content = content
        renderedSize = size
        image = draw(content, size: size)
        offerLatestFrame()
    }

    func connectionChanged() {
        submittedImage = nil
        retry?.cancel()
        retry = nil
        if let content { update(content) }
        offerLatestFrame()
        onChange?()
    }

    func toggle() {
        if isSelected { stop(); return }
        guard let receiver, receiver.instrumentConnected, let image, let pixels = image.cgImage else { return }
        let id = UUID()
        samplePreviewEnabled = false
        errorMessage = nil
        state = .starting(id)
        onChange?()
        receiver.beginMedia(id: id, frame: CIImage(cgImage: pixels), source: .navigation) { [weak self] result in
            guard let self, self.state.id == id else { return }
            switch result {
            case .success:
                self.state = .projecting(id)
                self.submittedImage = image
                self.offerLatestFrame()
            case .failure(let error):
                self.state = .idle
                self.errorMessage = error.localizedDescription
            }
            self.onChange?()
        }
    }

    func stop() {
        guard let id = state.id else { return }
        state = .idle
        submittedImage = nil
        retry?.cancel()
        retry = nil
        receiver?.endMedia(ids: [id])
        onChange?()
    }

    private func refreshTheme() {
        renderedSize = nil
        sampleSize = nil
        sampleImage = nil
        if let content { update(content) }
        else { updateSampleImage(size: receiver?.instrumentVideoSize ?? .haojueInstrument) }
        onChange?()
    }

    private func updateSampleImage(size: InstrumentVideoProfile.Size) {
        guard samplePreviewEnabled, sampleSize != size else { return }
        sampleImage = draw(.sample, size: size)
        sampleSize = size
    }

    private func draw(_ content: RouteGuidanceDashboard.Content, size: InstrumentVideoProfile.Size) -> UIImage {
        return activeTheme?.image(for: content, size: size) ?? RouteGuidanceDashboard.image(for: content, size: size)
    }

    private func offerLatestFrame() {
        guard case .projecting(let id) = state, let receiver, receiver.instrumentConnected,
              let image, submittedImage !== image, let pixels = image.cgImage else { return }
        if receiver.mediaFrameSink(id: id)(CIImage(cgImage: pixels)) {
            submittedImage = image
            return
        }
        guard retry == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state.id == id else { return }
            self.retry = nil
            self.offerLatestFrame()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100), execute: work)
    }
}
