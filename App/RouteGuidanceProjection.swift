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
    private(set) var image: UIImage?
    var onChange: (() -> Void)?

    init(receiver: ReceiverViewController) {
        self.receiver = receiver
    }

    var isSelected: Bool { state.id != nil }

    var canToggle: Bool {
        return isSelected || (receiver?.instrumentConnected == true && image != nil)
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
        guard self.content != content || renderedSize != size else { return }
        self.content = content
        renderedSize = size
        image = RouteGuidanceDashboard.image(for: content, size: size)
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
