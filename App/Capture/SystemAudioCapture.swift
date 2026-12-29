import AVFoundation
import ScreenCaptureKit

/// 用 iOS 27 的 ScreenCaptureKit 取得系統播放的聲音。
/// 系統規定每次都要由使用者在選擇畫面上同意。畫面內容收到後直接丟棄，只使用聲音。
@MainActor
final class SystemAudioCapture: NSObject {
    var onStop: ((String?) -> Void)?
    private var stream: SCStream?
    private var output: AudioOutput?
    private var pick: CheckedContinuation<SCContentFilter, Error>?
    private var isStopping = false

    func start(scope: CaptureScope, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws {
        isStopping = false
        let filter = try await chooseContent(scope: scope)
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        // 不需要畫面，縮到很小以節省電力。
        config.width = 64
        config.height = 128

        let output = AudioOutput(onBuffer: onBuffer) { [weak self] message in
            Task { @MainActor in self?.streamEnded(message) }
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        let queue = DispatchQueue(label: "oshisub.audio")
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue)
        // 畫面也要接收，否則系統會持續記錄「沒有輸出」的錯誤。
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
        self.output = output
        self.stream = stream
        do { try await stream.startCapture() } catch {
            self.stream = nil
            self.output = nil
            throw error
        }
    }

    func stop() async {
        isStopping = true
        pick?.resume(throwing: CancellationError())
        pick = nil
        let current = stream
        stream = nil
        output = nil
        try? await current?.stopCapture()
    }

    private func streamEnded(_ message: String?) {
        guard !isStopping, stream != nil else { return }
        stream = nil
        output = nil
        onStop?(message)
    }

    private func chooseContent(scope: CaptureScope) async throws -> SCContentFilter {
        let picker = SCContentSharingPicker.shared
        guard picker.isAvailable else { throw ServiceError(message: "這支 iPhone 目前不能擷取聲音") }
        picker.add(self)
        picker.isActive = true
        defer {
            picker.isActive = false
            picker.remove(self)
        }
        return try await withCheckedThrowingContinuation { continuation in
            pick = continuation
            switch scope {
            case .display: picker.present()
            case .app: picker.presentForCurrentApplication()
            }
        }
    }

    private func finishPick(_ result: Result<SCContentFilter, Error>) {
        pick?.resume(with: result)
        pick = nil
    }
}

extension SystemAudioCapture: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker,
                                          didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        nonisolated(unsafe) let filter = filter
        Task { @MainActor in self.finishPick(.success(filter)) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in self.finishPick(.failure(CancellationError())) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        let message = error.localizedDescription
        Task { @MainActor in self.finishPick(.failure(ServiceError(message: message))) }
    }
}

private final class AudioOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void
    private let onStop: @Sendable (String?) -> Void

    init(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void, onStop: @escaping @Sendable (String?) -> Void) {
        self.onBuffer = onBuffer
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let buffer = Self.pcm(sampleBuffer) else { return }
        onBuffer(buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop(error.localizedDescription)
    }

    private static func pcm(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
