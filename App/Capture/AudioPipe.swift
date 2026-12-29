import AVFoundation
import Speech

/// 把擷取到的聲音轉成語音辨識需要的格式，並量測音量。只在擷取佇列上使用。
final class AudioPipe: @unchecked Sendable {
    private let target: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let onLevel: @Sendable (Float) -> Void
    private var converter: AVAudioConverter?
    private var lastReport = Date.distantPast
    private var peak: Float = 0

    init(target: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation,
         onLevel: @escaping @Sendable (Float) -> Void) {
        self.target = target
        self.continuation = continuation
        self.onLevel = onLevel
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.primeMethod = .none
        }
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0 else { return }
        report(out)
        continuation.yield(AnalyzerInput(buffer: out))
    }

    private func report(_ buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        if let samples = buffer.floatChannelData?[0] {
            for i in stride(from: 0, to: count, by: 4) { peak = max(peak, abs(samples[i])) }
        } else if let samples = buffer.int16ChannelData?[0] {
            for i in stride(from: 0, to: count, by: 4) { peak = max(peak, abs(Float(samples[i])) / 32768) }
        }
        guard Date().timeIntervalSince(lastReport) > 0.2 else { return }
        lastReport = Date()
        onLevel(peak)
        peak = 0
    }
}
